#include "delegate-policy.hpp"
#include <obs-module.h>
#include <callback/proc.h>
#include <graphics/graphics.h>
#include <graphics/vec4.h>
#include <util/platform.h>

#include "frame-capture.hpp"
#include "mediapipe-loader.hpp"
#include "person-tracker.hpp"
#include "tracker-state.hpp"
#ifdef TRACK_ENABLE_DOCK
#include "tracking-dock.hpp"
#endif

#include <algorithm>
#include <array>
#include <atomic>
#include <cmath>
#include <cstdint>
#include <cstring>
#include <cstdio>
#include <mutex>
#include <string>
#include <vector>

OBS_DECLARE_MODULE()
OBS_MODULE_USE_DEFAULT_LOCALE("obs-track-filter", "en-US")

MODULE_EXPORT const char *obs_module_description(void)
{
    return "MediaPipe person tracking filter for OBS";
}

MODULE_EXPORT const char *obs_module_name(void)
{
    return "Tracking Person";
}

namespace {
constexpr const char *kSourceId = "track_person_thumbnail_filter";
constexpr size_t kStageCount = 2;
constexpr uint32_t kMinInferenceDimension = 64;
constexpr int kFallbackMaxFps = 60;
constexpr uint64_t kSelectionLossGraceUs = 250000ULL;

struct StageSlot {
    gs_stagesurf_t *surface = nullptr;
    bool contains_frame = false;
};

struct TrackFilter {
    obs_source_t *source = nullptr;
    FrameCapture capture;
    gs_texrender_t *inference_render = nullptr;
    gs_effect_t *crop_effect = nullptr;
    gs_eparam_t *image_param = nullptr;
    gs_eparam_t *crop_param = nullptr;

    std::array<StageSlot, kStageCount> stages{};
    size_t stage_write_index = 0;
    uint32_t staged_width = 0;
    uint32_t staged_height = 0;

    uint32_t source_width = 0;
    uint32_t source_height = 0;
    int source_fps_limit = kFallbackMaxFps;
    uint64_t last_fps_probe_us = 0;
    uint64_t timestamp_us = 1;
    uint64_t last_submit_us = 0;

