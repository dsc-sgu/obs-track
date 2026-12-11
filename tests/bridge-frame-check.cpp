#include "mediapipe-loader.hpp"

#include <chrono>
#include <filesystem>
#include <iostream>
#include <string_view>
#include <thread>
#include <vector>

#ifdef _WIN32
#include <cstdio>
#include <fcntl.h>
#include <io.h>
#endif

using Clock = std::chrono::steady_clock;

bool wait_for_frame(MediaPipeLoader &loader, uint64_t stamp, Clock::time_point deadline,
                    track_mp_result &result)
{
    while (Clock::now() < deadline) {
        const bool current = loader.latest(result) && result.completed_timestamp_us == stamp;
        const auto error = loader.runtime_error();
        if (!error.empty()) {
            std::cerr << error << '\n';
            return false;
        }
        if (current)
            return true;
        std::this_thread::sleep_for(std::chrono::milliseconds(20));
    }
    std::cerr << "Timed out waiting for frame " << stamp << '\n';
    return false;
}

int main(int argc, char **argv)
{
    bool gpu = false;
    bool check_two = false;
    for (int i = 3; i < argc; ++i) {
        const std::string_view flag(argv[i]);
        if (flag == "--gpu")
            gpu = true;
        else if (flag == "--two")
            check_two = true;
        else {
            std::cerr << "Unknown option: " << flag << '\n';
            return 2;
        }
    }
    if (argc < 3) {
        std::cerr << "Usage: bridge-frame-check BRIDGE MODEL [--gpu] [--two < frame.rgba]\n";
        return 2;
    }

    constexpr int width = 640, height = 360, stride = width * 4;
    std::vector<uint8_t> rgba(stride * height, 0);
    if (check_two) {
#ifdef _WIN32
        if (_setmode(_fileno(stdin), _O_BINARY) == -1) {
            std::cerr << "Could not switch standard input to binary mode\n";
            return 2;
        }
#endif
        if (!std::cin.read(reinterpret_cast<char *>(rgba.data()), rgba.size())) {
            std::cerr << "Expected a 640x360 RGBA frame on standard input\n";
            return 2;
        }
    } else {
        for (size_t i = 3; i < rgba.size(); i += 4)
            rgba[i] = 255;
    }

    MediaPipeLoader loader;
    const auto model = std::filesystem::absolute(argv[2]);
    if (!loader.load(argv[1], model.parent_path().string(), model.string(),
                     gpu ? TRACK_MP_DELEGATE_GPU : TRACK_MP_DELEGATE_CPU)) {
        std::cerr << loader.error() << '\n';
        return 1;
    }
#ifdef __APPLE__
    if (gpu && loader.metal_model_count() != 2) {
        std::cerr << "The bridge did not confirm both Metal inference nodes\n";
        return 1;
    }
    const char *backend = gpu ? "GPU (Metal)" : "CPU";
#else
    const char *backend = gpu ? "GPU" : "CPU";
#endif
    const int frames = gpu ? 3 : 1;
    const auto deadline = Clock::now() + std::chrono::seconds(120);
    for (int i = 0; i < frames; ++i) {
        const uint64_t stamp = 1000000ULL + i * 200000ULL;
        if (!loader.submit_rgba(rgba.data(), stride, width, height, stamp)) {
            std::cerr << "Frame submission failed: " << loader.runtime_error() << '\n';
            return 1;
        }
        track_mp_result result{};
        if (!wait_for_frame(loader, stamp, deadline, result))
            return 1;
        std::cout << backend << " frame=" << i + 1 << '/' << frames
                  << " person_count=" << result.person_count << std::endl;
        if (result.person_count > TRACK_MP_MAX_PERSONS || (check_two && result.person_count < 2)) {
            std::cerr << "Unexpected number of detected people\n";
            return 1;
        }
    }
    const uint32_t metal_nodes = loader.metal_model_count();
    loader.unload();
    std::cout << backend << " OK: " << frames << '/' << frames << " frames";
#ifdef __APPLE__
    if (gpu)
        std::cout << ", " << metal_nodes << " Metal inference nodes";
#else
    (void)metal_nodes;
#endif
    std::cout << '\n';
    return 0;
}
