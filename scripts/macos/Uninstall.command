#!/bin/bash
set -euo pipefail
root=$(cd "$(dirname "$0")/../.." && pwd -P)
source "$root/scripts/macos/plugin.sh"
plugin_command uninstall "$root"
