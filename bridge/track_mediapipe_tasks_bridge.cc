#include "track_mediapipe_bridge.h"

#include <algorithm>
#include <array>
#include <cmath>
#include <condition_variable>
#include <cstdint>
#include <cstring>
#include <memory>
#include <mutex>
#include <string>
#include <thread>
#include <utility>
#include <vector>

#ifdef TRACK_MEDIAPIPE_C_API
#include "pose-landmarker-c-api.hpp"
#else
#include "mediapipe/framework/formats/image.h"
#include "mediapipe/framework/formats/image_frame.h"
#include "mediapipe/tasks/cc/core/base_options.h"
#include "mediapipe/tasks/cc/vision/core/running_mode.h"
#include "mediapipe/tasks/cc/vision/pose_landmarker/pose_landmarker.h"
#include "mediapipe/tasks/cc/vision/pose_landmarker/pose_landmarker_result.h"
#endif

#ifdef __APPLE__
#include "metal_device.h"
#if !MEDIAPIPE_METAL_ENABLED || !MEDIAPIPE_GPU_BUFFER_USE_CV_PIXEL_BUFFER
#error "The macOS bridge requires MediaPipe Metal and Core Video pixel buffers."
#endif
#endif

namespace {
constexpr float kMinLandmarkVisibility = 0.5f;
thread_local std::string g_last_create_error;

#ifndef TRACK_MEDIAPIPE_C_API
using mediapipe::Image;
using mediapipe::ImageFormat;
using mediapipe::ImageFrame;
using mediapipe::tasks::core::BaseOptions;
using mediapipe::tasks::vision::core::RunningMode;
using mediapipe::tasks::vision::pose_landmarker::PoseLandmarker;
using mediapipe::tasks::vision::pose_landmarker::PoseLandmarkerOptions;
using mediapipe::tasks::vision::pose_landmarker::PoseLandmarkerResult;
#endif

struct PendingFrame {
    std::vector<uint8_t> rgba;
    int width = 0;
    int height = 0;
    uint64_t timestamp_us = 0;
};

float clamp01(float value)
{
    return std::clamp(value, 0.0f, 1.0f);
}

template<typename Landmarks>
bool finite_landmark(const Landmarks &pose, size_t index)
{
    return index < pose.size() &&
           std::isfinite(pose[index].x) &&
           std::isfinite(pose[index].y);
}

void calculate_appearance(const PendingFrame &frame,
                          float left, float top, float right, float bottom,
                          track_mp_person &person)
{
    std::fill(person.appearance, person.appearance + TRACK_MP_APPEARANCE_BINS, 0.0f);
    if (frame.width <= 0 || frame.height <= 0 || frame.rgba.empty())
        return;

    left = clamp01(left);
    top = clamp01(top);
    right = clamp01(right);
    bottom = clamp01(bottom);
    if (right <= left || bottom <= top)
        return;

    const int x0 = std::clamp(
        static_cast<int>(std::floor(left * frame.width)), 0, frame.width - 1);
    const int y0 = std::clamp(
        static_cast<int>(std::floor(top * frame.height)), 0, frame.height - 1);
    const int x1 = std::clamp(
        static_cast<int>(std::ceil(right * frame.width)), x0 + 1, frame.width);
    const int y1 = std::clamp(
        static_cast<int>(std::ceil(bottom * frame.height)), y0 + 1, frame.height);

    const int span = std::max(1, std::min(x1 - x0, y1 - y0));
    const int step = std::max(1, span / 48);
    std::array<float, 3> channel_samples{};

    const size_t stride = static_cast<size_t>(frame.width) * 4U;
    for (int y = y0; y < y1; y += step) {
        const uint8_t *row = frame.rgba.data() + static_cast<size_t>(y) * stride;
        for (int x = x0; x < x1; x += step) {
            const uint8_t *pixel = row + static_cast<size_t>(x) * 4U;
            if (pixel[3] < 16)
                continue;

            for (size_t channel = 0; channel < 3; ++channel) {
                const size_t bin = std::min<size_t>(3U, pixel[channel] / 64U);
                person.appearance[channel * 4U + bin] += 1.0f;
                channel_samples[channel] += 1.0f;
            }
        }
    }

    for (size_t channel = 0; channel < 3; ++channel) {
        if (channel_samples[channel] <= 0.0f)
            continue;
        for (size_t bin = 0; bin < 4; ++bin) {
            person.appearance[channel * 4U + bin] /=
                channel_samples[channel];
        }
    }
}

template<typename Landmarks>
bool make_person(const PendingFrame &frame, const Landmarks &pose,
                 track_mp_person &person)
{
    float x_sum = 0.0f;
    float y_sum = 0.0f;
    size_t visible_count = 0;
    float left = 1.0f;
    float top = 1.0f;
    float right = 0.0f;
    float bottom = 0.0f;

    for (const auto &landmark : pose) {
        const float visibility = landmark.visibility.value_or(1.0f);
        if (!std::isfinite(landmark.x) || !std::isfinite(landmark.y) ||
            visibility < kMinLandmarkVisibility) {
            continue;
        }

        const float x = clamp01(landmark.x);
        const float y = clamp01(landmark.y);
        x_sum += x;
        y_sum += y;
        left = std::min(left, x);
        top = std::min(top, y);
        right = std::max(right, x);
        bottom = std::max(bottom, y);
        ++visible_count;
    }

    if (visible_count == 0 || pose.empty() || !std::isfinite(pose.front().y))
        return false;

    person.center_x = clamp01(x_sum / static_cast<float>(visible_count));
    person.center_y = clamp01(y_sum / static_cast<float>(visible_count));
    person.head_y = clamp01(pose.front().y);
    person.bbox_left = left;
    person.bbox_top = top;
    person.bbox_right = right;
    person.bbox_bottom = bottom;

    float sample_left = left;
    float sample_top = top + (bottom - top) * 0.20f;
    float sample_right = right;
    float sample_bottom = top + (bottom - top) * 0.68f;

    constexpr size_t kLeftShoulder = 11;
    constexpr size_t kRightShoulder = 12;
    constexpr size_t kLeftHip = 23;
    constexpr size_t kRightHip = 24;
    if (finite_landmark(pose, kLeftShoulder) &&
        finite_landmark(pose, kRightShoulder) &&
        finite_landmark(pose, kLeftHip) &&
        finite_landmark(pose, kRightHip)) {
        const float shoulder_left =
            std::min(pose[kLeftShoulder].x, pose[kRightShoulder].x);
        const float shoulder_right =
            std::max(pose[kLeftShoulder].x, pose[kRightShoulder].x);
        const float hip_left = std::min(pose[kLeftHip].x, pose[kRightHip].x);
        const float hip_right = std::max(pose[kLeftHip].x, pose[kRightHip].x);
        const float torso_left = std::min(shoulder_left, hip_left);
        const float torso_right = std::max(shoulder_right, hip_right);
        const float shoulder_y =
            (pose[kLeftShoulder].y + pose[kRightShoulder].y) * 0.5f;
        const float hip_y = (pose[kLeftHip].y + pose[kRightHip].y) * 0.5f;
        const float margin_x = std::max(0.01f, (torso_right - torso_left) * 0.18f);
        sample_left = torso_left - margin_x;
        sample_right = torso_right + margin_x;
        sample_top = std::min(shoulder_y, hip_y);
        sample_bottom = std::max(shoulder_y, hip_y);
    }

    calculate_appearance(frame, sample_left, sample_top, sample_right,
                         sample_bottom, person);
    return true;
}

class Bridge {
public:
    explicit Bridge(const track_mp_config &config)
    {
#ifdef _WIN32
        if (config.delegate == TRACK_MP_DELEGATE_GPU) {
            error_ = "The Windows bridge supports CPU inference only.";
            return;
        }
#endif
        if (!config.graph_path || !*config.graph_path) {
            error_ = "Pose Landmarker model path is required";
            return;
        }

#ifdef __APPLE__
        if (config.delegate == TRACK_MP_DELEGATE_GPU && !track_metal_has_device()) {
            error_ = "No Metal device is available. Select CPU in the filter settings.";
            return;
        }
#endif
#ifdef TRACK_MEDIAPIPE_C_API
        if (!landmarker_.open(config.graph_path, error_))
            return;
#else
        auto options = std::make_unique<PoseLandmarkerOptions>();
        options->base_options.model_asset_path = config.graph_path;
        options->base_options.delegate =
            config.delegate == TRACK_MP_DELEGATE_GPU
                ? BaseOptions::Delegate::GPU
                : BaseOptions::Delegate::CPU;
        options->running_mode = RunningMode::VIDEO;
        options->num_poses = static_cast<int>(TRACK_MP_MAX_PERSONS);
        options->min_pose_detection_confidence = 0.5f;
        options->min_pose_presence_confidence = 0.5f;
        options->min_tracking_confidence = 0.5f;
        options->output_segmentation_masks = false;

        auto created = PoseLandmarker::Create(std::move(options));
        if (!created.ok()) {
            error_ = created.status().ToString();
            return;
        }

        landmarker_ = std::move(created).value();
#ifdef __APPLE__
        if (config.delegate == TRACK_MP_DELEGATE_GPU) {
            // Inspect the expanded, initialized graph. MediaPipe's selector can
            // otherwise silently choose a CPU calculator when a GPU one is missing.
            for (const auto &node : landmarker_->GetTrackingGraphConfig().node()) {
                const auto &name = node.calculator();
                if (name.rfind("InferenceCalculator", 0) != 0)
                    continue;
                if (name != "InferenceCalculatorMetal") {
                    error_ = "GPU was requested, but MediaPipe selected " + name;
                    return;
                }
                ++metal_model_count_;
            }
            if (metal_model_count_ != 2) {
                error_ = "Expected Metal for both pose models, found " +
                         std::to_string(metal_model_count_) + " Metal inference nodes.";
                return;
            }
        }
#endif
#endif
        ready_ = true;
        worker_ = std::thread(&Bridge::worker_loop, this);
    }

