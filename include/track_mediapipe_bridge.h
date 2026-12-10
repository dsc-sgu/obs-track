#pragma once

#include <stdint.h>

#if defined(_WIN32)
#if defined(TRACK_MP_BRIDGE_BUILD)
#define TRACK_MP_API __declspec(dllexport)
#else
#define TRACK_MP_API
#endif
#else
#define TRACK_MP_API __attribute__((visibility("default")))
#endif

#define TRACK_MP_API_VERSION 4U
#define TRACK_MP_MAX_PERSONS 6U
#define TRACK_MP_APPEARANCE_BINS 12U

#ifdef __cplusplus
extern "C" {
#endif

typedef void *track_mp_handle;

typedef enum track_mp_delegate {
    TRACK_MP_DELEGATE_CPU = 0,
    TRACK_MP_DELEGATE_GPU = 1,
} track_mp_delegate;

typedef struct track_mp_config {
    const char *resource_root;
    /* Path to the MediaPipe Tasks Pose Landmarker model bundle. */
    const char *graph_path;
    int delegate;
} track_mp_config;

typedef struct track_mp_person {
    float center_x;
    float center_y;
    float head_y;
    float bbox_left;
    float bbox_top;
    float bbox_right;
    float bbox_bottom;
    float appearance[TRACK_MP_APPEARANCE_BINS];
} track_mp_person;

typedef struct track_mp_result {
    uint64_t completed_timestamp_us;

    /*
     * Legacy single-target fields are retained so the tracker core stays
     * decoupled from multi-person selection. They mirror persons[0] when any
     * pose is available.
     */
    float center_x;
    float head_y;
    int has_pose;

    uint32_t person_count;
    track_mp_person persons[TRACK_MP_MAX_PERSONS];
} track_mp_result;

TRACK_MP_API uint32_t track_mp_api_version(void);
TRACK_MP_API track_mp_handle track_mp_create(const track_mp_config *config);
TRACK_MP_API void track_mp_destroy(track_mp_handle handle);
TRACK_MP_API int track_mp_submit_rgba(track_mp_handle handle,
                                      const uint8_t *rgba,
                                      int stride_bytes,
                                      int width,
                                      int height,
                                      uint64_t timestamp_us);
TRACK_MP_API int track_mp_latest_result(track_mp_handle handle,
                                        track_mp_result *result);
TRACK_MP_API const char *track_mp_last_error(track_mp_handle handle);

/* Optional ABI v4 extension. Number of Metal inference nodes in this task's
 * initialized graph. An old bridge can still be used with the CPU delegate. */
TRACK_MP_API uint32_t track_mp_metal_model_count(track_mp_handle handle);

#ifdef __cplusplus
}
#endif
