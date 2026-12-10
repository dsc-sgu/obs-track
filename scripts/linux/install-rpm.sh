#!/usr/bin/env bash
set -euo pipefail
dir=$(cd -- "$(dirname -- "$0")" && pwd -P)
if (( $# == 0 )); then
  shopt -s nullglob
  set -- "$dir"/../obs-track-filter-*.rpm
fi
if (( $# != 1 )) || [[ ! -f $1 ]]; then
  echo 'Pass the path to one obs-track-filter RPM, or extract the entire release.' >&2
  exit 2
fi
pkg=$(realpath -e -- "$1")
[[ $(rpm -qp --qf '%{NAME}' "$pkg") == obs-track-filter ]] || { echo 'Unexpected RPM name.' >&2; exit 2; }
if (( EUID != 0 )); then exec sudo dnf install "$pkg"; fi
exec dnf install "$pkg"
