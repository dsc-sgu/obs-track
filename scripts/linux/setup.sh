#!/usr/bin/env bash
# Build and packaging tools for native system OBS.
set -euo pipefail
if (( EUID != 0 )); then exec sudo bash "$0" "$@"; fi
. /etc/os-release
if [[ $ID == fedora ]]; then
  dnf install gcc gcc-c++ clang clang18 cmake ninja-build pkgconf-pkg-config git /usr/bin/curl \
    ca-certificates unzip zip patch util-linux python3 python3-devel python3-numpy \
    obs-studio obs-studio-devel qt6-qtbase-devel simde-devel opencv-devel libglvnd-devel \
    mesa-libEGL-devel rpm-build redhat-rpm-config binutils tar gzip /usr/bin/ffmpeg
  pkg-config --modversion opencv4 libobs
  exit
fi
apt-get update
apt-get install build-essential dpkg-dev binutils clang-18 cmake ninja-build pkg-config \
  git curl ca-certificates unzip zip patch util-linux python3 python3-dev python3-numpy \
  python-is-python3 obs-studio libobs-dev qt6-base-dev libsimde-dev libopencv-dev mesa-common-dev \
  libegl-dev libgl-dev libgles-dev libavcodec-dev libavformat-dev libswscale-dev ffmpeg
printf 'OpenCV %s\n' "$(pkg-config --modversion opencv4)"
dpkg-query -W obs-studio libobs-dev
