#!/bin/bash
set -euo pipefail
script_dir=$(cd "$(dirname "$0")" && pwd -P)
root=$(dirname "$script_dir")
if [[ ${script_dir##*/} == macos ]]; then
  root=$(dirname "$root")
fi
source "$script_dir/plugin.sh"
plugin_command uninstall "$root"