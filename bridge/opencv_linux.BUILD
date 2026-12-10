load("@rules_cc//cc:cc_library.bzl", "cc_library")

cc_library(
    name = "opencv",
    visibility = ["//visibility:public"],
    hdrs = glob(["headers/opencv2/**/*.h*", "multiarch/opencv4/opencv2/**/*.h*"], allow_empty = True),
    includes = ["headers", "multiarch/opencv4"],
    linkopts = [
        "-lopencv_calib3d", "-lopencv_features2d", "-lopencv_highgui",
        "-lopencv_imgcodecs", "-lopencv_video", "-lopencv_videoio",
        "-lopencv_imgproc", "-lopencv_core",
    ],
)
