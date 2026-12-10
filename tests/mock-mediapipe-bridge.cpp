#include "track_mediapipe_bridge.h"

#include <cstdint>
#include <string>

namespace {
struct MockBridge {
    bool gpu;
    track_mp_result result{};
    std::string error;
};
thread_local std::string create_error;
} // namespace

extern "C" TRACK_MP_API uint32_t track_mp_api_version(void)
{
    return TRACK_MP_API_VERSION;
}

extern "C" TRACK_MP_API track_mp_handle
track_mp_create(const track_mp_config *config)
{
    create_error.clear();
    if (!config || !config->resource_root || !config->graph_path) {
        create_error = "invalid mock config";
        return nullptr;
    }
    return new MockBridge{config->delegate == TRACK_MP_DELEGATE_GPU, {}, {}};
}

extern "C" TRACK_MP_API uint32_t track_mp_metal_model_count(track_mp_handle handle)
{
    const auto *bridge = static_cast<const MockBridge *>(handle);
    return bridge && bridge->gpu ? 2 : 0;
}

extern "C" TRACK_MP_API void track_mp_destroy(track_mp_handle handle)
{
    delete static_cast<MockBridge *>(handle);
}

extern "C" TRACK_MP_API int track_mp_submit_rgba(
    track_mp_handle handle, const uint8_t *rgba, int stride_bytes, int width,
    int height, uint64_t timestamp_us)
{
    auto *bridge = static_cast<MockBridge *>(handle);
    if (!bridge || !rgba || width <= 0 || height <= 0 ||
        stride_bytes < width * 4) {
        if (bridge)
            bridge->error = "invalid mock frame";
        return 0;
    }
    bridge->result.completed_timestamp_us = timestamp_us;
    bridge->result.center_x = 0.5f;
    bridge->result.head_y = 0.25f;
    bridge->result.has_pose = 1;
    bridge->result.person_count = 2;
    bridge->result.persons[0].center_x = 0.5f;
    bridge->result.persons[0].center_y = 0.5f;
    bridge->result.persons[0].head_y = 0.25f;
    bridge->result.persons[1].center_x = 0.75f;
    bridge->result.persons[1].center_y = 0.5f;
    bridge->result.persons[1].head_y = 0.25f;
    return 1;
}

extern "C" TRACK_MP_API int
track_mp_latest_result(track_mp_handle handle, track_mp_result *result)
{
    auto *bridge = static_cast<MockBridge *>(handle);
    if (!bridge || !result || bridge->result.completed_timestamp_us == 0)
        return 0;
    *result = bridge->result;
    return 1;
}

extern "C" TRACK_MP_API const char *track_mp_last_error(track_mp_handle handle)
{
    if (!handle)
        return create_error.c_str();
    return static_cast<MockBridge *>(handle)->error.c_str();
}
