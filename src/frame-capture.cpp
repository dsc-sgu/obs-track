#include "frame-capture.hpp"
#include "frame-capture-policy.hpp"

#include <graphics/vec4.h>
#include <util/platform.h>


bool FrameCapture::init()
{
    destroy();
    renders_[0] = gs_texrender_create(GS_RGBA, GS_ZS_NONE);
    renders_[1] = gs_texrender_create(GS_RGBA, GS_ZS_NONE);
    if (!renders_[0] || !renders_[1]) {
        destroy();
        return false;
    }
    return true;
}

void FrameCapture::destroy()
{
    for (auto &render : renders_) {
        if (render)
            gs_texrender_destroy(render);
        render = nullptr;
    }
    active_ = 0;
    captured_width_ = 0;
    captured_height_ = 0;
    captured_us_ = 0;
    have_good_frame_ = false;
    attempted_this_tick_ = false;
}

FrameCapture::Frame FrameCapture::cached(uint64_t now_us, uint32_t desired_width,
                                         uint32_t desired_height) const
{
    const bool dimensions_match =
        (!desired_width || desired_width == captured_width_) &&
        (!desired_height || desired_height == captured_height_);
    const auto age = now_us >= captured_us_ ? now_us - captured_us_ : UINT64_MAX;
    if (!track::can_reuse_capture(have_good_frame_, dimensions_match, age))
        return {};
    return {gs_texrender_get_texture(renders_[active_]), captured_width_,
            captured_height_, false};
}

FrameCapture::Frame FrameCapture::capture(obs_source_t *filter_source)
{
    const uint64_t now_us = os_gettime_ns() / 1000ULL;

    // OBS can request the same filter multiple times for scene/projector/
    // preview in one video tick.  Do not recapture an already processed frame.
    if (attempted_this_tick_)
        return cached(now_us, captured_width_, captured_height_);
    attempted_this_tick_ = true;

    obs_source_t *target = obs_filter_get_target(filter_source);
    if (!target)
        return cached(now_us, 0, 0);

    const uint32_t width = obs_source_get_base_width(target);
    const uint32_t height = obs_source_get_base_height(target);
    if (!width || !height)
        return cached(now_us, 0, 0);

    // Render into the INACTIVE buffer so failure cannot destroy the last good
    // frame. Swap the buffers only after texrender_end().
    gs_texrender_t *next = renders_[1 - active_];
    if (!next)
        return cached(now_us, width, height);
    gs_texrender_reset(next);
    if (!gs_texrender_begin(next, width, height))
        return cached(now_us, width, height);

    struct vec4 clear_color;
    vec4_zero(&clear_color);
    gs_clear(GS_CLEAR_COLOR, &clear_color, 0.0f, 0);
    gs_projection_push();
    gs_matrix_push();
    gs_matrix_identity();
    gs_ortho(0.0f, static_cast<float>(width), 0.0f,
             static_cast<float>(height), -100.0f, 100.0f);
    gs_blend_state_push();
    gs_blend_function(GS_BLEND_ONE, GS_BLEND_ZERO);

    const uint32_t flags = obs_source_get_output_flags(target);
    const bool default_parent = track::render_parent_directly(
        target == obs_filter_get_parent(filter_source),
        (flags & OBS_SOURCE_CUSTOM_DRAW) != 0,
        (flags & OBS_SOURCE_ASYNC) != 0);
    if (default_parent)
        obs_source_default_render(target);
    else
        obs_source_video_render(target);

    gs_blend_state_pop();
    gs_matrix_pop();
    gs_projection_pop();
    gs_texrender_end(next);

    active_ = 1 - active_;
    captured_width_ = width;
    captured_height_ = height;
    captured_us_ = now_us;
    gs_texture_t *rendered_texture = gs_texrender_get_texture(renders_[active_]);
    have_good_frame_ = rendered_texture != nullptr;
    return {rendered_texture, width, height, have_good_frame_};
}
