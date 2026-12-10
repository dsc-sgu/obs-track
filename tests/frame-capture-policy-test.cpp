#include "frame-capture-policy.hpp"

#include <cassert>

int main()
{
    using track::render_parent_directly;
    assert(render_parent_directly(true, false, false));
    assert(!render_parent_directly(false, false, false));
    assert(!render_parent_directly(true, true, false));
    assert(!render_parent_directly(true, false, true));

    using track::can_reuse_capture;
    assert(can_reuse_capture(true, true, 0));
    assert(can_reuse_capture(true, true, 80000));
    assert(can_reuse_capture(true, true, track::kLastFrameGraceUs));
    assert(!can_reuse_capture(true, true, track::kLastFrameGraceUs + 1));
    assert(!can_reuse_capture(false, true, 0));
    assert(!can_reuse_capture(true, false, 0));
}
