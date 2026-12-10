#include "track_mediapipe_bridge.h"

#include <algorithm>
#include <cstring>
#include <filesystem>
#include <fstream>
#include <memory>
#include <mutex>
#include <sstream>
#include <string>

#include "absl/status/status.h"
#include "google/protobuf/text_format.h"
#include "mediapipe/framework/calculator_framework.h"
#include "mediapipe/framework/formats/image_frame.h"
#include "mediapipe/framework/formats/landmark.pb.h"
#include "mediapipe/gpu/gpu_shared_data_internal.h"
#include "mediapipe/util/resource_util.h"

namespace {
constexpr float kMinLandmarkVisibility = 0.5f;
thread_local std::string g_last_create_error;

std::string graph_for_delegate(const char *configured_path, int delegate)
{
    std::filesystem::path path =
        std::filesystem::u8path(configured_path ? configured_path : "");
    if (delegate == TRACK_MP_DELEGATE_CPU &&
        path.filename() == "track_pose_gpu.pbtxt") {
        path.replace_filename("track_pose_cpu.pbtxt");
    }
    return path.u8string();
}

class Bridge {
public:
    explicit Bridge(const track_mp_config &config)
    {
        if (!config.resource_root || !config.graph_path) {
            error_ = "resource_root and graph_path are required";
            return;
        }

        mediapipe::SetResourceRoot(config.resource_root);
        const std::string graph_path =
            graph_for_delegate(config.graph_path, config.delegate);
        std::ifstream input(graph_path);
        if (!input) {
            error_ = "cannot open graph: " + graph_path;
            return;
        }

        std::stringstream buffer;
        buffer << input.rdbuf();
        mediapipe::CalculatorGraphConfig graph_config;
        if (!google::protobuf::TextFormat::ParseFromString(buffer.str(),
                                                            &graph_config)) {
            error_ = "cannot parse graph: " + graph_path;
            return;
        }

        if (config.delegate == TRACK_MP_DELEGATE_GPU) {
            auto gpu_resources = mediapipe::GpuResources::Create();
            if (!gpu_resources.ok()) {
                error_ = gpu_resources.status().ToString();
                return;
            }
            auto status =
                graph_.SetGpuResources(std::move(gpu_resources).value());
            if (!status.ok()) {
                error_ = status.ToString();
                return;
            }
        }

        auto status = graph_.Initialize(graph_config);
        if (!status.ok()) {
            error_ = status.ToString();
            return;
        }

        status = graph_.ObserveOutputStream(
            "pose_landmarks",
            [this](const mediapipe::Packet &packet) -> absl::Status {
                consume(packet);
                return absl::OkStatus();
            },
            true);
        if (!status.ok()) {
            error_ = status.ToString();
            return;
        }

        graph_.SetGraphInputStreamAddMode(
            mediapipe::CalculatorGraph::GraphInputStreamAddMode::ADD_IF_NOT_FULL);
        status = graph_.StartRun({});
        if (!status.ok()) {
            error_ = status.ToString();
            return;
        }
        ready_ = true;
    }

    ~Bridge()
    {
        if (!ready_)
            return;
        const auto close_status = graph_.CloseInputStream("input_video_cpu");
        if (!close_status.ok())
            set_error(close_status.ToString());
        const auto done_status = graph_.WaitUntilDone();
        if (!done_status.ok())
            set_error(done_status.ToString());
    }

    bool ready() const { return ready_; }

    std::string error() const
    {
        std::lock_guard<std::mutex> lock(mutex_);
        return error_;
    }

    bool submit(const uint8_t *rgba, int stride_bytes, int width, int height,
                uint64_t timestamp_us)
    {
        if (!ready_ || !rgba || width <= 0 || height <= 0 ||
            stride_bytes < width * 4) {
            set_error("invalid RGBA frame passed to MediaPipe bridge");
            return false;
        }

        auto frame = std::make_unique<mediapipe::ImageFrame>(
            mediapipe::ImageFormat::SRGBA, width, height,
            mediapipe::ImageFrame::kGlDefaultAlignmentBoundary);
        const int destination_stride = frame->WidthStep();
        for (int y = 0; y < height; ++y) {
            std::memcpy(frame->MutablePixelData() + y * destination_stride,
                        rgba + y * stride_bytes,
                        static_cast<size_t>(width) * 4U);
        }

        auto status = graph_.AddPacketToInputStream(
            "input_video_cpu",
            mediapipe::Adopt(frame.release())
                .At(mediapipe::Timestamp(static_cast<int64_t>(timestamp_us))));
        if (status.ok() || status.code() == absl::StatusCode::kResourceExhausted)
            return true;

        set_error(status.ToString());
        return false;
    }

