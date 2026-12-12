load("@rules_cc//cc:cc_library.bzl", "cc_library")

cc_library(
    name = "opencv",
    srcs = ["lib/libopencv_world.dylib"],
    hdrs = glob(["include/opencv4/opencv2/**/*"]),
    includes = ["include/opencv4"],
    visibility = ["//visibility:public"],
)
