#!/usr/bin/env bash
set -euo pipefail

src=$(cd -- "$(dirname -- "$0")/../.." && pwd -P)
work=${TRACK_WORK_DIR:-$HOME/build/obs-tracking-person-0.7.0}
mp=${TRACK_MEDIAPIPE_ROOT:-$work/mediapipe-v0.10.35}
. /etc/os-release
arch=$(uname -m)
profile="$ID${VERSION_ID:+-$VERSION_ID}-$arch"
build=${TRACK_BUILD_DIR:-$src/build/linux-$profile}
cv_work=${TRACK_OPENCV_WORK_DIR:-$src/build/opencv-$ID-$arch}
jobs=${TRACK_JOBS:-1}
if command -v clang-18 >/dev/null && command -v clang++-18 >/dev/null; then
  cc=${CC:-clang-18}
  cxx=${CXX:-clang++-18}
else
  cc=${CC:-clang}
  cxx=${CXX:-clang++}
fi
if [[ -z ${TRACK_RUNTIME_DIR:-} ]]; then
  cc=$(command -v -- "$cc")
  cxx=$(command -v -- "$cxx")
fi
case $arch in x86_64|aarch64) ;; *) echo "Unsupported architecture: $arch" >&2; exit 2 ;; esac
mkdir -p -- "$work" "$build"
build=$(realpath -- "$build")
cv_work=$(realpath -m -- "$cv_work")
export TRACK_OPENCV_WORK_DIR="$cv_work"
mp=$(realpath -m -- "$mp")
exec 9>"$build/.build.lock"
flock -x 9
[[ $jobs =~ ^[1-9][0-9]*$ ]] || { echo 'TRACK_JOBS must be positive' >&2; exit 2; }
cmake --version
cv_sdk="$cv_work/sdk"
cv_runtime="$cv_work/runtime"
bridge="$build/bridge/libtrack_mediapipe.so"
stamp="$build/bridge/inputs.sha256"
bridge_inputs=(bridge/BUILD.bazel bridge/bridge-exports.map bridge/opencv_linux.BUILD
               bridge/track_mediapipe_tasks_bridge.cc include/track_mediapipe_bridge.h)
bridge_signature() {
  (cd -- "$src"; sha256sum -- "${bridge_inputs[@]}")
  printf '%s\n' "$profile" "$cc" "$cxx" "$mp"
  "$cc" --version
  "$cxx" --version
  sha256sum -- "$bridge" "$cv_runtime"/libopencv_*.so.*
}
reuse_bridge=false
if [[ -n ${TRACK_RUNTIME_DIR:-} ]]; then
  # Explicit prebuilt input; verify the same staged dependencies as a fresh build.
  runtime=$(realpath -e -- "$TRACK_RUNTIME_DIR")
  bridge="$runtime/libtrack_mediapipe.so"
  cv_runtime="$runtime/opencv"
  reuse_bridge=true
