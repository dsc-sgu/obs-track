#pragma once

#include <cstdint>

namespace track {

// OBS' built-in gpu-delay filter uses the same dispatch rule.  Calling
// obs_source_video_render() on an ordinary, non-async parent can bypass the
// default texture drawing path.
constexpr bool render_parent_directly(bool target_is_parent, bool custom_draw,
                                      bool asynchronous) noexcept
{
    return target_is_parent && !custom_draw && !asynchronous;
}

constexpr uint64_t kLastFrameGraceUs = 500000ULL;

// If the source disappears or a GPU texrender cannot begin, keep the last
// successfully captured frame for a bounded period instead of showing a blank
// image. Never reuse it after the source resolution changes.
constexpr bool can_reuse_capture(bool valid, bool dimensions_match,
                                 uint64_t elapsed_us) noexcept
{
    return valid && dimensions_match && elapsed_us <= kLastFrameGraceUs;
}

} // namespace track
