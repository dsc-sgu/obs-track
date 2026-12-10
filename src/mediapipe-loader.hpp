#pragma once

#include "track_mediapipe_bridge.h"

#include <cstdint>
#include <string>

class MediaPipeLoader {
public:
    MediaPipeLoader() = default;
    ~MediaPipeLoader();

    MediaPipeLoader(const MediaPipeLoader &) = delete;
    MediaPipeLoader &operator=(const MediaPipeLoader &) = delete;

    bool load(const std::string &library_path,
              const std::string &resource_root,
              const std::string &graph_path,
              track_mp_delegate delegate);
    void unload();
    bool submit_rgba(const uint8_t *rgba, int stride_bytes, int width,
                     int height, uint64_t timestamp_us);
    bool latest(track_mp_result &result) const;
    std::string runtime_error() const;

    bool ready() const { return handle_ != nullptr; }
    uint32_t metal_model_count() const { return metal_model_count_; }
    const std::string &error() const { return error_; }

private:
    using ApiVersionFn = uint32_t (*)(void);
    using CreateFn = track_mp_handle (*)(const track_mp_config *);
    using DestroyFn = void (*)(track_mp_handle);
    using SubmitFn = int (*)(track_mp_handle, const uint8_t *, int, int, int,
                             uint64_t);
    using LatestFn = int (*)(track_mp_handle, track_mp_result *);
    using ErrorFn = const char *(*)(track_mp_handle);

    void *dependency_library_ = nullptr;
    void *library_ = nullptr;
    track_mp_handle handle_ = nullptr;
    ApiVersionFn api_version_ = nullptr;
    CreateFn create_ = nullptr;
    DestroyFn destroy_ = nullptr;
    SubmitFn submit_ = nullptr;
    LatestFn latest_ = nullptr;
    ErrorFn last_error_ = nullptr;
    uint32_t metal_model_count_ = 0;
    std::string error_;
};
