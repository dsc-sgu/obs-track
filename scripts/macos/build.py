"""Build or incrementally rebuild the MediaPipe bridge and native OBS module."""

import argparse
import hashlib
import os
import shutil
import subprocess
import sys
import tempfile
from pathlib import Path

import bundle
import common as c

INPUTS = (
    "bridge/BUILD.macos.bazel",
    "bridge/macos.exports",
    "bridge/mediapipe-metal.patch",
    "bridge/apple-support-uuid.patch",
    "bridge/mediapipe-apple-support.patch",
    "bridge/mediapipe-zlib.patch",
    "bridge/metal_device.h",
    "bridge/metal_device.mm",
    "bridge/opencv_macos.BUILD",
    "bridge/track_mediapipe_tasks_bridge.cc",
    "include/track_mediapipe_bridge.h",
    "scripts/macos/build.py",
    "scripts/macos/setup.py",
    "scripts/macos/common.py",
)


MP_INPUTS = (
    "mediapipe/tasks/cc/vision/pose_landmarker/pose_landmarker.h",
    "mediapipe/calculators/tensor/inference_calculator_metal.cc",
    "WORKSPACE",
    "third_party/zlib.diff",
)


def prepare_metal_sources():
    # The extracted MediaPipe tree may live inside the user's other Git repository.
    env = {k: v for k, v in os.environ.items() if not k.startswith("GIT_")}
    env["GIT_CEILING_DIRECTORIES"] = str(c.MP.parent)
    for name in MP_INPUTS:
        c.check((c.MP / name).is_file(), f"Missing MediaPipe v0.10.35 source: {name}")
        source_patch = c.ROOT / {
            "WORKSPACE": "bridge/mediapipe-apple-support.patch",
            "third_party/zlib.diff": "bridge/mediapipe-zlib.patch",
        }.get(name, "bridge/mediapipe-metal.patch")
        cmd = ["git", "apply", "--include=" + name]
        applied = subprocess.run(
            [*cmd, "--reverse", "--check", source_patch], cwd=c.MP, env=env,
            capture_output=True, check=False,
        )
        if applied.returncode != 0:
            c.run(*cmd, "--check", source_patch, cwd=c.MP, env=env)
            c.run(*cmd, source_patch, cwd=c.MP, env=env)


def signature():
    files = [c.ROOT / x for x in INPUTS] + [c.DLL, c.CACHED_BRIDGE, c.MP / ".bazelversion"]
    files.extend(c.MP / name for name in MP_INPUTS)
    seed = [c.ARCH, c.MIN_OS, c.sha(c.ROOT / "scripts/macos/bundle.py"), *(c.sha(p) for p in files)]
    return hashlib.sha256("\n".join(seed).encode()).hexdigest()


def bridge(cfg, plugin_only):
    stamp = c.CACHED_BRIDGE.with_suffix(".sha256")
    c.check(
        c.DLL.is_file() and (c.REPO / "version.sha256").read_text().strip() == c.sha(c.DLL),
        "OpenCV 4.10.0 missing or changed. Run ./scripts/macos/Setup.command first.",
    )
    c.check_arch(c.DLL)
    if plugin_only:
        c.check(
            stamp.is_file()
            and c.CACHED_BRIDGE.is_file()
            and stamp.read_text().strip() == signature(),
            "Bridge cache or inputs changed. Run ./scripts/macos/Rebuild.command without --plugin-only.",
        )
        print("Reusing the verified MediaPipe bridge.", flush=True)
        return
    package = c.MP / "track_obs_tasks_bridge"
    prepare_metal_sources()
    package.mkdir(exist_ok=True)
    copies = {
        "bridge/BUILD.macos.bazel": package / "BUILD.bazel",
        "bridge/apple-support-uuid.patch": package / "apple-support-uuid.patch",
        "bridge/macos.exports": package / "macos.exports",
        "bridge/metal_device.h": package / "metal_device.h",
        "bridge/metal_device.mm": package / "metal_device.mm",
        "bridge/opencv_macos.BUILD": c.REPO / "BUILD.bazel",
        "bridge/track_mediapipe_tasks_bridge.cc": package / "track_mediapipe_tasks_bridge.cc",
        "include/track_mediapipe_bridge.h": package / "track_mediapipe_bridge.h",
    }
    for rel, dst in copies.items():
        if not dst.exists() or c.sha(c.ROOT / rel) != c.sha(dst):
            shutil.copyfile(c.ROOT / rel, dst)
    env = os.environ.copy()
    shims = c.TOOLS / "python"
    shims.mkdir(exist_ok=True)
    for name in ("python", "python3"):
        path = shims / name
        if path.is_symlink():
            path.unlink()
        path.symlink_to(sys.executable)
    env["PATH"] = str(shims) + os.pathsep + env["PATH"]
    env["PYTHON_BIN_PATH"] = sys.executable
    env["HERMETIC_PYTHON_VERSION"] = env["TF_PYTHON_VERSION"] = "3.12"
    root = Path(cfg["bazel_root"])
    print("Bazel output root:", root, flush=True)
    target = "//track_obs_tasks_bridge:" + c.BRIDGE
    c.run(
        c.BAZEL,
        "--output_user_root=" + str(root),
        "build",
        "-c",
        "opt",
        "--noenable_bzlmod",
        "--cpu=darwin_" + c.ARCH,
        # MediaPipe disables C++ toolchain resolution in its .bazelrc.
        # Select Apple support explicitly so objc_library can compile Metal
        # sources, including with the standalone macOS Command Line Tools.
        "--crosstool_top=@local_config_apple_cc//:toolchain",
        "--host_crosstool_top=@local_config_apple_cc//:toolchain",
        "--apple_crosstool_top=@local_config_apple_cc//:toolchain",
        "--apple_platform_type=macos",
        # With CLT, Bazel cannot discover an Xcode version and otherwise
        # falls back to an obsolete SDK (10.11) for Apple execution actions.
        "--macos_sdk_version=" + c.run(
            "xcrun", "--sdk", "macosx", "--show-sdk-version", capture=True
        ),
        "--macos_minimum_os=" + c.MIN_OS,
        "--jobs=" + c.JOBS,
        "--cxxopt=-std=c++20",
        "--host_cxxopt=-std=c++20",
        "--define=MEDIAPIPE_DISABLE_GPU=0",
        "--define=MEDIAPIPE_FORCE_CPU_INFERENCE=false",
        "--copt=-DMEDIAPIPE_GPU_BUFFER_USE_CV_PIXEL_BUFFER=1",
        "--define=xnn_enable_avxvnniint8=false",
        "--repo_env=HERMETIC_PYTHON_VERSION=3.12",
        "--repo_env=TF_PYTHON_VERSION=3.12",
        "--repo_env=PYTHON_BIN_PATH",
        "--repo_env=PATH",
        "--override_repository=macos_opencv=" + str(c.REPO),
        target,
        cwd=c.MP,
        env=env,
    )
    built = c.MP / "bazel-bin" / package.name / c.BRIDGE
    c.check_arch(built)
    c.CACHED_BRIDGE.parent.mkdir(exist_ok=True, parents=True)
    with tempfile.TemporaryDirectory(dir=c.CACHED_BRIDGE.parent) as tmp:
        out = Path(tmp) / c.BRIDGE
        shutil.copyfile(built, out)
        os.replace(out, c.CACHED_BRIDGE)
    c.atomic_write(stamp, signature() + "\n")