    ~Bridge()
    {
        {
            std::lock_guard<std::mutex> lock(queue_mutex_);
            stopping_ = true;
        }
        queue_cv_.notify_all();
        if (worker_.joinable())
            worker_.join();

#ifndef TRACK_MEDIAPIPE_C_API
        if (landmarker_) {
            const auto status = landmarker_->Close();
            if (!status.ok())
                set_error(status.ToString());
        }
#endif
    }

    bool ready() const { return ready_; }
    uint32_t metal_model_count() const { return metal_model_count_; }

    std::string error() const
    {
        std::lock_guard<std::mutex> lock(result_mutex_);
        return error_;
    }

    bool submit(const uint8_t *rgba, int stride_bytes, int width, int height,
                uint64_t timestamp_us)
    {
        if (!ready_ || !rgba || width <= 0 || height <= 0 ||
            stride_bytes < 0 || width > stride_bytes / 4) {
            set_error("invalid RGBA frame passed to MediaPipe Tasks bridge");
            return false;
        }

        PendingFrame next;
        next.width = width;
        next.height = height;
        next.timestamp_us = timestamp_us;
        const size_t packed_stride = static_cast<size_t>(width) * 4U;
        next.rgba.resize(packed_stride * static_cast<size_t>(height));
        for (int y = 0; y < height; ++y) {
            std::memcpy(next.rgba.data() + static_cast<size_t>(y) * packed_stride,
                        rgba + static_cast<size_t>(y) *
                                   static_cast<size_t>(stride_bytes),
                        packed_stride);
        }

        {
            std::lock_guard<std::mutex> lock(queue_mutex_);
            pending_ = std::move(next);
            has_pending_ = true;
        }
        queue_cv_.notify_one();
        return true;
    }

