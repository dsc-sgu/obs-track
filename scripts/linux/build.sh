#!/usr/bin/env bash
set -euo pipefail

src=$(cd -- "$(dirname -- "$0")/../.." && pwd -P)
work=${TRACK_WORK_DIR:-$HOME/build/obs-tracking-person-0.7.0}
mp=${TRACK_MEDIAPIPE_ROOT:-$work/mediapipe-v0.10.35}
build="$src/build/linux"
jobs=${TRACK_JOBS:-1}
if command -v clang-18 >/dev/null && command -v clang++-18 >/dev/null; then
  cc=${CC:-clang-18}
  cxx=${CXX:-clang++-18}
else
  cc=${CC:-clang}
  cxx=${CXX:-clang++}
fi
# Fedora's libobs.pc can report /usr/lib even when OBS scans /usr/lib64.
. /etc/os-release
if [[ $ID == fedora ]]; then
  libdir=$(rpm --eval '%{_libdir}')
elif command -v dpkg-architecture >/dev/null; then
  libdir="/usr/lib/$(dpkg-architecture -qDEB_HOST_MULTIARCH)"
else
  libdir=$(pkg-config --variable=libdir libobs)
fi
[[ $libdir == /usr/lib || $libdir == /usr/lib/* || $libdir == /usr/lib64 ]] || {
  echo "Expected a native system OBS SDK, found libdir '$libdir'." >&2; exit 1;
}
librel=${libdir#/usr/}
mkdir -p -- "$work" "$build"
mp=$(realpath -m -- "$mp")
exec 9>"$build/.build.lock"
flock -x 9
[[ $jobs =~ ^[1-9][0-9]*$ ]] || { echo 'TRACK_JOBS must be positive' >&2; exit 2; }
cmake --version
opencv_version=$(pkg-config --modversion opencv4)
printf 'Building with OpenCV %s\n' "$opencv_version"
bridge="$build/bridge/libtrack_mediapipe.so"
stamp="$build/bridge/inputs.sha256"
bridge_inputs=(bridge/BUILD.bazel bridge/bridge-exports.map bridge/opencv_linux.BUILD
               bridge/track_mediapipe_tasks_bridge.cc include/track_mediapipe_bridge.h)
bridge_signature() {
  (cd -- "$src"; sha256sum -- "${bridge_inputs[@]}")
  printf '%s\n' "$opencv_version" "$libdir" "$mp"
  sha256sum -- "$bridge"
}
reuse_bridge=false
if [[ ${1:-} == --reuse-bridge || ${1:-} == --plugin-only ]]; then
  if (( $# != 1 )); then
    echo 'The plugin-only build takes no extra Bazel options' >&2
    exit 2
  fi
  reuse_bridge=true
  if [[ ! -s "$bridge" || ! -f "$stamp" ]] || ! bridge_signature | cmp -s -- "$stamp" -; then
    # The explicit recovery option also accepts the Bazel output of earlier kits.
    previous="$mp/bazel-bin/track_obs_tasks_bridge/libtrack_mediapipe.so"
    if [[ $1 == --reuse-bridge && -s "$previous" ]]; then
      bridge=$(realpath -e -- "$previous")
    else
      echo 'Bridge cache missing or changed. Run bash scripts/linux/rebuild.sh to refresh it.' >&2
      exit 1
    fi
  fi
fi

build_bridge() {
  local bazel bazel_arch tmp opencv include cv_config pkg
  cc=$(command -v -- "$cc")
  cxx=$(command -v -- "$cxx")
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

  # Expose Ubuntu's split OpenCV headers without editing MediaPipe's WORKSPACE.
  opencv="$build/opencv-repo"
  mkdir -p "$opencv"
  printf 'workspace(name = "linux_opencv")\n' > "$opencv/WORKSPACE"
  include=$(pkg-config --variable=includedir opencv4)
  if [[ ! -f "$include/opencv2/core.hpp" ]]; then include="$include/opencv4"; fi
  [[ -f "$include/opencv2/core.hpp" ]] || { echo "Missing OpenCV headers: $include" >&2; return 1; }
  ln -sfn -- "$include" "$opencv/headers"
  # Debian splits generated OpenCV headers into its multiarch include tree.
  cv_config="/usr/include/$(gcc -dumpmachine)"
  if [[ -d "$cv_config/opencv4/opencv2" ]]; then
    ln -sfn -- "$cv_config" "$opencv/multiarch"
  else
    ln -sfn -- "$(dirname -- "$include")" "$opencv/multiarch"
  fi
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
  mkdir -p -- "$(dirname -- "$mp")" "$build/bridge"
  # Different copies of the plugin can share the same MediaPipe checkout.
  exec 8>"${mp%/}.track-obs.lock"
  flock -x 8
  build_bridge "$@"
  install -C -m 755 -- "$mp/bazel-bin/track_obs_tasks_bridge/libtrack_mediapipe.so" "$bridge"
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
elif [[ -z "${CMAKE_PREFIX_PATH:-}" ]]; then
  if obs_config=$(dpkg-query -L libobs-dev 2>/dev/null | awk '/\/(libobsConfig|libobs-config)\.cmake$/ {print}'); then
    if [[ -f "$obs_config" ]]; then sdk_args+=("-Dlibobs_DIR=$(dirname -- "$obs_config")"); fi
  fi
fi
cmake -S "$src" -B "$build" -G Ninja -DCMAKE_BUILD_TYPE=RelWithDebInfo \
  "${sdk_args[@]}" \
  -DTRACK_BUILD_PLUGIN=ON -DTRACK_ENABLE_DOCK=ON -DTRACK_BUILD_TESTS=ON \
  -DCMAKE_INSTALL_PREFIX=/usr -DCMAKE_INSTALL_LIBDIR:STRING="$librel" \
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
CMAKE_INSTALL_MODE=COPY DESTDIR="$stage" cmake --install "$build"
python3 "$src/scripts/linux/package.py" --record-opencv --stage "$stage"
env -u TRACK_MEDIAPIPE_BRIDGE "$build/bridge-frame-check" \
  "$stage$libdir/obs-plugins/obs-track-filter-runtime/libtrack_mediapipe.so" \
  "$stage/usr/share/obs/obs-plugins/obs-track-filter/mediapipe/pose_landmarker_lite.task"
if [[ ${TRACK_CHECK_GPU:-0} == 1 ]]; then
  env -u TRACK_MEDIAPIPE_BRIDGE "$build/bridge-frame-check" \
    "$stage$libdir/obs-plugins/obs-track-filter-runtime/libtrack_mediapipe.so" \
    "$stage/usr/share/obs/obs-plugins/obs-track-filter/mediapipe/pose_landmarker_lite.task" --gpu
fi
if [[ -e "$build/stage" || -L "$build/stage" ]]; then
  mv -T -- "$build/stage" "$next/previous"
fi
mv -T -- "$stage" "$build/stage"
printf 'Ready to install: %s\n' "$build/stage"
