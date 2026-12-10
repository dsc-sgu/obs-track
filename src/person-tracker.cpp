#include "person-tracker.hpp"

#include <algorithm>
#include <cmath>
#include <limits>
#include <tuple>

namespace {
constexpr uint64_t kTrackMemoryUs = 3000000ULL;
constexpr float kImpossibleCost = 1000.0f;

float clamp01(float value)
{
    return std::clamp(value, 0.0f, 1.0f);
}

float sqr(float value)
{
    return value * value;
}

float area(float left, float top, float right, float bottom)
{
    return std::max(0.0f, right - left) * std::max(0.0f, bottom - top);
}

bool descriptor_present(const float *values)
{
    float sum = 0.0f;
    for (size_t index = 0; index < TRACK_MP_APPEARANCE_BINS; ++index)
        sum += std::fabs(values[index]);
    return sum > 0.01f;
}
} // namespace

void PersonTracker::reset()
{
    tracks_.clear();
    next_id_ = 1;
}

float PersonTracker::appearance_distance(
    const std::array<float, TRACK_MP_APPEARANCE_BINS> &a, const float *b)
{
    if (!descriptor_present(a.data()) || !descriptor_present(b))
        return 0.35f;

    float distance = 0.0f;
    for (size_t index = 0; index < TRACK_MP_APPEARANCE_BINS; ++index)
        distance += std::fabs(a[index] - b[index]);

    // Three independently-normalised four-bin channel histograms.
    return std::clamp(distance / 6.0f, 0.0f, 1.0f);
}

float PersonTracker::bbox_iou(const Track &track,
                              const track_mp_person &person)
{
    const float left = std::max(track.bbox_left, person.bbox_left);
    const float top = std::max(track.bbox_top, person.bbox_top);
    const float right = std::min(track.bbox_right, person.bbox_right);
    const float bottom = std::min(track.bbox_bottom, person.bbox_bottom);
    const float intersection = area(left, top, right, bottom);
    const float union_area =
        area(track.bbox_left, track.bbox_top, track.bbox_right,
             track.bbox_bottom) +
        area(person.bbox_left, person.bbox_top, person.bbox_right,
             person.bbox_bottom) -
        intersection;
    if (union_area <= 0.000001f)
        return 0.0f;
    return std::clamp(intersection / union_area, 0.0f, 1.0f);
}

float PersonTracker::match_cost(const Track &track,
                                const track_mp_person &person,
                                uint64_t timestamp_us, bool preferred)
{
    if (!track.last_seen_us || timestamp_us < track.last_seen_us ||
        timestamp_us - track.last_seen_us > kTrackMemoryUs) {
        return kImpossibleCost;
    }

    const float dt = std::clamp(
        static_cast<float>(timestamp_us - track.last_seen_us) / 1000000.0f,
        0.0f, 0.5f);
    const float predicted_x =
        clamp01(track.center_x + track.velocity_x * dt);
    const float predicted_y =
        clamp01(track.center_y + track.velocity_y * dt);
    const float dx = person.center_x - predicted_x;
    const float dy = person.center_y - predicted_y;
    const float position = std::sqrt(sqr(dx) + sqr(dy));

    const float appearance =
        appearance_distance(track.appearance, person.appearance);
    const float overlap = bbox_iou(track, person);

    const float old_area =
        area(track.bbox_left, track.bbox_top, track.bbox_right,
             track.bbox_bottom);
    const float new_area =
        area(person.bbox_left, person.bbox_top,
             person.bbox_right, person.bbox_bottom);
    const float size_delta =
        std::min(1.0f, std::fabs(std::sqrt(std::max(old_area, 0.0f)) -
                                std::sqrt(std::max(new_area, 0.0f))) * 2.0f);

    if (position > 0.48f)
        return kImpossibleCost;
    if (position > 0.18f && appearance > 0.72f)
        return kImpossibleCost;

    if (preferred) {
        return position * 0.28f + appearance * 0.55f +
               (1.0f - overlap) * 0.12f + size_delta * 0.05f;
    }

    return position * 0.48f + appearance * 0.32f +
           (1.0f - overlap) * 0.12f + size_delta * 0.08f;
}

void PersonTracker::apply_detection(Track &track,
                                    const track_mp_person &person,
                                    uint64_t timestamp_us)
{
    if (track.last_seen_us && timestamp_us > track.last_seen_us) {
        const float dt = std::max(
            0.001f,
            static_cast<float>(timestamp_us - track.last_seen_us) / 1000000.0f);
        const float raw_vx = (person.center_x - track.center_x) / dt;
        const float raw_vy = (person.center_y - track.center_y) / dt;
        track.velocity_x =
            std::clamp(track.velocity_x * 0.55f + raw_vx * 0.45f, -2.5f, 2.5f);
        track.velocity_y =
            std::clamp(track.velocity_y * 0.55f + raw_vy * 0.45f, -2.5f, 2.5f);
    }

    track.center_x = clamp01(person.center_x);
    track.center_y = clamp01(person.center_y);
    track.head_y = clamp01(person.head_y);
    track.bbox_left = clamp01(person.bbox_left);
    track.bbox_top = clamp01(person.bbox_top);
    track.bbox_right = clamp01(person.bbox_right);
    track.bbox_bottom = clamp01(person.bbox_bottom);

    if (descriptor_present(person.appearance)) {
        for (size_t index = 0; index < TRACK_MP_APPEARANCE_BINS; ++index) {
            track.appearance[index] =
                track.appearance[index] * 0.70f +
                person.appearance[index] * 0.30f;
        }
    }

    track.last_seen_us = timestamp_us;
    track.visible = true;
}

