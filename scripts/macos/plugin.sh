#!/bin/bash
# Called by Install.command and Uninstall.command. Works with macOS /bin/bash 3.2.
set -euo pipefail

plugin_name=obs-track-filter.plugin
plugin_id=org.obs-tracking-person.obs-track-filter
model_sha=59929e1d1ee95287735ddd833b19cf4ac46d29bc7afddbbf6753c459690d574a
contents_files=(
  "Info.plist" "MacOS/obs-track-filter" "_CodeSignature/CodeResources"
  "Frameworks/libtrack_mediapipe.dylib" "Frameworks/libopencv_world.410.dylib"
  "Resources/mediapipe/pose_landmarker_lite.task" "Resources/effects/track_crop.effect"
  "Resources/locale/en-US.ini" "Resources/locale/ru-RU.ini"
  "Resources/licenses/OpenCV.txt" "Resources/licenses/MediaPipe.txt"
  "Resources/licenses/OBS.txt" "Resources/licenses/SIMDe.txt" "Resources/licenses/zlib.txt"
)

fail() { echo "ERROR: $*" >&2; exit 1; }

check_platform() {
  [[ $(uname -s) == Darwin ]] || fail 'Run this command on macOS.'
  local ver
  ver=$(sw_vers -productVersion)
  [[ ${ver%%.*} -ge 13 ]] || fail 'This package requires macOS 13 or later.'
  if pgrep -x OBS >/dev/null 2>&1 || pgrep -x obs >/dev/null 2>&1; then
    fail 'Quit OBS Studio (Command-Q) and try again.'
  fi
}

check_existing() {
  local target=$1 plist id
  [[ ! -L "$target" ]] || fail "Symbolic link at $target"
  if [[ -e "$target" ]]; then
    plist="$target/Contents/Info.plist"
    [[ -d "$target" && -f "$plist" && ! -L "$plist" ]] || fail "Unrecognized plugin at $target"
    id=$(plutil -extract CFBundleIdentifier raw -o - "$plist") || fail "Cannot read $plist"
    [[ "$id" == "$plugin_id" || "$id" == com.example.obs-track-filter ]] || fail "Another bundle occupies $target"
  fi
}

hash_file() { shasum -a 256 < "$1" | awk '{print $1}'; }

install_plugin() (
  local parent=$1 archive=$2 arch=$3 work target entry file expected bin
  [[ -f "$archive" && -f "$archive.sha256" ]] || fail "Missing package for $arch: $archive"
  expected=$(cat "$archive.sha256")
  [[ "$expected" =~ ^[[:xdigit:]]{64}$ && "$(hash_file "$archive")" == "$expected" ]] || fail 'Package SHA-256 mismatch.'
  target="$parent/$plugin_name"
  mkdir -p "$parent"
  check_existing "$target"
  work=$(mktemp -d "$parent/.obs-track-install.XXXXXXXX")
  # shellcheck disable=SC2329 # Invoked by the EXIT trap.
  cleanup() {
    local rc=$?
    if [[ -e "$work/previous" ]]; then
      if [[ ! -e "$target" && ! -L "$target" ]]; then
        mv "$work/previous" "$target" || { echo "Previous bundle saved in $work/previous" >&2; exit 1; }
      fi
    fi
    rm -rf "$work"
    return "$rc"
  }
  trap cleanup EXIT
  trap 'exit 1' HUP INT TERM
  for entry in "${contents_files[@]}"; do printf '%s/Contents/%s\n' "$plugin_name" "$entry"; done | LC_ALL=C sort > "$work/expected"
  unzip -Z1 "$archive" | LC_ALL=C sort > "$work/entries"
  cmp -s "$work/expected" "$work/entries" || fail 'Unexpected or missing ZIP entries.'
  # Extract only named files into fresh regular files, preserving binary signatures.
  for entry in "${contents_files[@]}"; do
    file="$work/$plugin_name/Contents/$entry"
    mkdir -p "$(dirname "$file")"
    unzip -p "$archive" "$plugin_name/Contents/$entry" > "$file" || fail "Cannot unpack $entry"
    [[ -s "$file" ]] || fail "Empty file: $entry"
    chmod 644 "$file"
  done
  local base="$work/$plugin_name/Contents"
  for bin in "$base/MacOS/obs-track-filter" "$base/Frameworks/"*.dylib; do
    chmod 755 "$bin"
    [[ $(file -b "$bin") == *"$arch"* ]] || fail "Expected Mach-O for $arch: $bin"
  done
  [[ $(hash_file "$base/Resources/mediapipe/pose_landmarker_lite.task") == "$model_sha" ]] || fail 'Incorrect Pose Landmarker model.'
  [[ $(plutil -extract CFBundleIdentifier raw -o - "$base/Info.plist") == "$plugin_id" ]] || fail 'Incorrect bundle ID.'
  codesign --verify --deep --strict "$work/$plugin_name"
  check_existing "$target"
  if [[ -e "$target" ]]; then mv "$target" "$work/previous"; fi
  mv "$work/$plugin_name" "$target"
  echo "Installed: $target"
)

uninstall_plugin() {
  local target="$1/$plugin_name"
  check_existing "$target"
  if [[ -d "$target" ]]; then
    rm -rf "$target"
    echo "Removed: $target"
  else
    echo "Already absent: $target"
  fi
}

with_install_lock() (
  local parent=$1 action=$2 lockdir
  shift 2
  mkdir -p "$parent"
  lockdir="$parent/.obs-track-filter-install.lock"
  mkdir "$lockdir" 2>/dev/null || fail "An installation is active. Check $lockdir if a previous command was interrupted."
  trap 'rmdir "$lockdir"' EXIT
  trap 'exit 1' HUP INT TERM
  "$action" "$parent" "$@"
)

plugin_command() {
  local action=$1 folder=$2 arch parent payload
  check_platform
  arch=$(uname -m)
  case "$arch" in arm64|x86_64) ;; *) fail "Unsupported architecture: $arch";; esac
  parent="$HOME/Library/Application Support/obs-studio/plugins"
  if [[ "$action" == uninstall ]]; then
    if [[ ! -d "$parent" ]]; then echo "Already absent: $parent/$plugin_name"; return; fi
    with_install_lock "$parent" uninstall_plugin
    return
  fi
  payload="$folder/obs-track-filter-$arch.zip"
  if [[ ! -f "$payload" && -f "$folder/CMakeLists.txt" ]]; then
    payload="$folder/stage/$arch/obs-track-filter-$arch.zip"
  fi
  with_install_lock "$parent" install_plugin "$payload" "$arch"
}
