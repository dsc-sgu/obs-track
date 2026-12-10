#pragma once
#include "track_mediapipe_bridge.h"
#include <cstdint>

namespace track_delegate {
constexpr track_mp_delegate default_delegate = TRACK_MP_DELEGATE_CPU;
#if defined(__linux__) || defined(__APPLE__)
constexpr bool platform_gpu_supported = true;
#else
constexpr bool platform_gpu_supported = false;
#endif
constexpr track_mp_delegate select(std::int64_t requested, bool gpu_supported) noexcept
{
    return gpu_supported && requested == TRACK_MP_DELEGATE_GPU
        ? TRACK_MP_DELEGATE_GPU : default_delegate;
}
}
