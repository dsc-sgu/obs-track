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

For native OBS on x86_64 or amd64, use `obs-track-filter-x86_64.zip`; for arm64, use `obs-track-filter-arm64.zip`.

After downloading the release, unpack the archive and run the installation file:

```bash
cd obs-track-filter-{REVISION}_macos-{ARCH}
./scripts/Install.command
```

## Building from source

The plugin was built and tested on macOS (13+), Windows 10 and Linux (Ubuntu 24.04 (OBS 30.0.2), ALT Regular (OBS 33.0.3), Arch (OBS 33.0.3)).

- Linux: [build from source](BUILDING-LINUX.md).
- macOS: [build from source](BUILDING-MACOS.md).
- Windows: [build from source](BUILDING-WINDOWS.md).

### Created by [@perfilovda](https://github.com/perfilovda), [@Ezhkin-Kot](https://github.com/Ezhkin-Kot), [@mickleon](https://github.com/mickleon), modern technology and a big heart ❤️