fi
if [[ ${1:-} == --plugin-only ]]; then
  (( $# == 1 )) || { echo 'The plugin-only build takes no extra Bazel options' >&2; exit 2; }
  reuse_bridge=true
  if [[ -z ${TRACK_RUNTIME_DIR:-} ]] && { [[ ! -s "$bridge" || ! -f "$stamp" ]] || ! bridge_signature | cmp -s -- "$stamp" -; }; then
    echo 'Bridge cache missing or changed. Run scripts/linux/build.sh to refresh it.' >&2
    exit 1
  fi
fi

build_bridge() {
  local bazel bazel_arch tmp opencv include pkg
  "$cc" --version
  # The same checkout and Bazel output base can serve the older one-person build.
  if [[ ! -d "$mp" ]]; then
    git clone --depth 1 --branch v0.10.35 https://github.com/google-ai-edge/mediapipe.git "$mp"
  fi
  mp=$(cd -- "$mp" && pwd -P)
  if [[ -d "$mp/.git" ]] && [[ $(git -C "$mp" rev-parse HEAD) != "$(git -C "$mp" rev-parse 'v0.10.35^{commit}')" ]]; then
    echo "Use a v0.10.35 checkout: $mp" >&2
    exit 1
  fi
  if [[ ! -s "$mp/.bazelversion" ]]; then
    printf 'Missing MediaPipe checkout metadata: %s/.bazelversion\n' "$mp" >&2
    exit 1
  fi

  bazel=${BAZEL:-$work/bazelisk}
  if [[ -z "${BAZEL:-}" && ! -x "$bazel" ]]; then
    if command -v bazelisk >/dev/null; then
      bazel=$(command -v bazelisk)
    elif command -v bazel >/dev/null; then
      bazel=$(command -v bazel)
    else
      case $(uname -m) in
        x86_64) bazel_arch=amd64 ;;
        aarch64) bazel_arch=arm64 ;;
        *) echo "Unsupported architecture: $(uname -m)" >&2; exit 1 ;;
      esac
      tmp=$(mktemp -- "$work/bazelisk.XXXXXXXX")
      curl -fL --retry 3 https://github.com/bazelbuild/bazelisk/releases/download/v1.26.0/bazelisk-linux-$bazel_arch -o "$tmp"
      chmod 755 "$tmp"
      mv -- "$tmp" "$bazel"
    fi
  fi

  # Feed Bazel headers and libraries from the same private OpenCV build.
  opencv="$build/opencv-repo"
  mkdir -p "$opencv"
  printf 'workspace(name = "linux_opencv")\n' > "$opencv/WORKSPACE"
  include="$cv_sdk/include/opencv4"
  [[ -f "$include/opencv2/core.hpp" ]] || { echo "Missing OpenCV headers: $include" >&2; return 1; }
  ln -sfn -- "$include" "$opencv/headers"
  cp -- "$src/bridge/opencv_linux.BUILD" "$opencv/BUILD.bazel"

  pkg="$mp/track_obs_tasks_bridge"
  mkdir -p "$pkg"
  install -C -m 644 -- "$src/bridge/BUILD.bazel" "$src/bridge/bridge-exports.map" \
    "$src/bridge/track_mediapipe_tasks_bridge.cc" "$src/include/track_mediapipe_bridge.h" "$pkg/"
  (
    cd -- "$mp"
    CC="$cc" CXX="$cxx" "$bazel" build -c opt --noenable_bzlmod --jobs="$jobs" \
      --repo_env=CC="$cc" --repo_env=CXX="$cxx" \
      --repo_env=HERMETIC_PYTHON_VERSION=3.12 --repo_env=TF_PYTHON_VERSION=3.12 \
      --override_repository="linux_opencv=$opencv" \
      --linkopt="-L$cv_sdk/lib" --linkopt="-Wl,-rpath-link,$cv_sdk/lib" \
      --cxxopt=-std=c++20 --host_cxxopt=-std=c++20 \
      --copt=-DMESA_EGL_NO_X11_HEADERS --copt=-DEGL_NO_X11 \
      --define=xnn_enable_avxvnniint8=false \
      --define=MEDIAPIPE_DISABLE_GPU=0 \
      --define=MEDIAPIPE_FORCE_CPU_INFERENCE=false \
      "$@" //track_obs_tasks_bridge:libtrack_mediapipe.so
  )
}

model=${TRACK_POSE_MODEL:-$build/pose_landmarker_lite.task}
check_model() {
  python3 - "$1" <<'PY'
import sys, zipfile
with zipfile.ZipFile(sys.argv[1]) as bundle:
    for name in ("pose_detector.tflite", "pose_landmarks_detector.tflite"):
        if bundle.read(name)[4:8] != b"TFL3":
            sys.exit("Invalid model in task bundle: " + name)
PY
}
if [[ ! -s "$model" && -z "${TRACK_POSE_MODEL:-}" ]]; then
  tmp=$(mktemp -- "$build/model.XXXXXXXX")
  trap 'rm -f -- "$tmp"' EXIT
  curl -fL --retry 3 https://storage.googleapis.com/mediapipe-models/pose_landmarker/pose_landmarker_lite/float16/1/pose_landmarker_lite.task -o "$tmp"
  check_model "$tmp"
  mv -- "$tmp" "$model"
  trap - EXIT
else
  check_model "$model"
fi
model=$(realpath -- "$model")

if [[ $reuse_bridge == false ]]; then
  bash "$src/scripts/linux/build-opencv.sh"
  mkdir -p -- "$(dirname -- "$mp")" "$build/bridge"
  # Different copies of the plugin can share the same MediaPipe checkout.
  exec 8>"${mp%/}.track-obs.lock"
  flock -x 8
  build_bridge "$@"
  install -m 755 -- "$mp/bazel-bin/track_obs_tasks_bridge/libtrack_mediapipe.so" "$bridge.tmp"
  patchelf --set-rpath '$ORIGIN/opencv' "$bridge.tmp"
  mv -f -- "$bridge.tmp" "$bridge"
  bridge_signature > "$stamp.tmp"
  mv -f -- "$stamp.tmp" "$stamp"
  exec 8>&-
fi
if [[ ! -f "$bridge" || ! -s "$bridge" ]]; then
  printf 'Missing or empty Tasks bridge: %s\n' "$bridge" >&2
  exit 1
