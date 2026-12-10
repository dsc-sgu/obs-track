"""Common settings for the macOS developer commands. Python 3.12+."""

from __future__ import annotations

import contextlib
import fcntl
import hashlib
import json
import os
import platform
import plistlib
import re
import shlex
import shutil
import subprocess
import sys
import tempfile
import zipfile
from pathlib import Path

ROOT = Path(__file__).resolve().parents[2]
NAME = "obs-track-filter"
BUNDLE = NAME + ".plugin"
VERSION = re.search(r"project\(\s*obs-track-filter\s+VERSION\s+([0-9.]+)\s",
                    (ROOT / "CMakeLists.txt").read_text(), re.I)[1]
ARCH = platform.machine()
MIN_OS = "13.0"
BRIDGE = "libtrack_mediapipe.dylib"
CV = "libopencv_world.410.dylib"
MODEL = "pose_landmarker_lite.task"
MODEL_SHA = "59929e1d1ee95287735ddd833b19cf4ac46d29bc7afddbbf6753c459690d574a"
DEPS = ROOT / ".deps"
SRC = DEPS / "src"
MP = SRC / "mediapipe-0.10.35"
OBS_HEADERS = SRC / "obs-studio-30.0.0" / "libobs"
CV_SRC = SRC / "opencv-4.10.0"
TOOLS = DEPS / "tools" / ARCH
BAZEL = TOOLS / "bazel-7.4.1"
BUILD = ROOT / "build" / ARCH
CV_PREFIX = BUILD / "opencv"
REPO = BUILD / "macos_opencv"
DLL = REPO / "lib/libopencv_world.dylib"
CACHED_BRIDGE = BUILD / "bridge" / BRIDGE
STAGE = ROOT / "stage" / ARCH
SETTINGS = DEPS / ("macos-" + ARCH + ".json")
PAYLOAD = NAME + "-" + ARCH + ".zip"
CODES = ("MacOS/" + NAME, "Frameworks/" + BRIDGE, "Frameworks/" + CV)
LICENSES = {
    "OpenCV.txt": CV_SRC / "LICENSE",
    "MediaPipe.txt": MP / "LICENSE",
    "OBS.txt": OBS_HEADERS.parent / "COPYING",
    "SIMDe.txt": OBS_HEADERS / "util/simde/LICENSE.simde",
    "zlib.txt": CV_SRC / "3rdparty/zlib/LICENSE",
}
FILES = {
    "Info.plist",
    *CODES,
    "Resources/mediapipe/" + MODEL,
    "Resources/locale/en-US.ini",
    "Resources/locale/ru-RU.ini",
    "Resources/effects/track_crop.effect",
    "_CodeSignature/CodeResources",
    *("Resources/licenses/" + f for f in LICENSES),
}
JOBS = os.environ.get("TRACK_JOBS", str(min(4, os.cpu_count() or 2)))


def check(ok, message):
    if not ok:
        raise RuntimeError(message)


def sha(path):
    with open(path, "rb") as stream:
        return hashlib.file_digest(stream, "sha256").hexdigest()


def run(*args, cwd=ROOT, capture=False, env=None, timeout=None):
    cmd = list(map(str, args))
    if not capture:
        print("+", shlex.join(cmd), flush=True)
    p = subprocess.run(
        cmd,
        check=True,
        cwd=cwd,
        env=env,
        text=True,
        timeout=timeout,
        stdout=subprocess.PIPE if capture else None,
    )
    return p.stdout.strip() if capture else None


def atomic_write(path, data):
    path.parent.mkdir(parents=True, exist_ok=True)
    with tempfile.TemporaryDirectory(dir=path.parent) as tmp:
        f = Path(tmp) / path.name
        f.write_text(data, encoding="utf-8")
        os.replace(f, path)


def verify_model(path):
    check(path.is_file() and sha(path) == MODEL_SHA, "Wrong model or SHA-256. Run ./scripts/macos/Setup.command.")
    with zipfile.ZipFile(path) as task:
        for name in ("pose_detector.tflite", "pose_landmarks_detector.tflite"):
            with task.open(name) as part:
                check(part.read(8)[4:] == b"TFL3", "Invalid model member " + name)


def check_arch(file):
    slices = run("lipo", "-archs", file, capture=True).split()
    check(ARCH in slices, f"{file} contains {slices}, expected {ARCH}")


