#!/bin/bash
set -euo pipefail
root=$(cd "$(dirname "$0")/../.." && pwd -P)
exec /bin/bash "$root/scripts/macos/developer.sh" check_gpu "$@"