fi
LC_ALL=C python3 - "$bridge" <<'PY'
import subprocess
import sys

required = {"track_mp_" + name for name in (
    "api_version", "create", "destroy", "submit_rgba", "latest_result", "last_error"
)}
# libstdc++ can emit these three out-of-line std::string methods as weak functions.
weak_string_methods = {
    "_ZNKSt7__cxx1112basic_stringIcSt11char_traitsIcESaIcEE6substrEmm",
    "_ZNSt7__cxx1112basic_stringIcSt11char_traitsIcESaIcEE4swapERS4_",
    "_ZNSt7__cxx1112basic_stringIcSt11char_traitsIcESaIcEEaSEOS4_",
}
table = subprocess.check_output(["readelf", "--dyn-syms", "--wide", sys.argv[1]], text=True)
found, unexpected, weak_methods = set(), [], set()
for row in table.splitlines():
    fields = row.split()
    if len(fields) < 8 or not fields[0].endswith(":") or not fields[0][:-1].isdigit():
        continue
    kind, binding, visibility, section, name = fields[3:8]
    if section == "UND" or binding == "LOCAL" or visibility in {"HIDDEN", "INTERNAL"}:
        continue
    if name in required and kind == "FUNC" and binding == "GLOBAL" and visibility in {"DEFAULT", "PROTECTED"}:
        found.add(name)
    elif name in weak_string_methods and (kind, binding, visibility) == ("FUNC", "WEAK", "DEFAULT"):
        weak_methods.add(name)
    else:
        unexpected.append(f"{kind} {binding} {visibility} {name}")

for name in sorted(required - found):
    print(f"Missing public C function: {name}", file=sys.stderr)
for symbol in unexpected:
    print(f"Unexpected public symbol: {symbol}", file=sys.stderr)
if found != required or unexpected:
    sys.exit(1)
print(f"Bridge exports OK: {len(found)} C API functions, {len(weak_methods)} weak std::string helpers.")
PY

sdk_args=()
if [[ -n "${libobs_DIR:-}" ]]; then
  sdk_args+=("-Dlibobs_DIR=$libobs_DIR")
fi
cmake -S "$src" -B "$build" -G Ninja -DCMAKE_BUILD_TYPE=RelWithDebInfo \
  "${sdk_args[@]}" \
  -DTRACK_BUILD_PLUGIN=ON -DTRACK_ENABLE_DOCK=ON -DTRACK_BUILD_TESTS=ON \
  -DTRACK_LINUX_PORTABLE=ON -DTRACK_PRIVATE_OPENCV_DIR:PATH="$cv_runtime" \
  -DTRACK_MEDIAPIPE_BRIDGE_LIBRARY:FILEPATH="$bridge" -DTRACK_POSE_MODEL:FILEPATH="$model"
cmake --build "$build" --parallel "$jobs"
env -u TRACK_MEDIAPIPE_BRIDGE ctest --test-dir "$build" --output-on-failure
next=$(mktemp -d -- "$build/.stage.XXXXXXXX")
stage="$next/new"
mkdir -- "$stage"
cleanup_stage() {
  if [[ ( -e "$next/previous" || -L "$next/previous" ) && ! -e "$build/stage" && ! -L "$build/stage" ]]; then
    mv -T -- "$next/previous" "$build/stage" || return 1
  fi
  rm -rf -- "$next"
}
trap cleanup_stage EXIT
CMAKE_INSTALL_MODE=COPY cmake --install "$build" --prefix "$stage"
python3 "$src/scripts/linux/package-archive.py" --check --stage "$stage"
bundle="$stage/obs-track-filter"
env -u TRACK_MEDIAPIPE_BRIDGE "$build/bridge-frame-check" \
  "$bundle/bin/64bit/obs-track-filter-runtime/libtrack_mediapipe.so" \
  "$bundle/data/mediapipe/pose_landmarker_lite.task"
if [[ ${TRACK_CHECK_GPU:-0} == 1 ]]; then
  env -u TRACK_MEDIAPIPE_BRIDGE "$build/bridge-frame-check" \
    "$bundle/bin/64bit/obs-track-filter-runtime/libtrack_mediapipe.so" \
    "$bundle/data/mediapipe/pose_landmarker_lite.task" --gpu
fi
if [[ -e "$build/stage" || -L "$build/stage" ]]; then
  mv -T -- "$build/stage" "$next/previous"
fi
mv -T -- "$stage" "$build/stage"
printf 'Stage ready: %s\n' "$build/stage"
printf 'Package: python3 scripts/linux/package-archive.py --stage %q\n' "$build/stage"
