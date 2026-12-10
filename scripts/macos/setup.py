"""Prepare the pinned toolchain and local OpenCV once per architecture."""

import argparse
import json
import os
import re
import shutil
import tarfile
import tempfile
from pathlib import Path

import common as c

BAZEL_SHA = {
    "arm64": "02b117b97d0921ae4d4f4e11d27e2c0930381df416e373435d5d0419c6a26f24",
    "x86_64": "52dd34c17cc97b3aa5bdfe3d45c4e3938226f23dd0bfb47beedd625a953f1f05",
}
SOURCES = {
    "obs-studio-30.0.0": (
        "obsproject/obs-studio",
        "30.0.0",
        "c23dd463862b1a8f40365d84fd52105d7eafc3614fb3d470b695ba28a6e4da06",
    ),
    "mediapipe-0.10.35": (
        "google-ai-edge/mediapipe",
        "v0.10.35",
        "6b0e8490ab7f0f783937d4b25486cff469431adfe05c6f0217a5e63f68532113",
    ),
    "opencv-4.10.0": (
        "opencv/opencv",
        "4.10.0",
        "b2171af5be6b26f7a06b1229948bbb2bdaa74fcf5cd097e0af6378fce50a6eb9",
    ),
}
MODEL_URL = "https://storage.googleapis.com/mediapipe-models/pose_landmarker/pose_landmarker_lite/float16/1/pose_landmarker_lite.task"


def download(url, dest, sha):
    if dest.is_file() and c.sha(dest) == sha:
        return
    dest.parent.mkdir(parents=True, exist_ok=True)
    with tempfile.TemporaryDirectory(dir=dest.parent) as td:
        tmp = Path(td) / "download"
        c.run(
            "curl",
            "-fL",
            "--retry",
            "3",
            "--connect-timeout",
            "30",
            "--proto",
            "=https",
            "--proto-redir",
            "=https",
            "-o",
            tmp,
            url,
        )
        c.check(c.sha(tmp) == sha, f"SHA-256 mismatch: {url}. Download discarded.")
        os.replace(tmp, dest)


def prepare_qt():
    if os.environ.get("TRACK_QT6_DIR"):
        c.qt_sdk_dir()
        return
    dest = c.DEPS / "qt6-obs30"
    if list(dest.rglob("Qt6Config.cmake")):
        return
    name = "macos-deps-qt6-2023-11-03-universal.tar.xz"
    archive = c.DEPS / "downloads" / name
    download("https://github.com/obsproject/obs-deps/releases/download/2023-11-03/" + name,
             archive, "ba4a7152848da0053f63427a2a2cb0a199af3992997c0db08564df6f48c9db98")
    with tempfile.TemporaryDirectory(dir=c.DEPS) as tmp:
        stage = Path(tmp) / "qt"
        stage.mkdir()
        # The upstream Qt SDK includes framework symlinks. The archive is SHA-pinned.
        with tarfile.open(archive, "r:xz") as tar:
            tar.extractall(stage, filter="data")
        c.check(bool(list(stage.rglob("Qt6Config.cmake"))), "Qt SDK has no Qt6Config.cmake")
        if dest.exists():
            raise RuntimeError(f"Incomplete Qt SDK: rename {dest} and rerun setup")
        stage.rename(dest)


def sources():
    c.SRC.mkdir(parents=True, exist_ok=True)
    for folder, (repo, ref, digest) in SOURCES.items():
        dest = c.SRC / folder
        stamp = dest / ".track-source"
        if dest.exists():
            c.check(
                stamp.is_file() and stamp.read_text().strip() == digest,
                f"Unrecognized source directory. Rename it before retrying: {dest}",
            )
            continue
        archive = c.DEPS / "downloads" / (folder + ".tar.gz")
        download(f"https://codeload.github.com/{repo}/tar.gz/refs/tags/{ref}", archive, digest)
        with tempfile.TemporaryDirectory(dir=c.SRC) as td:
            with tarfile.open(archive, mode="r:gz") as src:
                src.extractall(td, filter="data")
            srcdir = Path(td) / folder
            (srcdir / ".track-source").write_text(digest + "\n")
            srcdir.rename(dest)
    c.check((c.MP / ".bazelversion").read_text().strip() == "7.4.1", "Unexpected MediaPipe tag.")
    c.check((c.OBS_HEADERS / "obs-module.h").is_file(), "Missing libobs headers.")


