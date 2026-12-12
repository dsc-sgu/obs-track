#!/bin/bash
set -euo pipefail
root=$(cd "$(dirname "$0")/../.." && pwd -P)
source "$root/scripts/plugin.sh"
plugin_command install "$root"
