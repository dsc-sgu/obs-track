#!/usr/bin/env bash
# Bazel and Ninja do incremental builds. The default also covers shared ABI changes.
set -euo pipefail
scripts=$(cd -- "$(dirname -- "$0")" && pwd -P)
case ${1:-} in
  "")            exec bash "$scripts/build.sh" ;;
  --plugin-only) exec bash "$scripts/build.sh" "$@" ;;
  *)             echo 'Usage: scripts/linux/rebuild.sh [--plugin-only]' >&2; exit 2 ;;
esac