    bool latest(track_mp_result &result) const
    {
        std::lock_guard<std::mutex> lock(result_mutex_);
        result = result_;
        return result_.completed_timestamp_us != 0;
    }

private:
    void set_error(std::string message) const
    {
        std::lock_guard<std::mutex> lock(result_mutex_);
        error_ = std::move(message);
    }

    void worker_loop()
    {
        while (true) {
            PendingFrame frame;
            {
                std::unique_lock<std::mutex> lock(queue_mutex_);
                queue_cv_.wait(lock, [this] { return stopping_ || has_pending_; });
                if (stopping_)
                    return;
                frame = std::move(pending_);
                has_pending_ = false;
            }

            int64_t timestamp_ms =
                static_cast<int64_t>(frame.timestamp_us / 1000ULL);
            timestamp_ms = std::max(timestamp_ms, last_timestamp_ms_ + 1);
            last_timestamp_ms_ = timestamp_ms;

#ifdef TRACK_MEDIAPIPE_C_API
            track_tasks_c::Result detected;
            std::string message;
            if (!landmarker_.detect(frame.rgba, frame.width, frame.height,
                                    timestamp_ms, detected, message)) {
                set_error(std::move(message));
                publish_missing(frame.timestamp_us);
                continue;
            }
            publish_result(detected, frame, frame.timestamp_us);
#else
            auto image_frame = std::make_shared<ImageFrame>(
                ImageFormat::SRGBA, frame.width, frame.height,
                ImageFrame::kGlDefaultAlignmentBoundary);
            const int destination_stride = image_frame->WidthStep();
            const size_t packed_stride = static_cast<size_t>(frame.width) * 4U;
            for (int y = 0; y < frame.height; ++y) {
                std::memcpy(
                    image_frame->MutablePixelData() + y * destination_stride,
                    frame.rgba.data() + static_cast<size_t>(y) * packed_stride,
                    packed_stride);
            }

            Image image(image_frame);
            auto detected =
                landmarker_->DetectForVideo(std::move(image), timestamp_ms);
            if (!detected.ok()) {
                set_error(detected.status().ToString());
                publish_missing(frame.timestamp_us);
                continue;
            }
            publish_result(detected.value(), frame, frame.timestamp_us);
#endif
        }
    }

