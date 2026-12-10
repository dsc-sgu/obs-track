# Building OBS Tracking Person on Linux

Linux releases are `.tar.gz` archives containing one `obs-track-filter/` directory. Installing a release requires neither a package manager nor `sudo`; see [installation](README.md#linux).

## Build targets

| Target                                          | OBS SDK and runtime used for the initial archive | ELF dependencies                            | Architecture       |
| ----------------------------------------------- | ------------------------------------------------ | ------------------------------------------- | ------------------ |
| Ubuntu 24.04, native OBS from APT               | OBS 30.0.2                                       | `libobs.so.0`, `libobs-frontend-api.so.0`   | `x86_64` (`amd64`) |
| ALT Regular, native OBS from the ALT repository | OBS 33.0.3                                       | `libobs.so.30`, `libobs-frontend-api.so.30` | `x86_64` (`amd64`) |

The initial archives were smoke-tested on these targets: OBS loaded the module and the bundled MediaPipe v4 bridge processed a test frame on CPU. The OBS modules were built from source; the smoke test did not rebuild the bridge from scratch. OBS 30 is the API baseline, not a guarantee that every newer OBS build is binary-compatible. Flatpak and other OBS distributions need separate testing. For `aarch64` (`arm64`), use a native ARM64 build environment and rebuild the plugin, bridge and OpenCV. Linux ARM64 releases have not been verified.

## Build dependencies

On Ubuntu and ALT Linux, you can install them by running `bash scripts/linux/setup.sh` from the project root.

- OBS Studio, libobs, OBS frontend API, Qt 6 Widgets
- GCC, Clang, CMake, CTest, Ninja
- GNU Binutils, pkg-config, patchelf, SIMDe, zlib, EGL, OpenGL, OpenGL ES, FFmpeg (libavcodec, libavformat, libswscale)
- Python 3, NumPy, Git, curl, CA certificates, tar, gzip, zip, unzip, patch, flock, Bazel or Bazelisk.

## Build

From the project root:

```bash
bash scripts/linux/setup.sh
export TRACK_BUILD_DIR="$PWD/build/linux-$(uname -m)-$(. /etc/os-release; echo "$ID")"
TRACK_JOBS=4 bash scripts/linux/build.sh
```

Use `libobs_DIR` or `CMAKE_PREFIX_PATH` for a separate OBS SDK; if needed, set `TRACK_FRONTEND_INCLUDE` and `TRACK_FRONTEND_LIBRARY` to the matching frontend API. Use separate build directories when changing SDKs or targets.

`build.sh` builds private OpenCV 4.6 from pinned sources, the MediaPipe Tasks v0.10.35 bridge with Bazel, and the OBS module with CMake. It runs the tests and checks a frame on CPU. Add `TRACK_CHECK_GPU=1` for a GPU smoke test in an environment with working EGL. The first build needs network access. Lower `TRACK_JOBS` if memory is limited. Set `TRACK_MEDIAPIPE_ROOT` to reuse a MediaPipe source tree or `TRACK_POSE_MODEL` to use a local Pose Landmarker Lite model.

The staged plugin is under `$TRACK_BUILD_DIR/stage/obs-track-filter/`. The bridge is next to the module under `bin/64bit/obs-track-filter-runtime/`, and it finds its private OpenCV libraries using `$ORIGIN/opencv`. The archive does not bundle OBS, Qt, glibc or graphics drivers.

## Rebuild or reuse a bridge

For a normal incremental rebuild, run `bash scripts/linux/rebuild.sh`. If only the OBS module or resources changed, run:

```bash
bash scripts/linux/rebuild.sh --plugin-only
```

This reuses the bridge only if its build signature still matches. To supply a compatible prebuilt runtime explicitly, set `TRACK_RUNTIME_DIR` to the directory containing `libtrack_mediapipe.so` and `opencv/` with regular SONAME files and `OpenCV-LICENSE`. This skips rebuilding the bridge, not the ELF and frame checks. If a prebuilt bridge needs only `core` and `imgproc`, build those libraries in the target environment with `bash scripts/linux/build-opencv.sh --minimal`.

## Create and verify the release

Build and package the shared x86_64 release in Ubuntu 24.04 with native OBS 30. The same Ubuntu-built archive has been tested on Ubuntu 24.04, ALT Regular and Arch Linux. A separate ALT archive is not needed for those tested setups.

```bash
python3 scripts/linux/package-archive.py --stage "$TRACK_BUILD_DIR/stage" --portable
```

`dist/` will contain `obs-track-filter-linux-x86_64.tar.gz` and its SHA-256 checksum. Optionally pass `--revision 1` to create `obs-track-filter-1_linux-x86_64.tar.gz` instead. For other build targets, omit `--portable` to keep the distro and OBS major version in the name. `bundle-info.json` records the plugin version, revision (if specified), observed OBS version, architecture, requested OBS SONAMEs and required `GLIBC`, `GLIBCXX` and `CXXABI` symbol versions. Pass `--check` to validate the stage without publishing.

Before publishing, test an extracted archive in OBS without any second copy of the plugin. Verify the filter and its dock with a video source. Test GPU separately if claiming GPU support. Only advertise one archive across multiple distributions after the same binary has passed on each target. Check redistribution terms for the bundled model and binaries, and include the required licenses and notices.
