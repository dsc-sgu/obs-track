#!/usr/bin/env bash
# Install the release using its declared runtime dependencies, including OpenCV.
set -euo pipefail
dir=$(cd -- "$(dirname -- "$0")" && pwd -P)
if (( $# == 0 )); then
  shopt -s nullglob
  set -- "$dir"/../obs-track-filter_*.deb
fi
if (( $# != 1 )) || [[ ! -f "$1" ]]; then
  echo 'Expected one obs-track-filter_*.deb in the release root, or pass its path.' >&2
  exit 2
fi
deb=$(realpath -e -- "$1")
if [[ $(dpkg-deb -f "$deb" Package) != obs-track-filter ]]; then
  echo "Expected an obs-track-filter package: $deb" >&2
  exit 2
fi
privilege=()
if (( EUID != 0 )); then privilege=(sudo); fi
"${privilege[@]}" apt-get --reinstall install "$deb"