    void publish_missing(uint64_t timestamp_us)
    {
        track_mp_result next{};
        next.completed_timestamp_us = timestamp_us;
        std::lock_guard<std::mutex> lock(result_mutex_);
        result_ = next;
    }

    template<typename Result>
    void publish_result(const Result &detected,
                        const PendingFrame &frame, uint64_t timestamp_us)
    {
        track_mp_result next{};
        next.completed_timestamp_us = timestamp_us;

        for (const auto &pose_landmarks : detected.pose_landmarks) {
            if (next.person_count >= TRACK_MP_MAX_PERSONS)
                break;

            track_mp_person person{};
            if (!make_person(frame, pose_landmarks.landmarks, person))
                continue;

            next.persons[next.person_count++] = person;
        }

        if (next.person_count > 0) {
            next.has_pose = 1;
            next.center_x = next.persons[0].center_x;
            next.head_y = next.persons[0].head_y;
        }

        std::lock_guard<std::mutex> lock(result_mutex_);
        result_ = next;
        error_.clear();
    }

#ifdef TRACK_MEDIAPIPE_C_API
    track_tasks_c::Landmarker landmarker_;
#else
    std::unique_ptr<PoseLandmarker> landmarker_;
#endif
    std::thread worker_;
    mutable std::mutex result_mutex_;
    std::mutex queue_mutex_;
    std::condition_variable queue_cv_;
    PendingFrame pending_;
    track_mp_result result_{};
    uint32_t metal_model_count_ = 0;
    bool ready_ = false;
    bool stopping_ = false;
    bool has_pending_ = false;
    int64_t last_timestamp_ms_ = -1;
    mutable std::string error_;
};
}

extern "C" TRACK_MP_API uint32_t track_mp_api_version(void)
{
    return TRACK_MP_API_VERSION;
}

#ifdef __APPLE__
extern "C" TRACK_MP_API uint32_t track_mp_metal_model_count(track_mp_handle handle)
{
    const auto *bridge = static_cast<const Bridge *>(handle);
    return bridge ? bridge->metal_model_count() : 0;
}
#endif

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
