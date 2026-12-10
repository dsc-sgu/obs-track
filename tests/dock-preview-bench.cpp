#include "dock-preview.hpp"
#include <chrono>
#include <iostream>
#include <numeric>

// Synthetic microbenchmark: no OBS, Qt, GPU, camera or neural network.
int main()
{
    using namespace track_dock;
    constexpr int width = 960, height = 540, iterations = 1000;
    std::vector<uint8_t> pixels(width * height * 4, 255);
    for (size_t i = 0; i < pixels.size(); ++i)
        pixels[i] = uint8_t(i * 13 + (i >> 7));
    std::vector<TrackedPersonView> people;
    for (uint64_t i = 0; i < 6; ++i) {
        TrackedPersonView p;
        p.id = i + 1; p.visible = true;
        p.bbox_left = float(i) / 6; p.bbox_right = float(i + 1) / 6;
        p.bbox_top = .1f; p.bbox_bottom = .9f;
        people.push_back(p);
    }
    using Clock = std::chrono::steady_clock;
    auto ms = [](auto a, auto b) { return std::chrono::duration<double, std::milli>(b - a).count(); };
    double preview_ms = 0, crop_ms = 0;
    uint64_t checksum = 0;
    for (int i = 0; i < iterations; ++i) {
        auto a = Clock::now();
        auto f = make_preview(pixels.data(), width * 4, width, height, i + 1);
        auto b = Clock::now();
        for (const auto &p : people) {
            auto t = make_thumbnail(f.rgba.data(), f.width * 4, f.width, f.height, p);
            checksum += t.rgba[size_t(64 * thumb_width + 48) * 4];
        }
        auto c = Clock::now();
        preview_ms += ms(a,b); crop_ms += ms(b,c);
    }
    std::cout << "960x540 -> 768x432 snapshot: " << preview_ms / iterations << " ms\n"
              << "Six 240x240 thumbnails: " << crop_ms / iterations << " ms\n"
              << "Checksum: " << checksum << '\n';
}
