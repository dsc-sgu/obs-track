#pragma once

#include <cstdint>

namespace track {

constexpr bool render_parent_directly(bool target_is_parent, bool custom_draw,
                                      bool asynchronous) noexcept
{
    return target_is_parent && !custom_draw && !asynchronous;
}

constexpr uint64_t kLastFrameGraceUs = 500000ULL;

constexpr bool can_reuse_capture(bool valid, bool dimensions_match,
                                 uint64_t elapsed_us) noexcept
{
    return valid && dimensions_match && elapsed_us <= kLastFrameGraceUs;
}

}
