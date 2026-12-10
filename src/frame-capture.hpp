#pragma once

#include <cstdint>

#include <obs-module.h>
#include <graphics/graphics.h>

// Graphics resources are accessed only on OBS' graphics thread.  init() and
// destroy() must be called while the OBS graphics context is active.
class FrameCapture {
public:
    struct Frame {
        gs_texture_t *texture = nullptr; // borrowed until next capture()
        uint32_t width = 0;
        uint32_t height = 0;
        bool fresh = false; // render/copy/inference only once per OBS video tick
    };

    bool init();
    void destroy();
    void begin_tick() noexcept { attempted_this_tick_ = false; }
    Frame capture(obs_source_t *filter_source);

private:
    Frame cached(uint64_t now_us, uint32_t desired_width,
                 uint32_t desired_height) const;

    gs_texrender_t *renders_[2] = {nullptr, nullptr};
    int active_ = 0;
    uint32_t captured_width_ = 0;
    uint32_t captured_height_ = 0;
    uint64_t captured_us_ = 0;
    bool have_good_frame_ = false;
    bool attempted_this_tick_ = false;
};
