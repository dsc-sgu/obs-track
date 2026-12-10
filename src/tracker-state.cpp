#include "tracker-state.hpp"

#include <algorithm>
#include <cmath>

void TrackerState::reset()
{
    initialized_ = false;
    has_target_ = false;
    geometry_dirty_ = true;
    last_result_timestamp_ = 0;
    offset_x_ = 0.0f;
    offset_y_ = 0.0f;
    target_offset_x_ = 0.0f;
    target_offset_y_ = 0.0f;
    last_center_x_ = 0.0f;
    last_center_y_ = 0.0f;
    last_source_width_ = 0;
    last_source_height_ = 0;
}

void TrackerState::set_settings(const TrackerSettings &settings)
{
    settings_ = settings;
    geometry_dirty_ = true;
}

float TrackerState::clamp(float value, float low, float high)
{
    return std::max(low, std::min(high, value));
}

float TrackerState::time_adjusted_factor(float factor_at_30_fps,
                                         float seconds)
{
    const float base = clamp(factor_at_30_fps, 0.0f, 1.0f);
    if (base <= 0.0f || seconds <= 0.0f)
        return 0.0f;
    if (base >= 1.0f)
        return 1.0f;
    return 1.0f - std::pow(1.0f - base, seconds * 30.0f);
}

float TrackerState::approach(float current, float target, float factor,
                             float deadzone)
{
    const float difference = target - current;
    if (std::fabs(difference) <= std::max(deadzone, 0.0f))
        return current;
    return current + difference * clamp(factor, 0.0f, 1.0f);
}

void TrackerState::calculate_crop_size(uint32_t source_width,
                                       uint32_t source_height, float &width,
                                       float &height) const
{
    if (!source_width || !source_height) {
        width = height = 1.0f;
        return;
    }

    const float aspect = static_cast<float>(settings_.output_width) /
                         static_cast<float>(settings_.output_height);
    const float zoom = std::max(settings_.zoom, 1.0f);
    const float max_width =
        std::max(1.0f, static_cast<float>(source_width) / zoom);
    const float max_height =
        std::max(1.0f, static_cast<float>(source_height) / zoom);

    width = max_width;
    height = width / aspect;
    if (height > max_height) {
        height = max_height;
        width = height * aspect;
    }

    width = std::min(width, static_cast<float>(source_width));
    height = std::min(height, static_cast<float>(source_height));
}

void TrackerState::update_target_offset(uint32_t source_width,
                                        uint32_t source_height)
{
    float crop_width = 1.0f;
    float crop_height = 1.0f;
    calculate_crop_size(source_width, source_height, crop_width, crop_height);

    const float vertical_anchor =
        (1.0f + settings_.head_margin_factor) * 0.5f;
    target_offset_x_ = clamp(last_center_x_ - crop_width * 0.5f, 0.0f,
                             static_cast<float>(source_width) - crop_width);
    target_offset_y_ = clamp(last_center_y_ - crop_height * vertical_anchor,
                             0.0f,
                             static_cast<float>(source_height) - crop_height);
}

void TrackerState::ensure_geometry(uint32_t source_width,
                                   uint32_t source_height)
{
    if (!source_width || !source_height)
        return;

    const bool source_changed = source_width != last_source_width_ ||
                                source_height != last_source_height_;
    if (!initialized_) {
        float crop_width = 1.0f;
        float crop_height = 1.0f;
        calculate_crop_size(source_width, source_height, crop_width,
                            crop_height);
        offset_x_ = (static_cast<float>(source_width) - crop_width) * 0.5f;
        offset_y_ = (static_cast<float>(source_height) - crop_height) * 0.5f;
        target_offset_x_ = offset_x_;
        target_offset_y_ = offset_y_;
        initialized_ = true;
        geometry_dirty_ = false;
    } else if (source_changed) {
        const float scale_x = last_source_width_ > 0
                                  ? static_cast<float>(source_width) /
                                        last_source_width_
                                  : 1.0f;
        const float scale_y = last_source_height_ > 0
                                  ? static_cast<float>(source_height) /
                                        last_source_height_
                                  : 1.0f;
        offset_x_ *= scale_x;
        offset_y_ *= scale_y;
        last_center_x_ *= scale_x;
        last_center_y_ *= scale_y;
        geometry_dirty_ = true;
    }

    last_source_width_ = source_width;
    last_source_height_ = source_height;

    if (geometry_dirty_) {
        if (has_target_) {
            update_target_offset(source_width, source_height);
        } else {
            float crop_width = 1.0f;
            float crop_height = 1.0f;
            calculate_crop_size(source_width, source_height, crop_width,
                                crop_height);
            target_offset_x_ = clamp(
                offset_x_, 0.0f,
                static_cast<float>(source_width) - crop_width);
            target_offset_y_ = clamp(
                offset_y_, 0.0f,
                static_cast<float>(source_height) - crop_height);
        }
        geometry_dirty_ = false;
    }
}

void TrackerState::update(const track_mp_result &result,
                          uint32_t source_width, uint32_t source_height)
{
    if (!source_width || !source_height)
        return;
    ensure_geometry(source_width, source_height);

    const bool new_result = result.completed_timestamp_us != 0 &&
                            result.completed_timestamp_us !=
                                last_result_timestamp_;
    if (!new_result)
        return;
    last_result_timestamp_ = result.completed_timestamp_us;

    // Keep the last crop until tracking data becomes available again.
    if (!result.has_pose) {
        target_offset_x_ = offset_x_;
        target_offset_y_ = offset_y_;
        return;
    }

    const bool first_acquisition = !has_target_;
    last_center_x_ = clamp(result.center_x, 0.0f, 1.0f) * source_width;
    last_center_y_ = clamp(result.head_y, 0.0f, 1.0f) * source_height;
    has_target_ = true;
    update_target_offset(source_width, source_height);

    if (first_acquisition) {
        offset_x_ = target_offset_x_;
        offset_y_ = target_offset_y_;
    }
}

void TrackerState::tick(float seconds, uint32_t source_width,
                        uint32_t source_height)
{
    if (!source_width || !source_height)
        return;
    ensure_geometry(source_width, source_height);

    const float factor =
        time_adjusted_factor(settings_.smoothing, std::max(seconds, 0.0f));
    offset_x_ = approach(offset_x_, target_offset_x_, factor,
                         settings_.deadzone_px);
    offset_y_ = approach(offset_y_, target_offset_y_, factor,
                         settings_.deadzone_px);
}

CropRect TrackerState::crop(uint32_t source_width,
                            uint32_t source_height) const
{
    CropRect output{};
    if (!source_width || !source_height)
        return output;

    float crop_width = 1.0f;
    float crop_height = 1.0f;
    calculate_crop_size(source_width, source_height, crop_width, crop_height);

    const float max_x = static_cast<float>(source_width) - crop_width;
    const float max_y = static_cast<float>(source_height) - crop_height;
    const float x = clamp(offset_x_, 0.0f, std::max(max_x, 0.0f));
    const float y = clamp(offset_y_, 0.0f, std::max(max_y, 0.0f));

    output.x = x / source_width;
    output.y = y / source_height;
    output.width = crop_width / source_width;
    output.height = crop_height / source_height;
    return output;
}
