#pragma once

#include "track_mediapipe_bridge.h"

#include <array>
#include <cstdint>
#include <optional>
#include <vector>

struct TrackedPersonView {
    uint64_t id = 0;
    float center_x = 0.5f;
    float center_y = 0.5f;
    float head_y = 0.25f;
    float bbox_left = 0.0f;
    float bbox_top = 0.0f;
    float bbox_right = 1.0f;
    float bbox_bottom = 1.0f;
    uint64_t last_seen_us = 0;
    bool visible = false;
};

class PersonTracker {
public:
    void reset();
    void update(const track_mp_result &result, uint64_t preferred_track_id);

    std::vector<TrackedPersonView> visible_people() const;
    std::optional<TrackedPersonView> person(uint64_t id) const;
    std::optional<TrackedPersonView> nearest_visible(float x, float y) const;
    std::optional<TrackedPersonView> closest_to_center() const;

private:
    struct Track {
        uint64_t id = 0;
        float center_x = 0.5f;
        float center_y = 0.5f;
        float head_y = 0.25f;
        float bbox_left = 0.0f;
        float bbox_top = 0.0f;
        float bbox_right = 1.0f;
        float bbox_bottom = 1.0f;
        std::array<float, TRACK_MP_APPEARANCE_BINS> appearance{};
        float velocity_x = 0.0f;
        float velocity_y = 0.0f;
        uint64_t last_seen_us = 0;
        bool visible = false;
    };

    static float appearance_distance(
        const std::array<float, TRACK_MP_APPEARANCE_BINS> &a,
        const float *b);
    static float bbox_iou(const Track &track, const track_mp_person &person);
    static float match_cost(const Track &track, const track_mp_person &person,
                            uint64_t timestamp_us, bool preferred);
    static TrackedPersonView view(const Track &track);

    void apply_detection(Track &track, const track_mp_person &person,
                         uint64_t timestamp_us);
    uint64_t add_track(const track_mp_person &person, uint64_t timestamp_us);

    std::vector<Track> tracks_;
    uint64_t next_id_ = 1;
};
