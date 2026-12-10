#include "tracker-state.hpp"

#include <cassert>
#include <cmath>
#include <iostream>

namespace {
constexpr float kEpsilon = 0.0001f;

track_mp_result pose(uint64_t timestamp, float x, float y)
{
    track_mp_result result{};
    result.completed_timestamp_us = timestamp;
    result.center_x = x;
    result.head_y = y;
    result.has_pose = 1;
    return result;
}
} // namespace

int main()
{
    TrackerSettings settings;
    TrackerState tracker;
    tracker.set_settings(settings);

    tracker.update(pose(1, 0.5f, 0.25f), 1920, 1080);
    CropRect first = tracker.crop(1920, 1080);
    assert(first.width > 0.0f && first.width <= 1.0f);
    assert(first.height > 0.0f && first.height <= 1.0f);
    assert(first.x + first.width <= 1.0001f);
    assert(first.y + first.height <= 1.0001f);

    tracker.update(pose(2, 0.65f, 0.25f), 1920, 1080);
    const CropRect before_tick = tracker.crop(1920, 1080);
    tracker.tick(1.0f / 60.0f, 1920, 1080);
    const CropRect after_tick = tracker.crop(1920, 1080);
    assert(after_tick.x > before_tick.x);

    // Missing results must hold the same target indefinitely.
    track_mp_result missing{};
    missing.completed_timestamp_us = 3;
    tracker.update(missing, 1920, 1080);
    const CropRect held_before = tracker.crop(1920, 1080);
    tracker.tick(120.0f, 1920, 1080);
    const CropRect held_after = tracker.crop(1920, 1080);
    assert(tracker.has_target());
    assert(std::fabs(held_after.x - held_before.x) < kEpsilon);
    assert(std::fabs(held_after.y - held_before.y) < kEpsilon);

    // Reappearance resumes from the held crop instead of re-acquiring by snap.
    tracker.update(pose(4, 0.8f, 0.25f), 1920, 1080);
    const CropRect return_before = tracker.crop(1920, 1080);
    assert(std::fabs(return_before.x - held_after.x) < kEpsilon);
    tracker.tick(1.0f / 30.0f, 1920, 1080);
    const CropRect return_after = tracker.crop(1920, 1080);
    assert(return_after.x > return_before.x);

    TrackerSettings deadzone_settings = settings;
    deadzone_settings.deadzone_px = 100.0f;
    TrackerState deadzone_tracker;
    deadzone_tracker.set_settings(deadzone_settings);
    deadzone_tracker.update(pose(10, 0.5f, 0.25f), 1920, 1080);
    const CropRect deadzone_before = deadzone_tracker.crop(1920, 1080);
    deadzone_tracker.update(pose(11, 0.52f, 0.25f), 1920, 1080);
    deadzone_tracker.tick(1.0f / 30.0f, 1920, 1080);
    const CropRect deadzone_after = deadzone_tracker.crop(1920, 1080);
    assert(std::fabs(deadzone_after.x - deadzone_before.x) < kEpsilon);

    // Portrait input with landscape output still needs horizontal pan room.
    TrackerSettings portrait_settings = settings;
    portrait_settings.output_width = 1280;
    portrait_settings.output_height = 720;
    portrait_settings.zoom = 1.5f;
    portrait_settings.smoothing = 1.0f;
    portrait_settings.deadzone_px = 0.0f;
    TrackerState portrait_tracker;
    portrait_tracker.set_settings(portrait_settings);
    portrait_tracker.update(pose(20, 0.25f, 0.3f), 738, 960);
    const CropRect portrait_left = portrait_tracker.crop(738, 960);
    assert(portrait_left.width < 0.999f);
    portrait_tracker.update(pose(21, 0.75f, 0.3f), 738, 960);
    portrait_tracker.tick(1.0f / 30.0f, 738, 960);
    const CropRect portrait_right = portrait_tracker.crop(738, 960);
    assert(portrait_right.x > portrait_left.x + 0.1f);

    std::cout << "tracker-state-test: ok\n";
    return 0;
}