def check_obs(app):
    info = plistlib.loads((app / "Contents/Info.plist").read_bytes())
    version = info["CFBundleShortVersionString"]
    check(int(version.split(".")[0]) >= 30, "OBS Studio 30 or later is required.")
    frameworks = app / "Contents/Frameworks"
    for rel in (
        "libobs.framework/libobs",
        "libobs.framework/Versions/A/libobs",
        "libobs.0.dylib",
        "libobs.dylib",
    ):
        binary = frameworks / rel
        if binary.is_file():
            check_arch(binary)
            print(f"OBS {version} ({ARCH}): {binary}", flush=True)
            return binary.resolve()
    raise RuntimeError(f"No libobs framework in {app}. Set TRACK_OBS_APP to the official OBS.app.")


def frontend_library(app):
    frameworks = app / "Contents/Frameworks"
    for binary in sorted(frameworks.glob("*obs-frontend-api*.dylib")):
        if binary.is_file():
            check_arch(binary)
            return binary.resolve()
    for binary in frameworks.glob("*obs-frontend-api.framework/Versions/*/*obs-frontend-api"):
        if binary.is_file():
            check_arch(binary)
            return binary.resolve()
    raise RuntimeError("OBS frontend API missing from OBS.app/Contents/Frameworks")


def qt_sdk_dir():
    override = os.environ.get("TRACK_QT6_DIR")
    if override:
        config = Path(override).expanduser() / "Qt6Config.cmake"
        check(config.is_file(), f"Qt6Config.cmake not found: {config}")
        return config.parent.resolve()
    configs = sorted((DEPS / "qt6-obs30").rglob("Qt6Config.cmake"))
    check(bool(configs), "Qt6 OBS SDK missing. Run Setup.command first.")
    return configs[0].parent


def settings():
    check(SETTINGS.is_file(), "Run ./scripts/macos/Setup.command first.")
    values = json.loads(SETTINGS.read_text())
    check(values["project"] == str(ROOT), "Project moved. Run ./scripts/macos/Setup.command again.")
    return values


def basic_checks(build_tools=True):
    check(sys.platform == "darwin" and ARCH in ("arm64", "x86_64"), "Run this command on a Mac.")
    check(sys.version_info >= (3, 12), "Use Python 3.12 or newer.")
    check(int(platform.mac_ver()[0].split(".")[0]) >= 13, "This kit targets macOS 13 or later.")
    check(re.fullmatch(r"[1-9][0-9]*", JOBS), "TRACK_JOBS must be a positive integer.")
    if ARCH == "x86_64":
        probe = subprocess.run(
            ["sysctl", "-in", "sysctl.proc_translated"], check=False, capture_output=True, text=True
        )
        check(
            probe.stdout.strip() != "1",
            "Run Terminal and Python natively on Apple Silicon, without Rosetta.",
        )
    required = ["codesign", "lipo"]
    if build_tools:
        required += [
            "xcrun",
            "cmake",
            "ctest",
            "ninja",
            "git",
            "curl",
            "install_name_tool",
            "otool",
            "nm",
        ]
    for tool in required:
        check(shutil.which(tool), f"Missing {tool}. See BUILDING-MACOS.md.")
    if not build_tools:
        return
    v = run("cmake", "--version", capture=True).splitlines()[0]
    m = re.search(r"(\d+)\.(\d+)", v)
    check(m and tuple(map(int, m.groups())) >= (3, 28), "CMake 3.28+ is required.")
    print(v, " / ", ARCH, flush=True)
    # CMake/Ninja use the macOS SDK and Clang directly. Do not require
    # xcodebuild here: it is absent from standalone Command Line Tools.
    run("xcrun", "clang", "--version")
    sdk = run("xcrun", "--sdk", "macosx", "--show-sdk-path", capture=True)
    check(Path(sdk).is_dir(), f"Missing macOS SDK: {sdk}")
    print("macOS SDK:", sdk, flush=True)


@contextlib.contextmanager
def lock(path):
    path.parent.mkdir(parents=True, exist_ok=True)
    with path.open("a") as out:
        try:
            fcntl.flock(out, fcntl.LOCK_EX | fcntl.LOCK_NB)
        except BlockingIOError:
            raise RuntimeError(f"Another build is using {path}") from None
        yield


def main(fn, *, build_tools=True):
    try:
        basic_checks(build_tools)
        with lock(DEPS / "macos.lock"):
            fn()
    except (
        OSError,
        ValueError,
        RuntimeError,
        KeyError,
        subprocess.SubprocessError,
        zipfile.BadZipFile,
    ) as exc:
        sys.exit(f"ERROR: {exc}")