def opencv_options():
    # Keep one private library, independent of the Homebrew runtime and video codecs.
    off = [
        "WITH_IPP",
        "WITH_ITT",
        "WITH_OPENCL",
        "WITH_OPENCLAMDBLAS",
        "WITH_OPENCLAMDFFT",
        "WITH_OPENMP",
        "WITH_TBB",
        "WITH_EIGEN",
        "WITH_LAPACK",
        "WITH_OPENEXR",
        "WITH_OPENJPEG",
        "WITH_WEBP",
        "WITH_AVIF",
        "WITH_JPEG",
        "WITH_PNG",
        "WITH_TIFF",
        "WITH_JASPER",
        "WITH_GDAL",
        "WITH_GDCM",
        "WITH_QT",
        "WITH_GTK",
        "WITH_FFMPEG",
        "WITH_GSTREAMER",
        "WITH_AVFOUNDATION",
        "WITH_OBSENSOR",
        "WITH_VTK",
        "WITH_ADE",
        "WITH_QUIRC",
        "WITH_IMGCODEC_SUNRASTER",
        "WITH_IMGCODEC_PFM",
        "WITH_IMGCODEC_HDR",
        "WITH_IMGCODEC_PXM",
        "BUILD_JAVA",
        "BUILD_TESTS",
        "BUILD_PERF_TESTS",
        "BUILD_EXAMPLES",
        "BUILD_DOCS",
        "BUILD_opencv_apps",
        "BUILD_opencv_python3",
        "BUILD_opencv_python2",
        "OPENCV_GENERATE_PKGCONFIG",
    ]
    return [
        "-DCMAKE_POLICY_VERSION_MINIMUM=3.5",
        "-DCMAKE_BUILD_TYPE=Release",
        "-DBUILD_SHARED_LIBS=ON",
        "-DBUILD_opencv_world=ON",
        "-DBUILD_ZLIB=ON",
        "-DBUILD_LIST=core,imgproc,flann,features2d,calib3d,photo,video,imgcodecs,videoio,highgui,world",
        "-DCMAKE_INSTALL_NAME_DIR=@rpath",
        "-DCMAKE_MACOSX_RPATH=ON",
        "-DCMAKE_INSTALL_LIBDIR=lib",
        "-DOPENCV_LIB_INSTALL_PATH=lib",
        "-DOPENCV_INCLUDE_INSTALL_PATH=include/opencv4",
        *("-D" + name + "=OFF" for name in off),
    ]


def prepare_cv():
    out = c.BUILD / "opencv-build"
    c.run(
        "cmake",
        "-S",
        c.CV_SRC,
        "-B",
        out,
        "-G",
        "Ninja",
        *opencv_options(),
        f"-DCMAKE_OSX_ARCHITECTURES={c.ARCH}",
        f"-DCMAKE_OSX_DEPLOYMENT_TARGET={c.MIN_OS}",
        f"-DCMAKE_INSTALL_PREFIX={c.CV_PREFIX}",
    )
    c.run("cmake", "--build", out, "--parallel", c.JOBS)
    c.run("cmake", "--install", out)
    hdr = c.CV_PREFIX / "include/opencv4/opencv2/core/version.hpp"
    cv = c.CV_PREFIX / "lib/libopencv_world.dylib"
    for key, val in [("MAJOR", 4), ("MINOR", 10), ("REVISION", 0)]:
        c.check(
            re.search(rf"(?m)^\s*#\s*define\s+CV_VERSION_{key}\s+{val}\b", hdr.read_text()),
            "Expected OpenCV 4.10.0 headers.",
        )
    c.check_arch(cv)
    c.REPO.mkdir(parents=True, exist_ok=True)
    inc = c.REPO / "include"
    if not inc.exists():
        inc.symlink_to(c.CV_PREFIX / "include", target_is_directory=True)
    c.check(inc.resolve() == (c.CV_PREFIX / "include").resolve(), "Unexpected OpenCV include path.")
    c.DLL.parent.mkdir(exist_ok=True)
    if not c.DLL.exists() or c.sha(c.DLL) != c.sha(cv):
        shutil.copyfile(cv, c.DLL)
    c.atomic_write(c.REPO / "WORKSPACE", 'workspace(name = "macos_opencv")\n')
    shutil.copyfile(c.ROOT / "bridge/opencv_macos.BUILD", c.REPO / "BUILD.bazel")
    c.atomic_write(c.REPO / "version.sha256", c.sha(c.DLL) + "\n")


def setup():
    parser = argparse.ArgumentParser()
    parser.add_argument(
        "--obs", type=Path, default=os.environ.get("TRACK_OBS_APP", "/Applications/OBS.app")
    )
    parser.add_argument(
        "--bazel-root",
        type=Path,
        default=os.environ.get("TRACK_BAZEL_OUTPUT_ROOT", str(Path.home() / "dev/bazel_trackobs")),
    )
    args = parser.parse_args()
    app = args.obs.expanduser().resolve()
    c.check_obs(app)
    c.frontend_library(app)
    bz = args.bazel_root.expanduser().resolve()
    c.check(
        not re.search(r"[\s:]", str(bz)) and bz != Path("/"),
        "Choose a short Bazel folder without spaces.",
    )
    bz.mkdir(parents=True, exist_ok=True)
    print("Bazel output root:", bz, flush=True)
    sources()
    prepare_qt()
    download(
        f"https://releases.bazel.build/7.4.1/release/bazel-7.4.1-darwin-{c.ARCH}",
        c.BAZEL,
        BAZEL_SHA[c.ARCH],
    )
    c.BAZEL.chmod(0o755)
    c.check(c.run(c.BAZEL, "--version", capture=True) == "bazel 7.4.1", "Bazel 7.4.1 is required.")
    download(MODEL_URL, c.DEPS / c.MODEL, c.MODEL_SHA)
    c.verify_model(c.DEPS / c.MODEL)
    prepare_cv()
    c.atomic_write(
        c.SETTINGS,
        json.dumps({"project": str(c.ROOT), "obs": str(app), "bazel_root": str(bz)}, indent=2),
    )
    print("Setup complete. Run ./scripts/macos/Build.command")


if __name__ == "__main__":
    c.main(setup)
