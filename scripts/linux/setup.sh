#!/usr/bin/env bash
# Install development dependencies; users of a release archive do not run this.
set -euo pipefail
. /etc/os-release
privilege=()
if (( EUID != 0 )); then privilege=(sudo); fi
case $ID in
  ubuntu)
    "${privilege[@]}" apt-get update
    "${privilege[@]}" apt-get install build-essential binutils clang-18 cmake ninja-build pkg-config \
      git curl ca-certificates unzip zip patch util-linux python3 python3-dev python3-numpy \
      python-is-python3 obs-studio libobs-dev qt6-base-dev libsimde-dev patchelf zlib1g-dev \
      libegl-dev libgl-dev libgles-dev libavcodec-dev libavformat-dev libswscale-dev ffmpeg
    ;;
  altlinux)
    "${privilege[@]}" apt-get install gcc gcc-c++ clang binutils cmake ctest ninja-build pkg-config \
      git curl ca-certificates unzip zip patch util-linux python3 python3-dev python3-module-numpy \
      obs-studio libobs-devel qt6-base-devel simde-devel patchelf zlib-devel libglvnd-devel \
      libavcodec-devel libavformat-devel libswscale-devel ffmpeg
    ;;
  *)
    echo "Install the OBS/Qt SDK and the build tools manually on $ID." >&2
    exit 2
    ;;
esac
obs --version
cmake --version