def build():
    parser = argparse.ArgumentParser()
    parser.add_argument("--plugin-only", action="store_true")
    parser.add_argument("--check-gpu", action="store_true",
                        help="also require a successful Metal run before staging")
    args = parser.parse_args()
    cfg = c.settings()
    app = Path(cfg["obs"])
    obs = c.check_obs(app)
    frontend = c.frontend_library(app)
    qt = c.qt_sdk_dir()
    model = c.DEPS / c.MODEL
    c.verify_model(model)
    bridge(cfg, args.plugin_only)
    out = c.BUILD / "plugin"
    c.run(
        "cmake",
        "-S",
        c.ROOT,
        "-B",
        out,
        "-G",
        "Ninja",
        "-DCMAKE_BUILD_TYPE=RelWithDebInfo",
        "-DTRACK_BUILD_PLUGIN=ON",
        "-DTRACK_ENABLE_DOCK=ON",
        "-DQt6_DIR:PATH=" + str(qt),
        "-DTRACK_FRONTEND_INCLUDE:PATH=" + str(c.OBS_HEADERS.parent / "UI/obs-frontend-api"),
        "-DTRACK_FRONTEND_LIBRARY:FILEPATH=" + str(frontend),
        "-DTRACK_BUILD_TESTS=ON",
        "-DCMAKE_OSX_ARCHITECTURES=" + c.ARCH,
        "-DCMAKE_OSX_DEPLOYMENT_TARGET=" + c.MIN_OS,
        "-DTRACK_OBS_INCLUDE:PATH=" + str(c.OBS_HEADERS),
        "-DTRACK_OBS_LIBRARY:FILEPATH=" + str(obs),
        "-DTRACK_MEDIAPIPE_BRIDGE_LIBRARY:FILEPATH=" + str(c.CACHED_BRIDGE),
        "-DTRACK_OPENCV_LIBRARY:FILEPATH=" + str(c.DLL),
        "-DTRACK_POSE_MODEL:FILEPATH=" + str(model),
    )
    c.run("cmake", "--build", out, "--parallel", c.JOBS)
    env = {
        k: v
        for k, v in os.environ.items()
        if k != "TRACK_MEDIAPIPE_BRIDGE" and not k.startswith("DYLD_")
    }
    c.run("ctest", "--test-dir", out, "--output-on-failure", "--no-tests=error", env=env)
    c.STAGE.parent.mkdir(exist_ok=True, parents=True)
    with tempfile.TemporaryDirectory(dir=c.STAGE.parent) as tmp:
        stage = Path(tmp) / "new"
        c.run("cmake", "--install", out, "--prefix", stage)
        plugin = stage / c.BUNDLE
        resources = plugin / "Contents/Resources"
        licenses = resources / "licenses"
        licenses.mkdir(exist_ok=True)
        for name, src in c.LICENSES.items():
            shutil.copyfile(src, licenses / name)
        bundle.relocate(plugin, obs)
        bundle.sign(plugin)
        checker = out / "bridge-frame-check"
        library = plugin / "Contents/Frameworks" / c.BRIDGE
        staged_model = resources / "mediapipe" / c.MODEL
        c.verify_model(staged_model)
        c.run(checker, library, staged_model, env=env, timeout=180)
        if args.check_gpu:
            c.run(checker, library, staged_model, "--gpu", env=env, timeout=180)
        bundle.payload(plugin, stage)
        bundle.publish_stage(stage)
    print("Ready to install:", c.STAGE / c.PAYLOAD)


if __name__ == "__main__":
    c.main(build)