    TrackerSettings settings{};
    TrackerState tracker{};
    PersonTracker people{};
    MediaPipeLoader mediapipe{};
    bool bridge_initialization_attempted = false;
    std::string bridge_path;
    std::string resource_root;
    std::string graph_path;
    std::string last_bridge_runtime_error;
    uint64_t last_result_timestamp_us = 0;
    int inference_fps = 30;
    float detection_scale = 0.5f;
    track_mp_delegate delegate = track_delegate::default_delegate;

#ifdef TRACK_ENABLE_DOCK
    std::shared_ptr<track_dock::State> dock_state = std::make_shared<track_dock::State>();
#endif
    std::mutex people_mutex;
    uint64_t selected_person_id = 0;
    std::vector<uint64_t> visible_person_ids;
    float last_selected_x = 0.5f;
    float last_selected_y = 0.5f;
    std::atomic_bool internal_selection_update{false};
};

uint64_t monotonic_us()
{
    return os_gettime_ns() / 1000ULL;
}

int obs_fps_limit()
{
    const double fps = obs_get_active_fps();
    if (!std::isfinite(fps) || fps < 1.0)
        return kFallbackMaxFps;
    return std::clamp(static_cast<int>(std::ceil(fps)), 1, 240);
}

int media_source_fps(obs_source_t *target)
{
    if (!target)
        return 0;

    const char *source_id = obs_source_get_unversioned_id(target);
    if (!source_id || std::strcmp(source_id, "ffmpeg_source") != 0)
        return 0;

    const int64_t duration_ms = obs_source_media_get_duration(target);
    if (duration_ms <= 0)
        return 0;

    proc_handler_t *handler = obs_source_get_proc_handler(target);
    if (!handler)
        return 0;

    calldata_t calldata{};
    calldata_init(&calldata);
    const bool called = proc_handler_call(handler, "get_nb_frames", &calldata);
    const int64_t frames = called ? calldata_int(&calldata, "num_frames") : 0;
    calldata_free(&calldata);

    if (frames <= 0)
        return 0;

    const double fps = static_cast<double>(frames) * 1000.0 /
                       static_cast<double>(duration_ms);
    if (!std::isfinite(fps) || fps < 1.0)
        return 0;

    return std::clamp(static_cast<int>(std::lround(fps)), 1, 240);
}

int source_fps_from_settings(obs_source_t *target)
{
    int limit = obs_fps_limit();
    if (!target)
        return limit;

    obs_data_t *settings = obs_source_get_settings(target);
    if (!settings)
        return limit;

    // Prefer a source-native frame rate when the source exposes one.
    const int64_t frame_interval = obs_data_get_int(settings, "frame_interval");
    if (frame_interval > 0) {
        const double fps = 10000000.0 / static_cast<double>(frame_interval);
        if (std::isfinite(fps) && fps >= 1.0)
            limit = std::min(limit, static_cast<int>(std::lround(fps)));
    } else {
        const int64_t fps_num = obs_data_get_int(settings, "fps_num");
        const int64_t fps_den = obs_data_get_int(settings, "fps_den");
        if (fps_num > 0 && fps_den > 0) {
            const double fps = static_cast<double>(fps_num) / fps_den;
            limit = std::min(limit, static_cast<int>(std::lround(fps)));
        } else {
            const double fps = obs_data_get_double(settings, "fps");
            if (std::isfinite(fps) && fps >= 1.0)
                limit = std::min(limit, static_cast<int>(std::lround(fps)));
        }
    }

    obs_data_release(settings);

    const int media_fps = media_source_fps(target);
    if (media_fps > 0)
        limit = std::min(limit, media_fps);

    return std::clamp(limit, 1, 240);
}

float minimum_detection_scale(uint32_t width, uint32_t height)
{
    if (!width || !height)
        return 0.25f;
    const float by_width =
        static_cast<float>(kMinInferenceDimension) / width;
    const float by_height =
        static_cast<float>(kMinInferenceDimension) / height;
    return std::clamp(std::max(by_width, by_height), 0.05f, 1.0f);
}

float maximum_zoom(uint32_t width, uint32_t height)
{
    if (!width || !height)
        return 8.0f;
    const float smaller = static_cast<float>(std::min(width, height));
    return std::max(1.0f, smaller / kMinInferenceDimension);
}

float maximum_deadzone(uint32_t source_width, uint32_t source_height,
                       const TrackerSettings &settings)
{
    if (!source_width || !source_height || !settings.output_width ||
        !settings.output_height)
        return 3840.0f;

    const float zoom = std::max(settings.zoom, 1.0f);
    const float aspect = static_cast<float>(settings.output_width) /
                         static_cast<float>(settings.output_height);
    const float envelope_width = source_width / zoom;
    const float envelope_height = source_height / zoom;

    float crop_width = envelope_width;
    float crop_height = crop_width / aspect;
    if (crop_height > envelope_height) {
        crop_height = envelope_height;
        crop_width = crop_height * aspect;
    }

    const float travel_x =
        std::max(0.0f, static_cast<float>(source_width) - crop_width);
    const float travel_y =
        std::max(0.0f, static_cast<float>(source_height) - crop_height);
    return std::max(1.0f, std::max(travel_x, travel_y));
}

void destroy_stages(TrackFilter *filter)
{
    for (auto &slot : filter->stages) {
        if (slot.surface)
            gs_stagesurface_destroy(slot.surface);
        slot = {};
    }
    filter->staged_width = 0;
    filter->staged_height = 0;
    filter->stage_write_index = 0;
}

bool ensure_stages(TrackFilter *filter, uint32_t width, uint32_t height)
{
    if (filter->staged_width == width && filter->staged_height == height &&
        filter->stages[0].surface && filter->stages[1].surface)
        return true;

    destroy_stages(filter);
    for (auto &slot : filter->stages) {
        slot.surface = gs_stagesurface_create(width, height, GS_RGBA);
        if (!slot.surface) {
            destroy_stages(filter);
            return false;
        }
    }
    filter->staged_width = width;
    filter->staged_height = height;
    return true;
}

// Update source-dependent properties at most once per second. The actual
// source drawing and last-frame fallback live in FrameCapture.
void update_source_metadata(TrackFilter *filter, uint32_t width,
                            uint32_t height)
{
    filter->source_width = width;
    filter->source_height = height;

    const uint64_t now = monotonic_us();
    if (filter->last_fps_probe_us &&
        now - filter->last_fps_probe_us < 1000000ULL)
        return;

    obs_source_t *target = obs_filter_get_target(filter->source);
    if (!target)
        return;

    const int previous_limit = filter->source_fps_limit;
    filter->source_fps_limit = source_fps_from_settings(target);
    filter->last_fps_probe_us = now;
    if (filter->source_fps_limit != previous_limit)
        obs_source_update_properties(filter->source);
}

bool render_inference_texture(TrackFilter *filter, gs_texture_t *source,
                              uint32_t width, uint32_t height)
{
    gs_texrender_reset(filter->inference_render);
    if (!gs_texrender_begin(filter->inference_render, width, height))
        return false;

    struct vec4 clear_color;
    vec4_zero(&clear_color);
    gs_clear(GS_CLEAR_COLOR, &clear_color, 0.0f, 0);
    gs_projection_push();
    gs_matrix_push();
    gs_matrix_identity();
    gs_ortho(0.0f, static_cast<float>(width), 0.0f,
             static_cast<float>(height), -100.0f, 100.0f);

    gs_effect_t *default_effect = obs_get_base_effect(OBS_EFFECT_DEFAULT);
    gs_eparam_t *image = gs_effect_get_param_by_name(default_effect, "image");
    gs_effect_set_texture(image, source);
    while (gs_effect_loop(default_effect, "Draw"))
        gs_draw_sprite(source, 0, width, height);

    gs_matrix_pop();
    gs_projection_pop();
    gs_texrender_end(filter->inference_render);
    return true;
}

std::vector<uint64_t> visible_person_ids(
    const std::vector<TrackedPersonView> &people)
{
    std::vector<uint64_t> ids;
    ids.reserve(people.size());
    for (const auto &person : people)
        ids.push_back(person.id);
    return ids;
}

void store_selected_person(TrackFilter *filter, uint64_t id)
{
    if (!filter || !filter->source)
        return;

    obs_data_t *settings = obs_source_get_settings(filter->source);
    if (!settings)
        return;

    filter->internal_selection_update.store(true);
    obs_data_set_int(settings, "selected_person",
                     static_cast<long long>(id));
    obs_source_update(filter->source, settings);
    filter->internal_selection_update.store(false);
    obs_data_release(settings);
}

void initialize_bridge_if_needed(TrackFilter *filter)
{
    if (filter->bridge_initialization_attempted)
        return;
    filter->bridge_initialization_attempted = true;

    if (!filter->mediapipe.load(filter->bridge_path, filter->resource_root,
                                filter->graph_path, filter->delegate)) {
        blog(LOG_ERROR, "[Tracking Person] MediaPipe bridge: %s",
             filter->mediapipe.error().c_str());
        return;
    }
#ifdef __APPLE__
    if (filter->delegate == TRACK_MP_DELEGATE_GPU)
        blog(LOG_INFO, "[Tracking Person] GPU (Metal): detector and pose landmark models initialized");
    else
        blog(LOG_INFO, "[Tracking Person] CPU: pose models initialized");
#endif
}

void consume_latest_result(TrackFilter *filter)
{
    const std::string runtime_error = filter->mediapipe.runtime_error();
    if (!runtime_error.empty() &&
        runtime_error != filter->last_bridge_runtime_error) {
        blog(LOG_ERROR, "[Tracking Person] MediaPipe runtime: %s",
             runtime_error.c_str());
        filter->last_bridge_runtime_error = runtime_error;
    } else if (runtime_error.empty()) {
        filter->last_bridge_runtime_error.clear();
    }

    track_mp_result result{};
    if (!filter->mediapipe.latest(result))
        return;
    if (result.completed_timestamp_us == 0 ||
        result.completed_timestamp_us == filter->last_result_timestamp_us)
        return;

    filter->last_result_timestamp_us = result.completed_timestamp_us;

    track_mp_result selected_result{};
    selected_result.completed_timestamp_us = result.completed_timestamp_us;
    bool selection_changed = false;
    bool people_changed = false;
    uint64_t selection_to_store = 0;

    {
        std::lock_guard<std::mutex> lock(filter->people_mutex);

        filter->people.update(result, filter->selected_person_id);
        const auto visible = filter->people.visible_people();
        const auto current_ids = visible_person_ids(visible);
        people_changed = current_ids != filter->visible_person_ids;
        filter->visible_person_ids = current_ids;

#ifdef TRACK_ENABLE_DOCK
        const auto requested = filter->dock_state->requested.exchange(0);
        if (requested && requested != filter->selected_person_id) {
            auto person = filter->people.person(requested);
            if (person && person->visible) {
                filter->selected_person_id = requested;
                selection_changed = true;
            }
        }
#endif
        auto selected = filter->people.person(filter->selected_person_id);

        if (filter->selected_person_id == 0) {
            selected = filter->people.closest_to_center();
            if (selected) {
                filter->selected_person_id = selected->id;
                selection_changed = true;
            }
        } else if (!selected || !selected->visible) {
            const bool within_grace =
                selected && result.completed_timestamp_us >=
                                selected->last_seen_us &&
                result.completed_timestamp_us - selected->last_seen_us <
                    kSelectionLossGraceUs;

            if (!within_grace && !visible.empty()) {
                auto fallback = filter->people.nearest_visible(
                    selected ? selected->center_x : filter->last_selected_x,
                    selected ? selected->center_y : filter->last_selected_y);
                if (fallback) {
                    filter->selected_person_id = fallback->id;
                    selected = fallback;
                    selection_changed = true;
                }
            }
        }

        if (selected && selected->visible &&
            selected->id == filter->selected_person_id) {
            selected_result.has_pose = 1;
            selected_result.center_x = selected->center_x;
            selected_result.head_y = selected->head_y;
            filter->last_selected_x = selected->center_x;
            filter->last_selected_y = selected->center_y;
        }

#ifdef TRACK_ENABLE_DOCK
        if (filter->dock_state->watching.load(std::memory_order_relaxed))
            filter->dock_state->publish(visible, filter->selected_person_id,
                                        track_dock::now_us(), result.completed_timestamp_us);
#endif
        if (selection_changed)
            selection_to_store = filter->selected_person_id;
    }

    /*
     * A different selected person is just a new target for TrackerState.
     * Because the tracker is not reset, the crop moves to that target using
     * the same smoothing as normal camera movement.
     */
    filter->tracker.update(selected_result, filter->source_width,
                           filter->source_height);

    if (selection_changed)
        store_selected_person(filter, selection_to_store);
    if (people_changed || selection_changed)
        obs_source_update_properties(filter->source);
}

void stage_and_submit(TrackFilter *filter, gs_texture_t *inference_texture,
                      uint32_t width, uint32_t height)
{
    initialize_bridge_if_needed(filter);
    if (!filter->mediapipe.ready())
        return;

    consume_latest_result(filter);

    const uint64_t now = monotonic_us();
    const int effective_fps = std::clamp(
        std::min(filter->inference_fps, filter->source_fps_limit), 1, 240);
    const uint64_t interval =
        1000000ULL / static_cast<uint64_t>(effective_fps);
    if (filter->last_submit_us && now - filter->last_submit_us < interval)
        return;

    if (!ensure_stages(filter, width, height))
        return;

    const size_t read_index = (filter->stage_write_index + 1) % kStageCount;
    StageSlot &read_slot = filter->stages[read_index];
    if (read_slot.contains_frame) {
        uint8_t *data = nullptr;
        uint32_t linesize = 0;
        if (gs_stagesurface_map(read_slot.surface, &data, &linesize)) {
            filter->timestamp_us = std::max(filter->timestamp_us + 1, now);
            if (filter->mediapipe.submit_rgba(
                    data, static_cast<int>(linesize), static_cast<int>(width),
                    static_cast<int>(height), filter->timestamp_us)) {
                filter->last_submit_us = now;
#ifdef TRACK_ENABLE_DOCK
                filter->dock_state->remember(data, linesize, width, height,
                                             filter->timestamp_us, track_dock::now_us());
#endif
            } else {
                const std::string submit_error =
                    filter->mediapipe.runtime_error();
                if (!submit_error.empty() &&
                    submit_error != filter->last_bridge_runtime_error) {
                    blog(LOG_ERROR, "[Tracking Person] MediaPipe submit: %s",
                         submit_error.c_str());
                    filter->last_bridge_runtime_error = submit_error;
                }
            }
            gs_stagesurface_unmap(read_slot.surface);
        }
        read_slot.contains_frame = false;
    }

    StageSlot &write_slot = filter->stages[filter->stage_write_index];
    gs_stage_texture(write_slot.surface, inference_texture);
    write_slot.contains_frame = true;
    filter->stage_write_index = read_index;
}

void draw_crop(TrackFilter *filter, gs_texture_t *texture)
{
    const CropRect crop =
        filter->tracker.crop(filter->source_width, filter->source_height);
    struct vec4 crop_vector;
    vec4_set(&crop_vector, crop.x, crop.y, crop.width, crop.height);
    gs_effect_set_texture(filter->image_param, texture);
    gs_effect_set_vec4(filter->crop_param, &crop_vector);

    while (gs_effect_loop(filter->crop_effect, "Draw")) {
        gs_draw_sprite(texture, 0, filter->settings.output_width,
                       filter->settings.output_height);
    }
}

const char *filter_name(void *)
{
    return obs_module_text("TrackFilter.Name");
}

void filter_defaults(obs_data_t *settings)
{
    obs_data_set_default_int(settings, "output_width", 492);
    obs_data_set_default_int(settings, "output_height", 640);
    obs_data_set_default_double(settings, "zoom", 1.5);
    obs_data_set_default_double(settings, "head_margin", -0.5);
    obs_data_set_default_double(settings, "smoothing", 0.10);
    obs_data_set_default_double(settings, "deadzone", 15.0);
    obs_data_set_default_int(settings, "inference_fps", 30);
    obs_data_set_default_double(settings, "detection_scale", 0.5);
    obs_data_set_default_int(settings, "selected_person", 0);
    obs_data_set_default_bool(settings, "advanced", false);
    obs_data_set_default_int(settings, "delegate", track_delegate::default_delegate);
}

bool advanced_group_modified(obs_properties_t *,
                             obs_property_t *property,
                             obs_data_t *settings)
{
    const bool expanded = obs_data_get_bool(settings, "advanced");
    obs_properties_t *content = obs_property_group_content(property);
    if (!content)
        return false;

    obs_property_t *child = obs_properties_first(content);
    while (child) {
        obs_property_set_visible(child, expanded);
        obs_property_next(&child);
    }

    /*
     * Force OBS to rebuild the properties layout so hidden children are
     * removed from the form instead of merely becoming disabled.
     */
    return true;
}

obs_properties_t *filter_properties(void *data)
{
    auto *filter = static_cast<TrackFilter *>(data);
    const uint32_t source_width = filter ? filter->source_width : 0;
    const uint32_t source_height = filter ? filter->source_height : 0;
    const int fps_max = filter ? std::max(1, filter->source_fps_limit)
                               : obs_fps_limit();
    const float scale_min = minimum_detection_scale(source_width, source_height);
    const float zoom_max = maximum_zoom(source_width, source_height);
    const float deadzone_max = filter
                                   ? maximum_deadzone(source_width, source_height,
                                                      filter->settings)
                                   : 3840.0f;

    std::vector<TrackedPersonView> visible;
    bool advanced_expanded = false;
    if (filter) {
        std::lock_guard<std::mutex> lock(filter->people_mutex);
        visible = filter->people.visible_people();

        obs_data_t *current_settings = obs_source_get_settings(filter->source);
        if (current_settings) {
            advanced_expanded =
                obs_data_get_bool(current_settings, "advanced");
            obs_data_release(current_settings);
        }
    }

    obs_properties_t *props = obs_properties_create();

    /*
     * Target selection is intentionally the first property in the filter:
     * the person is chosen before any crop/output configuration.
     */
    obs_property_t *people_list = obs_properties_add_list(
        props, "selected_person", obs_module_text("TrackFilter.TargetPerson"),
        OBS_COMBO_TYPE_LIST, OBS_COMBO_FORMAT_INT);

    if (visible.empty()) {
        const size_t index = obs_property_list_add_int(
            people_list, obs_module_text("TrackFilter.NoPersons"), 0);
        obs_property_list_item_disable(people_list, index, true);
    } else {
        size_t display_index = 1;
        for (const auto &person : visible) {
            char label[128];
            std::snprintf(label, sizeof(label), "%s %zu",
                          obs_module_text("TrackFilter.PersonItem"),
                          display_index++);
            obs_property_list_add_int(
                people_list, label, static_cast<long long>(person.id));
        }
    }

    obs_properties_add_int(props, "output_width",
                           obs_module_text("TrackFilter.OutputWidth"),
                           64, 8192, 1);
    obs_properties_add_int(props, "output_height",
                           obs_module_text("TrackFilter.OutputHeight"),
                           64, 8192, 1);
    obs_properties_add_float_slider(props, "zoom",
                                    obs_module_text("TrackFilter.Zoom"),
                                    1.0, zoom_max, 0.01);
    obs_properties_add_float_slider(props, "smoothing",
                                    obs_module_text("TrackFilter.Smoothing"),
                                    0.01, 1.0, 0.01);
    obs_properties_add_float_slider(props, "deadzone",
                                    obs_module_text("TrackFilter.Deadzone"),
                                    0.0, deadzone_max, 1.0);

    /*
     * libobs has no separate "collapsible" group type. A checkable group gives
     * us a clickable native group header; the modified callback then removes
     * the nested properties from the layout while the group is closed.
     */
    obs_properties_t *advanced = obs_properties_create();

    obs_property_t *head_margin = obs_properties_add_float_slider(
        advanced, "head_margin", obs_module_text("TrackFilter.HeadMargin"),
        -1.0, 1.0, 0.01);
    obs_property_t *inference_fps = obs_properties_add_int_slider(
        advanced, "inference_fps",
        obs_module_text("TrackFilter.InferenceFps"), 1, fps_max, 1);
    obs_property_t *detection_scale = obs_properties_add_float_slider(
        advanced, "detection_scale",
        obs_module_text("TrackFilter.DetectionScale"),
        scale_min, 1.0, 0.05);

    obs_property_t *delegate = obs_properties_add_list(
        advanced, "delegate", obs_module_text("TrackFilter.Delegate"),
        OBS_COMBO_TYPE_LIST, OBS_COMBO_FORMAT_INT);
    obs_property_list_add_int(delegate, obs_module_text("TrackFilter.DelegateCpu"),
                              TRACK_MP_DELEGATE_CPU);
    const size_t gpu_index = obs_property_list_add_int(
        delegate, obs_module_text("TrackFilter.DelegateGpu"), TRACK_MP_DELEGATE_GPU);
    obs_property_list_item_disable(delegate, gpu_index,
                                   !track_delegate::platform_gpu_supported);

    obs_property_set_visible(head_margin, advanced_expanded);
    obs_property_set_visible(inference_fps, advanced_expanded);
    obs_property_set_visible(detection_scale, advanced_expanded);
    obs_property_set_visible(delegate, advanced_expanded);

    obs_property_t *advanced_group = obs_properties_add_group(
        props, "advanced", obs_module_text("TrackFilter.Advanced"),
        OBS_GROUP_CHECKABLE, advanced);
    obs_property_set_modified_callback(advanced_group,
                                       advanced_group_modified);
    return props;
}

void filter_update(void *data, obs_data_t *settings)
{
    auto *filter = static_cast<TrackFilter *>(data);
    const track_mp_delegate previous_delegate = filter->delegate;

    if (!filter->internal_selection_update.load()) {
        const int64_t requested =
            obs_data_get_int(settings, "selected_person");
        if (requested > 0) {
            std::lock_guard<std::mutex> lock(filter->people_mutex);
            const auto person =
                filter->people.person(static_cast<uint64_t>(requested));
            if (person && person->visible)
                filter->selected_person_id =
                    static_cast<uint64_t>(requested);
        }
    }

    filter->settings.output_width = static_cast<uint32_t>(std::clamp<int64_t>(
        obs_data_get_int(settings, "output_width"), 64, 8192));
    filter->settings.output_height = static_cast<uint32_t>(std::clamp<int64_t>(
        obs_data_get_int(settings, "output_height"), 64, 8192));
    filter->settings.zoom = std::clamp(
        static_cast<float>(obs_data_get_double(settings, "zoom")),
        1.0f, maximum_zoom(filter->source_width, filter->source_height));
    filter->settings.head_margin_factor = std::clamp(
        static_cast<float>(obs_data_get_double(settings, "head_margin")),
        -1.0f, 1.0f);
    filter->settings.smoothing = std::clamp(
        static_cast<float>(obs_data_get_double(settings, "smoothing")),
        0.01f, 1.0f);
    const float deadzone_max = maximum_deadzone(
        filter->source_width, filter->source_height, filter->settings);
    filter->settings.deadzone_px = std::clamp(
        static_cast<float>(obs_data_get_double(settings, "deadzone")),
        0.0f, deadzone_max);

    const float min_scale = minimum_detection_scale(
        filter->source_width, filter->source_height);
    filter->detection_scale = std::clamp(
        static_cast<float>(obs_data_get_double(settings, "detection_scale")),
        min_scale, 1.0f);
    const auto requested_delegate = obs_data_get_int(settings, "delegate");
    filter->delegate = track_delegate::select(requested_delegate,
                                              track_delegate::platform_gpu_supported);
    if (requested_delegate != filter->delegate)
        obs_data_set_int(settings, "delegate", filter->delegate);
    filter->tracker.set_settings(filter->settings);

    const int fps_max = std::max(1, filter->source_fps_limit);
    filter->inference_fps = std::clamp(
        static_cast<int>(obs_data_get_int(settings, "inference_fps")),
        1, fps_max);
    if (filter->inference_fps != obs_data_get_int(settings, "inference_fps"))
        obs_data_set_int(settings, "inference_fps", filter->inference_fps);

    if (filter->bridge_initialization_attempted &&
        previous_delegate != filter->delegate) {
        filter->mediapipe.unload();
        filter->bridge_initialization_attempted = false;
        filter->last_bridge_runtime_error.clear();
        filter->last_result_timestamp_us = 0;
        filter->last_submit_us = 0;
        filter->tracker.reset();
#ifdef TRACK_ENABLE_DOCK
        filter->dock_state->reset();
#endif
        {
            std::lock_guard<std::mutex> lock(filter->people_mutex);
            filter->people.reset();
            filter->selected_person_id = 0;
            filter->visible_person_ids.clear();
        }
    }
}

void *filter_create(obs_data_t *settings, obs_source_t *source)
{
    auto *filter = new TrackFilter;
    filter->source = source;
    filter->source_fps_limit = obs_fps_limit();

#ifdef __APPLE__
    // dyld expands @loader_path relative to this plug-in, also when OBS is moved.
    filter->bridge_path = "@loader_path/../Frameworks/libtrack_mediapipe.dylib";
#else
    const char *module_binary = obs_get_module_binary_path(obs_current_module());
    if (module_binary && *module_binary) {
        std::string binary_path = module_binary;
        const size_t separator = binary_path.find_last_of("/\\");
        const bool looks_like_file =
            (binary_path.size() >= 3 &&
             binary_path.compare(binary_path.size() - 3, 3, ".so") == 0) ||
            (binary_path.size() >= 4 &&
             binary_path.compare(binary_path.size() - 4, 4, ".dll") == 0) ||
            (binary_path.size() >= 6 &&
             binary_path.compare(binary_path.size() - 6, 6, ".dylib") == 0);
        const std::string binary_directory =
            looks_like_file && separator != std::string::npos
                ? binary_path.substr(0, separator)
                : binary_path;
#ifdef _WIN32
        filter->bridge_path = binary_directory + "/track_mediapipe.dll";
#else
        filter->bridge_path = binary_directory +
                              "/obs-track-filter-runtime/libtrack_mediapipe.so";
#endif
    } else {
#ifdef _WIN32
        filter->bridge_path = "track_mediapipe.dll";
#else
        filter->bridge_path = "obs-track-filter-runtime/libtrack_mediapipe.so";
#endif
    }

#endif

    char *resource_path = obs_module_file("mediapipe");
    char *graph_path = obs_module_file("mediapipe/pose_landmarker_lite.task");
    if (resource_path) {
        filter->resource_root = resource_path;
        bfree(resource_path);
    }
    if (graph_path) {
        filter->graph_path = graph_path;
        bfree(graph_path);
    }

    obs_enter_graphics();
    if (!filter->capture.init())
        blog(LOG_ERROR, "[Tracking Person] cannot create frame capture buffers");
    filter->inference_render = gs_texrender_create(GS_RGBA, GS_ZS_NONE);
    char *effect_path = obs_module_file("effects/track_crop.effect");
    char *errors = nullptr;
    if (effect_path)
        filter->crop_effect = gs_effect_create_from_file(effect_path, &errors);
    if (effect_path)
        bfree(effect_path);
    if (errors) {
        blog(LOG_ERROR, "[Tracking Person] effect: %s", errors);
        bfree(errors);
    }
    if (filter->crop_effect) {
        filter->image_param =
            gs_effect_get_param_by_name(filter->crop_effect, "image");
        filter->crop_param =
            gs_effect_get_param_by_name(filter->crop_effect, "crop_rect");
    }
    obs_leave_graphics();

    filter_update(filter, settings);
#ifdef TRACK_ENABLE_DOCK
    track_dock::register_filter(source, filter->dock_state);
#endif
    return filter;
}

void filter_destroy(void *data)
{
    auto *filter = static_cast<TrackFilter *>(data);
    if (!filter)
        return;
#ifdef TRACK_ENABLE_DOCK
    track_dock::unregister_filter(filter->source);
    filter->dock_state->watch(false);
    filter->dock_state->reset();
#endif
    filter->mediapipe.unload();

    obs_enter_graphics();
    destroy_stages(filter);
    if (filter->crop_effect)
        gs_effect_destroy(filter->crop_effect);
    if (filter->inference_render)
        gs_texrender_destroy(filter->inference_render);
    filter->capture.destroy();
    obs_leave_graphics();
    delete filter;
}

void filter_tick(void *data, float seconds)
{
    auto *filter = static_cast<TrackFilter *>(data);
    filter->capture.begin_tick();
    consume_latest_result(filter);
    filter->tracker.tick(std::max(seconds, 0.0f), filter->source_width,
                         filter->source_height);
}

void filter_render(void *data, gs_effect_t *)
{
    auto *filter = static_cast<TrackFilter *>(data);
    if (!filter->inference_render || !filter->crop_effect ||
        !filter->image_param || !filter->crop_param) {
        obs_source_skip_video_filter(filter->source);
        return;
    }

    const FrameCapture::Frame captured =
        filter->capture.capture(filter->source);
    if (!captured.texture) {
        // On a missed frame, show the original source instead of an empty
        // RGBA texture.  FrameCapture first tries its bounded cached fallback.
        obs_source_skip_video_filter(filter->source);
        return;
    }

    update_source_metadata(filter, captured.width, captured.height);

    // Do not duplicate GPU downscale, CPU readback or MediaPipe inference if
    // OBS renders the filter more than once per video tick. Also don't submit
    // a cached frame after a transient capture failure.
    if (captured.fresh) {
        const float min_scale = minimum_detection_scale(
            filter->source_width, filter->source_height);
        const float scale =
            std::clamp(filter->detection_scale, min_scale, 1.0f);
        const uint32_t inference_width = std::max<uint32_t>(
            kMinInferenceDimension,
            static_cast<uint32_t>(filter->source_width * scale));
        const uint32_t inference_height = std::max<uint32_t>(
            kMinInferenceDimension,
            static_cast<uint32_t>(filter->source_height * scale));

        if (render_inference_texture(filter, captured.texture, inference_width,
                                     inference_height)) {
            gs_texture_t *inference_texture =
                gs_texrender_get_texture(filter->inference_render);
            if (inference_texture)
                stage_and_submit(filter, inference_texture, inference_width,
                                 inference_height);
        }
    }

    draw_crop(filter, captured.texture);
}

uint32_t filter_width(void *data)
{
    return static_cast<TrackFilter *>(data)->settings.output_width;
}

uint32_t filter_height(void *data)
{
    return static_cast<TrackFilter *>(data)->settings.output_height;
}

obs_source_info make_filter_info()
{
    obs_source_info info{};
    info.id = kSourceId; // Keep stable so existing OBS scene collections load.
    info.type = OBS_SOURCE_TYPE_FILTER;
    info.output_flags = OBS_SOURCE_VIDEO | OBS_SOURCE_CUSTOM_DRAW;
    info.get_name = filter_name;
    info.create = filter_create;
    info.destroy = filter_destroy;
    info.get_width = filter_width;
    info.get_height = filter_height;
    info.get_defaults = filter_defaults;
    info.get_properties = filter_properties;
    info.update = filter_update;
    info.video_tick = filter_tick;
    info.video_render = filter_render;
    return info;
}
} // namespace

bool obs_module_load(void)
{
    static obs_source_info filter_info = make_filter_info();
    obs_register_source(&filter_info);
#ifdef TRACK_ENABLE_DOCK
    track_dock::initialize();
#endif
    return true;
}

void obs_module_post_load(void)
{
#ifdef TRACK_ENABLE_DOCK
    // Retry if the OBS frontend was not ready during module_load.
    track_dock::initialize();
#endif
}

void obs_module_unload(void)
{
#ifdef TRACK_ENABLE_DOCK
    track_dock::shutdown();
#endif
}
