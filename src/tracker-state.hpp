#pragma once

#include "track_mediapipe_bridge.h"

#include <cstdint>

struct TrackerSettings {
    uint32_t output_width = 492;
    uint32_t output_height = 640;
    float zoom = 1.5f;
    float head_margin_factor = -0.5f;
    float smoothing = 0.10f;
    float deadzone_px = 15.0f;
};

struct CropRect {
    float x = 0.0f;
    float y = 0.0f;
    float width = 1.0f;
    float height = 1.0f;
};

class TrackerState {
public:
    void reset();
    void set_settings(const TrackerSettings &settings);
    void update(const track_mp_result &result, uint32_t source_width,
                uint32_t source_height);
    void tick(float seconds, uint32_t source_width, uint32_t source_height);
    CropRect crop(uint32_t source_width, uint32_t source_height) const;

    bool has_target() const { return has_target_; }

private:
    static float clamp(float value, float low, float high);
    static float time_adjusted_factor(float factor_at_30_fps, float seconds);
    static float approach(float current, float target, float factor,
                          float deadzone);
    void calculate_crop_size(uint32_t source_width, uint32_t source_height,
                             float &width, float &height) const;
    void update_target_offset(uint32_t source_width, uint32_t source_height);
    void ensure_geometry(uint32_t source_width, uint32_t source_height);

    TrackerSettings settings_{};
    bool initialized_ = false;
    bool has_target_ = false;
    bool geometry_dirty_ = true;
    uint64_t last_result_timestamp_ = 0;
    float offset_x_ = 0.0f;
    float offset_y_ = 0.0f;
    float target_offset_x_ = 0.0f;
    float target_offset_y_ = 0.0f;
    float last_center_x_ = 0.0f;
    float last_center_y_ = 0.0f;
    uint32_t last_source_width_ = 0;
    uint32_t last_source_height_ = 0;
};
