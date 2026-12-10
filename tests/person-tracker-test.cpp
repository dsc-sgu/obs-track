#include "person-tracker.hpp"

#include <cassert>
#include <cmath>
#include <iostream>

namespace {
track_mp_person person(float x, float y, int colour)
{
    track_mp_person p{};
    p.center_x = x;
    p.center_y = y;
    p.head_y = y - 0.2f;
    p.bbox_left = x - 0.08f;
    p.bbox_right = x + 0.08f;
    p.bbox_top = y - 0.25f;
    p.bbox_bottom = y + 0.25f;

    // Distinct, normalized RGB histograms.
    p.appearance[colour] = 1.0f;
    p.appearance[4 + colour] = 1.0f;
    p.appearance[8 + colour] = 1.0f;
    return p;
}

track_mp_result frame(uint64_t ts, track_mp_person a, track_mp_person b)
{
    track_mp_result r{};
    r.completed_timestamp_us = ts;
    r.person_count = 2;
    r.persons[0] = a;
    r.persons[1] = b;
    return r;
}
} // namespace

int main()
{
    PersonTracker tracker;

    tracker.update(frame(1000000,
                         person(0.20f, 0.50f, 0),
                         person(0.80f, 0.50f, 3)),
                   0);
    auto visible = tracker.visible_people();
    assert(visible.size() == 2);
    const uint64_t left_id = visible[0].id;
    const uint64_t right_id = visible[1].id;

    tracker.update(frame(1100000,
                         person(0.42f, 0.50f, 0),
                         person(0.58f, 0.50f, 3)),
                   left_id);

    // After crossing, detection order is intentionally reversed. The selected
    // person's appearance + velocity should preserve its internal identity.
    track_mp_result crossed{};
    crossed.completed_timestamp_us = 1200000;
    crossed.person_count = 2;
    crossed.persons[0] = person(0.35f, 0.50f, 3); // originally right person
    crossed.persons[1] = person(0.65f, 0.50f, 0); // selected left person
    tracker.update(crossed, left_id);

    auto selected = tracker.person(left_id);
    auto other = tracker.person(right_id);
    assert(selected.has_value());
    assert(other.has_value());
    assert(selected->visible);
    assert(other->visible);
    assert(selected->center_x > 0.55f);
    assert(other->center_x < 0.45f);

    auto nearest = tracker.nearest_visible(0.7f, 0.5f);
    assert(nearest.has_value());
    assert(nearest->id == left_id);

    std::cout << "person-tracker-test: ok\n";
    return 0;
}
