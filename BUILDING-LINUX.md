# Building OBS Tracking Person on Linux

## 1. Choose a build environment

The Linux build targets native OBS Studio **30.0 or later**. For the shared **x86_64** (`amd64`) archive, use Ubuntu 24.04 (a host, VM, or `ubuntu:24.04` container) with OBS Studio and its matching SDK from Ubuntu APT. Ubuntu 24.04 provides OBS **30.0.2** by default; this is the build and test baseline. Compatibility with upstream 30.0.0 is expected at the OBS ABI level, but the finished archive has not been tested on that exact version. ALT Linux is also supported by the setup script for local builds.

For **aarch64** (`arm64`), repeat the build in a native ARM64 Linux environment with a matching OBS runtime and SDK.

## 2. Install build dependencies

On Ubuntu and ALT Linux, run from the project root:

```bash
bash scripts/linux/setup.sh
```

- OBS Studio, libobs, OBS frontend API, Qt 6 Widgets
- GCC, Clang, CMake (3.28+), CTest, Ninja, GNU Binutils, pkg-config, patchelf
- SIMDe, zlib, EGL, OpenGL, OpenGL ES, FFmpeg (libavcodec, libavformat, libswscale)
- Python 3, NumPy, Git, curl, CA certificates, tar, gzip, zip, unzip, patch, flock, Bazel or Bazelisk

On Ubuntu, verify the installed OBS runtime (`obs-studio`) and SDK (`libobs-dev`) match:

```bash
dpkg-query -W obs-studio libobs-dev
```

## 3. Build and stage the plugin

```bash
export TRACK_BUILD_DIR="$PWD/build/linux-$(. /etc/os-release; printf '%s' "$ID${VERSION_ID:+-$VERSION_ID}")-$(uname -m)"
TRACK_JOBS=4 bash scripts/linux/build.sh
```

The script builds private OpenCV and the MediaPipe bridge, then builds the OBS module, runs the tests, and checks frame processing on CPU. It writes the plugin and a native validation receipt to `$TRACK_BUILD_DIR/stage/`. The first build needs network access; lower `TRACK_JOBS` if memory is limited. Add `TRACK_CHECK_GPU=1` to test GPU processing in an environment with working EGL.

- For a separate OBS SDK, set `libobs_DIR` or `CMAKE_PREFIX_PATH`. If needed, set `TRACK_FRONTEND_INCLUDE` and `TRACK_FRONTEND_LIBRARY` to the matching frontend API. Use a separate build directory when changing SDKs.
- To reuse an existing MediaPipe checkout or model, set `TRACK_MEDIAPIPE_ROOT` or `TRACK_POSE_MODEL`.
- To rebuild, run `bash scripts/linux/rebuild.sh` with the same environment. If only the module or resources changed, add `--plugin-only` to reuse a verified bridge.
- To supply a prebuilt bridge explicitly, set `TRACK_RUNTIME_DIR` to a directory containing `libtrack_mediapipe.so` and `opencv/` with regular files named by their SONAME and `OpenCV-LICENSE`. If the bridge only needs `core` and `imgproc`, build those private libraries in the target environment with `bash scripts/linux/build-opencv.sh --minimal`.

## 4. Package the build

**One architecture:** run the packager in the same environment where you built the plugin. For the shared x86_64 release, pass `--portable` to enforce the Ubuntu 24.04 / OBS 30 baseline:

```bash
python3 scripts/linux/package-archive.py --stage "$TRACK_BUILD_DIR/stage" --portable
```

For ARM64 or a local build on another distribution, use the same command without `--portable`.

**Both architectures:** build natively on each architecture, then bring both complete `stage/` directories, including their validation receipts, to the packaging machine. If both are under `build/linux-*/stage` with the architecture at the end of the parent directory name, the packager finds them automatically. Otherwise, specify their paths:

```bash
python3 scripts/linux/package-archive.py \
  --stage-x86_64 /path/to/x86_64/stage \
  --stage-aarch64 /path/to/aarch64/stage
```

The packager writes `obs-track-filter_linux-x86_64.tar.gz` and/or `obs-track-filter_linux-aarch64.tar.gz` to `dist/`, with a `.sha256` file for each archive. Optional `--revision 1` records the revision in `bundle-info.json` without changing the filename. Use `--check` to validate a stage without creating archives.

## 5. Verify before publishing

1. Verify the archive with `sha256sum -c` and follow the [installation instructions](README.md#linux) on each target system. Remove or disable any other copy of the plugin before testing.
2. Check that OBS loads the module, then test the filter and dock with a video source. If claiming GPU support, test GPU processing separately. Test the **same archive** on each supported system; a matching glibc version alone does not guarantee compatibility with OBS or Qt. Verify the oldest OBS version you intend to support rather than assuming that every OBS 30 build or Flatpak works.
3. Check redistribution terms for the model and binaries and include the required licenses and notices before publishing.