    bool latest(track_mp_result &result) const
    {
        std::lock_guard<std::mutex> lock(mutex_);
        result = result_;
        return result_.completed_timestamp_us != 0;
    }

private:
    void set_error(std::string message) const
    {
        std::lock_guard<std::mutex> lock(mutex_);
        error_ = std::move(message);
    }

    void consume(const mediapipe::Packet &packet)
    {
        track_mp_result next{};
        next.completed_timestamp_us = static_cast<uint64_t>(
            std::max<int64_t>(0, packet.Timestamp().Value()));

        if (!packet.IsEmpty()) {
            const auto &landmarks =
                packet.Get<mediapipe::NormalizedLandmarkList>();
            float x_sum = 0.0f;
            int visible_count = 0;
            for (const auto &landmark : landmarks.landmark()) {
                if (landmark.visibility() >= kMinLandmarkVisibility) {
                    x_sum += landmark.x();
                    ++visible_count;
                }
            }
            if (visible_count > 0 && landmarks.landmark_size() > 0) {
                track_mp_person person{};
                person.center_x = x_sum / visible_count;
                person.head_y = landmarks.landmark(0).y();

                float y_sum = 0.0f;
                float left = 1.0f;
                float top = 1.0f;
                float right = 0.0f;
                float bottom = 0.0f;
                int bounds_count = 0;
                for (const auto &landmark : landmarks.landmark()) {
                    if (landmark.visibility() < kMinLandmarkVisibility)
                        continue;
                    y_sum += landmark.y();
                    left = std::min(left, landmark.x());
                    top = std::min(top, landmark.y());
                    right = std::max(right, landmark.x());
                    bottom = std::max(bottom, landmark.y());
                    ++bounds_count;
                }
                person.center_y =
                    bounds_count > 0 ? y_sum / bounds_count : person.head_y;
                person.bbox_left = left;
                person.bbox_top = top;
                person.bbox_right = right;
                person.bbox_bottom = bottom;

                next.person_count = 1;
                next.persons[0] = person;
                next.has_pose = 1;
                next.center_x = person.center_x;
                next.head_y = person.head_y;
            }
        }

        std::lock_guard<std::mutex> lock(mutex_);
        result_ = next;
        error_.clear();
    }

    mediapipe::CalculatorGraph graph_;
    mutable std::mutex mutex_;
    track_mp_result result_{};
    bool ready_ = false;
    mutable std::string error_;
};
} // namespace

extern "C" TRACK_MP_API uint32_t track_mp_api_version(void)
{
    return TRACK_MP_API_VERSION;
}

extern "C" TRACK_MP_API track_mp_handle
track_mp_create(const track_mp_config *config)
{
    g_last_create_error.clear();
    if (!config) {
        g_last_create_error = "track_mp_config is null";
        return nullptr;
    }
    auto bridge = std::make_unique<Bridge>(*config);
    if (!bridge->ready()) {
        g_last_create_error = bridge->error();
        return nullptr;
    }
    return bridge.release();
}

extern "C" TRACK_MP_API void track_mp_destroy(track_mp_handle handle)
{
    delete static_cast<Bridge *>(handle);
}

extern "C" TRACK_MP_API int track_mp_submit_rgba(
    track_mp_handle handle, const uint8_t *rgba, int stride_bytes, int width,
    int height, uint64_t timestamp_us)
{
    auto *bridge = static_cast<Bridge *>(handle);
    return bridge && bridge->submit(rgba, stride_bytes, width, height,
                                    timestamp_us);
}

extern "C" TRACK_MP_API int
track_mp_latest_result(track_mp_handle handle, track_mp_result *result)
{
    auto *bridge = static_cast<Bridge *>(handle);
    return bridge && result && bridge->latest(*result);
}

extern "C" TRACK_MP_API const char *track_mp_last_error(track_mp_handle handle)
{
    if (!handle)
        return g_last_create_error.c_str();
    auto *bridge = static_cast<Bridge *>(handle);
    g_last_create_error = bridge->error();
    return g_last_create_error.c_str();
}