uint64_t PersonTracker::add_track(const track_mp_person &person,
                                  uint64_t timestamp_us)
{
    Track track{};
    track.id = next_id_++;
    for (size_t index = 0; index < TRACK_MP_APPEARANCE_BINS; ++index)
        track.appearance[index] = person.appearance[index];
    apply_detection(track, person, timestamp_us);
    tracks_.push_back(track);
    return track.id;
}

void PersonTracker::update(const track_mp_result &result,
                           uint64_t preferred_track_id)
{
    for (auto &track : tracks_)
        track.visible = false;

    const size_t detection_count =
        std::min<size_t>(result.person_count, TRACK_MP_MAX_PERSONS);
    std::vector<bool> detection_used(detection_count, false);
    std::vector<bool> track_used(tracks_.size(), false);

    // Match the actively selected person first. Appearance receives the
    // strongest weight here, which reduces identity swaps during crossings.
    if (preferred_track_id != 0) {
        auto preferred_it = std::find_if(
            tracks_.begin(), tracks_.end(),
            [preferred_track_id](const Track &track) {
                return track.id == preferred_track_id;
            });
        if (preferred_it != tracks_.end()) {
            const size_t track_index =
                static_cast<size_t>(preferred_it - tracks_.begin());
            float best_cost = kImpossibleCost;
            size_t best_detection = detection_count;
            for (size_t detection = 0; detection < detection_count; ++detection) {
                const float cost = match_cost(
                    *preferred_it, result.persons[detection],
                    result.completed_timestamp_us, true);
                if (cost < best_cost) {
                    best_cost = cost;
                    best_detection = detection;
                }
            }
            if (best_detection < detection_count && best_cost < 0.68f) {
                apply_detection(*preferred_it, result.persons[best_detection],
                                result.completed_timestamp_us);
                track_used[track_index] = true;
                detection_used[best_detection] = true;
            }
        }
    }

    struct Candidate {
        float cost;
        size_t track;
        size_t detection;
    };
    std::vector<Candidate> candidates;
    for (size_t track_index = 0; track_index < tracks_.size(); ++track_index) {
        if (track_used[track_index])
            continue;
        for (size_t detection = 0; detection < detection_count; ++detection) {
            if (detection_used[detection])
                continue;
            const float cost = match_cost(
                tracks_[track_index], result.persons[detection],
                result.completed_timestamp_us, false);
            if (cost < 0.62f)
                candidates.push_back({cost, track_index, detection});
        }
    }

    std::sort(candidates.begin(), candidates.end(),
              [](const Candidate &a, const Candidate &b) {
                  return a.cost < b.cost;
              });

    for (const auto &candidate : candidates) {
        if (track_used[candidate.track] ||
            detection_used[candidate.detection]) {
            continue;
        }
        apply_detection(tracks_[candidate.track],
                        result.persons[candidate.detection],
                        result.completed_timestamp_us);
        track_used[candidate.track] = true;
        detection_used[candidate.detection] = true;
    }

    for (size_t detection = 0; detection < detection_count; ++detection) {
        if (!detection_used[detection])
            add_track(result.persons[detection], result.completed_timestamp_us);
    }

    tracks_.erase(
        std::remove_if(
            tracks_.begin(), tracks_.end(),
            [&result](const Track &track) {
                return track.last_seen_us != 0 &&
                       result.completed_timestamp_us > track.last_seen_us &&
                       result.completed_timestamp_us - track.last_seen_us >
                           kTrackMemoryUs;
            }),
        tracks_.end());
}

TrackedPersonView PersonTracker::view(const Track &track)
{
    TrackedPersonView output{};
    output.id = track.id;
    output.center_x = track.center_x;
    output.center_y = track.center_y;
    output.head_y = track.head_y;
    output.bbox_left = track.bbox_left;
    output.bbox_top = track.bbox_top;
    output.bbox_right = track.bbox_right;
    output.bbox_bottom = track.bbox_bottom;
    output.last_seen_us = track.last_seen_us;
    output.visible = track.visible;
    return output;
}

std::vector<TrackedPersonView> PersonTracker::visible_people() const
{
    std::vector<TrackedPersonView> output;
    output.reserve(tracks_.size());
    for (const auto &track : tracks_) {
        if (track.visible)
            output.push_back(view(track));
    }
    std::sort(output.begin(), output.end(),
              [](const TrackedPersonView &a, const TrackedPersonView &b) {
                  return a.id < b.id;
              });
    return output;
}

std::optional<TrackedPersonView> PersonTracker::person(uint64_t id) const
{
    const auto it = std::find_if(
        tracks_.begin(), tracks_.end(),
        [id](const Track &track) { return track.id == id; });
    if (it == tracks_.end())
        return std::nullopt;
    return view(*it);
}

std::optional<TrackedPersonView>
PersonTracker::nearest_visible(float x, float y) const
{
    const Track *best = nullptr;
    float best_distance = std::numeric_limits<float>::max();
    for (const auto &track : tracks_) {
        if (!track.visible)
            continue;
        const float distance =
            sqr(track.center_x - x) + sqr(track.center_y - y);
        if (distance < best_distance) {
            best_distance = distance;
            best = &track;
        }
    }
    return best ? std::optional<TrackedPersonView>(view(*best))
                : std::nullopt;
}

std::optional<TrackedPersonView> PersonTracker::closest_to_center() const
{
    return nearest_visible(0.5f, 0.5f);
}
