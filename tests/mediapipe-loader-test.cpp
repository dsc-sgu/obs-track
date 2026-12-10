#include "mediapipe-loader.hpp"

#include <array>
#include <cassert>
#include <cmath>
#include <cstdint>
#include <iostream>

int main(int argc, char **argv)
{
    assert(argc == 2);

    MediaPipeLoader loader;
    assert(loader.load(argv[1], ".", "mock.pbtxt", TRACK_MP_DELEGATE_CPU));
    assert(loader.ready());
    assert(loader.metal_model_count() == 0);

    std::array<uint8_t, 4 * 4 * 4> rgba{};
    assert(loader.submit_rgba(rgba.data(), 4 * 4, 4, 4, 1234));

    track_mp_result result{};
    assert(loader.latest(result));
    assert(result.completed_timestamp_us == 1234);
    assert(result.has_pose == 1);
    assert(std::fabs(result.center_x - 0.5f) < 0.0001f);
    assert(std::fabs(result.head_y - 0.25f) < 0.0001f);
    assert(result.person_count == 2);
    assert(std::fabs(result.persons[1].center_x - 0.75f) < 0.0001f);

    assert(loader.load(argv[1], ".", "mock.pbtxt", TRACK_MP_DELEGATE_GPU));
    assert(loader.metal_model_count() == 2);
    assert(loader.submit_rgba(rgba.data(), 16, 4, 4, 2345));
    assert(loader.latest(result) && result.completed_timestamp_us == 2345);
    assert(loader.load(argv[1], ".", "mock.pbtxt", TRACK_MP_DELEGATE_CPU));
    assert(loader.metal_model_count() == 0);
    loader.unload();
    assert(!loader.ready());
    std::cout << "mediapipe-loader-test: ok\n";
    return 0;
}
