#pragma once
#ifdef _WIN32
#define MP_EXPORT __declspec(dllimport)
#endif
#include "mediapipe/tasks/c/vision/pose_landmarker/pose_landmarker.h"

#include <limits>
#include <memory>
#include <optional>
#include <string>
#include <vector>
#include "track_mediapipe_bridge.h"

namespace track_tasks_c {
struct Point {
    float x, y;
    std::optional<float> visibility;
};
struct Pose { std::vector<Point> landmarks; };
struct Result { std::vector<Pose> pose_landmarks; };

class Error {
public:
    char *text = nullptr;
    ~Error() { if (text) MpErrorFree(text); }
    std::string describe(const char *fallback) const { return text ? text : fallback; }
};

class Landmarker {
public:
    Landmarker() = default;
    Landmarker(const Landmarker &) = delete;
    Landmarker &operator=(const Landmarker &) = delete;

    ~Landmarker()
    {
        if (task_) {
            Error error;
            MpPoseLandmarkerClose(task_, &error.text);
        }
    }

    bool open(const char *model, std::string &message)
    {
        PoseLandmarkerOptions options{};
        options.base_options.model_asset_path = model;
        options.base_options.delegate = CPU;
#ifdef _WIN32
        options.base_options.host_system = HOST_SYSTEM_WINDOWS;
#endif
        options.running_mode = VIDEO;
        options.num_poses = TRACK_MP_MAX_PERSONS;
        Error error;
        if (MpPoseLandmarkerCreate(&options, &task_, &error.text) == kMpOk)
            return true;
        message = error.describe("Could not create MediaPipe Pose Landmarker");
        return false;
    }

    bool detect(const std::vector<uint8_t> &rgba, int width, int height,
                int64_t timestamp_ms, Result &out, std::string &message)
    {
        if (rgba.size() > static_cast<size_t>((std::numeric_limits<int>::max)())) {
            message = "RGBA frame exceeds the MediaPipe C API size limit";
            return false;
        }
        MpImagePtr image = nullptr;
        Error error;
        if (MpImageCreateFromUint8Data(kMpImageFormatSrgba, width, height,
                rgba.data(), static_cast<int>(rgba.size()), &image, &error.text) != kMpOk) {
            message = error.describe("Could not create MediaPipe image");
            return false;
        }
        PoseLandmarkerResult result{};
        const auto status = MpPoseLandmarkerDetectForVideo(task_, image, nullptr,
                                                           timestamp_ms, &result, &error.text);
        MpImageFree(image);
        if (status != kMpOk) {
            message = error.describe("MediaPipe video inference failed");
            return false;
        }
        // The task owns no result buffers. Release them through its DLL even
        // if allocating space for the converted landmarks throws.
        std::unique_ptr<PoseLandmarkerResult, decltype(&MpPoseLandmarkerCloseResult)>
            cleanup(&result, &MpPoseLandmarkerCloseResult);
        out.pose_landmarks.resize(result.pose_landmarks_count);
        for (size_t i = 0; i < out.pose_landmarks.size(); ++i) {
            const auto &pose = result.pose_landmarks[i];
            auto &points = out.pose_landmarks[i].landmarks;
            points.reserve(pose.landmarks_count);
            for (size_t j = 0; j < pose.landmarks_count; ++j) {
                const auto &p = pose.landmarks[j];
                points.push_back({p.x, p.y, p.has_visibility ? std::optional<float>(p.visibility)
                                                            : std::nullopt});
            }
        }
        return true;
    }

private:
    MpPoseLandmarkerPtr task_ = nullptr;
};
}
