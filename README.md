# OBS Tracking Person

A plugin for [OBS Studio](https://obsproject.com/) tracks the movements of people available in the source and features a panel for quickly switching between them within a scene. It is used to host live streams or record video presentations in both landscape and portrait orientations.

The plugin is based on a [MediaPipe 0.10.35](https://github.com/google-ai-edge/mediapipe) (Pose Landmarker Lite), which makes it optimized for devices with varying performance levels and ensures it has the smallest file size.

GPU Support: Linux, macOS.

## Usage

- Add the "Tracking Person" filter to any source with an image (Media, Web-Cameras, etc.)
- Attach the dock to the program interface

## Features

- Detection of up to 6 people
- Switching between people in real time (filter, dock)
- Thumbnail settings (size, scaling, dead zone, vertical offset)
- Model configuration (performance (CPU/GPU), motion smoothness, FPS limit, frame scale for recognition)

## Installing

### Windows

For native OBS on x86_64 or amd64, use `obs-track-filter-x86_64.zip`; for arm64, use `obs-track-filter-arm64.zip`.

After downloading the release, unpack the archive and run the installation file:

```powershell
cd obs-track-filter-{REVISION}_win-{ARCH}
.\scripts\Install.cmd
```

If you prefer manual installation, extract the entire `obs-track-filter` folder into `C:\ProgramData\obs-studio\plugins`.

### Linux

The Linux build targets native OBS Studio **30.0 or later**. OBS 30.0.2 is the reference build and test version on Ubuntu 24.04.

For native OBS on x86_64, use `obs-track-filter_linux-x86_64.tar.gz`; for amd64, use `obs-track-filter_linux-amd64.tar.gz`. The same archive has been tested on Ubuntu 24.04, ALT Regular and Arch Linux. It is not intended for Flatpak OBS.

Extract the entire `obs-track-filter` folder into `~/.config/obs-studio/plugins/` (or `$XDG_CONFIG_HOME/obs-studio/plugins/` if set). For example:

```bash
plugins="${XDG_CONFIG_HOME:-$HOME/.config}/obs-studio/plugins"
mkdir -p -- "$plugins"
tar -xzf obs-track-filter-linux-{ARCH}.tar.gz -C "$plugins"
```

### macOS

Download `obs-track-filter-{REVISION}_macos-arm64.dmg` for Apple Silicon or
`obs-track-filter-{REVISION}_macos-x86_64.dmg` for Intel. The plugin and OBS
must use the same architecture.

Open the disk image, quit OBS Studio app, and open `scripts/Install.command`
inside the mounted volume. Do not drag the plugin into Applications.
To uninstall it, quit OBS and run `scripts/Uninstall.command`.

If using a ZIP distribution instead, extract the entire archive before running
`scripts/Install.command`. Keep the scripts, plugin ZIP and checksum together.

## Building from source

The plugin was built and tested on macOS (13+), Windows 10 and Linux (Ubuntu 24.04 (OBS 30.0.2), ALT Regular (OBS 33.0.3), Arch (OBS 33.0.3)).

- Linux: [build from source](BUILDING-LINUX.md).
- macOS: [build from source](BUILDING-MACOS.md).
- Windows: [build from source](BUILDING-WINDOWS.md).

### Building a macOS release

From the repository root, prepare the dependencies, build the plugin and create
a DMG for the current Mac architecture:

```bash
export DEVELOPER_DIR=/Library/Developer/CommandLineTools

TRACK_JOBS=2 ./scripts/macos/Setup.command --bazel-root "$PWD/.deps/bazel" &&
TRACK_JOBS=2 ./scripts/macos/Build.command --check-gpu &&
./scripts/macos/Package.command --architecture native --format dmg --revision 1
```

Install the [macOS build prerequisites](BUILDING-MACOS.md) before running these
commands. Full Xcode is not required. Setup must be repeated if `.deps/` has
been removed; packaging requires a completed build in `stage/`.

The DMG and its `.dmg.sha256` checksum are written to `dist/`. Upload both to
the GitHub release. Use `--format both` to also create a ZIP, or `--format zip`
for ZIP only (the default). Increase `--revision` for each new distribution.
Packaging does not build other architectures: `--architecture all` requires
completed arm64 and x86_64 builds.

By default the disk image is not signed or notarized. Developer ID signing and
notarization options are described in [Packaging](BUILDING-MACOS.md#packaging).

## License

OBS Tracking Person is licensed under the GNU General Public License, version 3 only (`GPL-3.0-only`). See `LICENSE` in the source tree or `Tracking-Person.txt` in the release's license directory. Third-party components retain their own licenses.

### Third-party licenses and notices

Not every component below is included in every release. The full license texts are provided with the relevant binaries.

| Component | Where used | License and upstream source |
| --- | --- | --- |
| MediaPipe Tasks 0.10.35, by Google and contributors | MediaPipe bridge on Linux, macOS and Windows; the Windows ARM64 release includes `libmediapipe.dll` | Apache-2.0 (`MediaPipe.txt`), [MediaPipe v0.10.35](https://github.com/google-ai-edge/mediapipe/tree/v0.10.35) |
| MediaPipe Pose Landmarker Lite model, by Google | All releases with the default `pose_landmarker_lite.task` | Apache-2.0 (same text as `MediaPipe.txt`), [model card](https://huggingface.co/litert-community/MediaPipe-PoseLandmarker-Lite), [model file](https://storage.googleapis.com/mediapipe-models/pose_landmarker/pose_landmarker_lite/float16/1/pose_landmarker_lite.task) |
| OpenCV 4.6.0 | Linux archives with private OpenCV | Apache-2.0 (`OpenCV-LICENSE`), [OpenCV 4.6.0](https://github.com/opencv/opencv/tree/4.6.0) |
| OpenCV 4.10.0 | macOS | Apache-2.0 (`OpenCV.txt`), [OpenCV 4.10.0](https://github.com/opencv/opencv/tree/4.10.0) |
| OpenCV 3.4.10 | Windows x86_64 (`opencv_world3410.dll`); not Windows ARM64 | BSD-3-Clause (`OpenCV.txt`), [OpenCV 3.4.10](https://github.com/opencv/opencv/tree/3.4.10) |
| zlib, by Jean-loup Gailly and Mark Adler | OpenCV builds that bundle zlib | zlib license (`zlib.txt`), see `3rdparty/zlib` in the matching OpenCV source |
| SIMDe, by its contributors | Available through the OBS SDK headers at build time | MIT and CC0 notices (`SIMDe.txt`), [OBS SDK notice](https://github.com/obsproject/obs-studio/blob/30.0.2/libobs/util/simde/LICENSE.simde) |
| OBS Studio and its SDK | External host and SDK; the OBS application is not included | GPL-2.0-or-later for libobs, [OBS source and licensing](https://github.com/obsproject/obs-studio) |

The SHA-256 of the default Pose Landmarker Lite model is `59929e1d1ee95287735ddd833b19cf4ac46d29bc7afddbbf6753c459690d574a`. If you substitute a different model or runtime, verify its license and update the release notices accordingly.

Before distributing binaries, include any additional notices required by the components actually linked into that build. Provide the corresponding source as required by GPLv3, including the matching bridge sources, patches and build scripts. A link to the current branch alone is not a substitute for the matching source.

### Created by [@perfilovda](https://github.com/perfilovda), [@Ezhkin-Kot](https://github.com/Ezhkin-Kot), [@mickleon](https://github.com/mickleon), modern technology and a big heart ❤️
