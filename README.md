## OBS Tracking Person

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

## Building

The plugin was built and tested on MacOS (13+), Windows and Linux (Ubuntu, ALT Linux).

The build instructions for each operating system are located in the root directory.