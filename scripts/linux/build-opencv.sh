#!/usr/bin/env bash
# Build a private OpenCV SDK and a runtime directory in the target environment.
set -euo pipefail
src=$(cd -- "$(dirname -- "$0")/../.." && pwd -P)
arch=$(uname -m)
. /etc/os-release
work=${TRACK_OPENCV_WORK_DIR:-$src/build/opencv-$ID-$arch}
cache=${TRACK_DOWNLOAD_DIR:-$src/build/cache}
jobs=${TRACK_JOBS:-2}
version=4.6.0
hash=1ec1cba65f9f20fe5a41fda1586e01c70ea0c9a6d7b67c9e13edf0cfe2239277
modules=core,imgproc,calib3d,features2d,highgui,imgcodecs,video,videoio
case ${1:-} in
  '') ;;
  --minimal) modules=core,imgproc ;;
  *) echo "Usage: $0 [--minimal]" >&2; exit 2 ;;
esac
mkdir -p -- "$work" "$cache"
work=$(realpath -- "$work")
archive="$cache/opencv-$version.tar.gz"
verify() { printf '%s  %s\n' "$hash" "$1" | sha256sum --check --status; }
if ! verify "$archive" 2>/dev/null; then
  download=$(mktemp -- "$cache/opencv.XXXXXXXX")
  trap 'rm -f -- "$download"' EXIT
  curl -fL --retry 3 "https://codeload.github.com/opencv/opencv/tar.gz/refs/tags/$version" -o "$download"
  verify "$download" || { echo 'OpenCV source checksum mismatch' >&2; exit 1; }
  mv -f -- "$download" "$archive"
  trap - EXIT
fi
if [[ ! -d "$work/opencv-$version" ]]; then
  tar -xzf "$archive" -C "$work"
fi
source_dir="$work/opencv-$version"
cmake -S "$source_dir" -B "$work/obj" -G Ninja \
  -DCMAKE_BUILD_TYPE=Release -DCMAKE_INSTALL_PREFIX="$work/sdk" -DCMAKE_INSTALL_LIBDIR=lib \
  -DCMAKE_INSTALL_RPATH='$ORIGIN' -DCMAKE_CXX_STANDARD=14 \
  -DBUILD_SHARED_LIBS=ON -DBUILD_LIST="$modules" -DCPU_DISPATCH= \
  -DBUILD_TESTS=OFF -DBUILD_PERF_TESTS=OFF -DBUILD_EXAMPLES=OFF -DBUILD_JAVA=OFF \
  -DBUILD_opencv_apps=OFF -DBUILD_opencv_python3=OFF -DOPENCV_GENERATE_PKGCONFIG=OFF \
  -DWITH_IPP=OFF -DWITH_ITT=OFF -DWITH_ADE=OFF -DWITH_OPENCL=OFF -DWITH_OPENGL=OFF \
  -DWITH_LAPACK=OFF -DWITH_EIGEN=OFF -DWITH_TBB=OFF -DWITH_OPENMP=OFF \
  -DWITH_FFMPEG=OFF -DWITH_GSTREAMER=OFF -DWITH_V4L=OFF -DWITH_GTK=OFF -DWITH_QT=OFF \
  -DWITH_JPEG=OFF -DWITH_PNG=OFF -DWITH_TIFF=OFF -DWITH_WEBP=OFF -DWITH_OPENEXR=OFF \
  -DWITH_OPENJPEG=OFF -DWITH_JASPER=OFF -DWITH_PROTOBUF=OFF
cmake --build "$work/obj" --parallel "$jobs"
# Use a clean install prefix so changing BUILD_LIST cannot leave stale runtime files.
mkdir -p "$work/sdk" "$work/runtime"
find "$work/sdk/lib" -maxdepth 1 -name 'libopencv_*.so*' -delete 2>/dev/null || [[ ! -d "$work/sdk/lib" ]]
cmake --install "$work/obj"
find "$work/runtime" -maxdepth 1 -type f -name 'libopencv_*.so.*' -delete
shopt -s nullglob
libs=("$work/sdk/lib/"libopencv_*.so)
(( ${#libs[@]} )) || { echo 'No installed OpenCV libraries' >&2; exit 1; }
for lib in "${libs[@]}"; do
  soname=$(LC_ALL=C readelf -dW "$lib" | awk -F '[][]' '/\(SONAME\)/ { print $2 }')
  [[ $soname =~ ^libopencv_[a-z0-9_]+\.so\.[0-9]+$ ]] || exit 1
  cp -L -- "$lib" "$work/runtime/$soname"
done
cp -- "$source_dir/LICENSE" "$work/runtime/OpenCV-LICENSE"
printf 'OpenCV SDK: %s/sdk\nOpenCV runtime: %s/runtime\n' "$work" "$work"
