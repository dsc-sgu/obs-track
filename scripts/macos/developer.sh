#!/bin/bash
# Use the same Python when a developer command starts from Terminal or Finder.
set -euo pipefail
script_dir=$(cd "$(dirname "$0")" && pwd -P)
case "$(uname -m)" in
  arm64) brew_bin=/opt/homebrew/bin ;;
  *)     brew_bin=/usr/local/bin ;;
esac
export PATH="$PATH:$brew_bin"
if command -v python3.12 >/dev/null 2>&1; then
  python_bin=$(command -v python3.12)
else
  python_bin=$(command -v python3 || true)
fi
if [[ -z "$python_bin" ]] || ! "$python_bin" -c 'import sys; sys.exit(sys.version_info < (3,12))'; then
  echo 'Install Python 3.12 with brew install python@3.12 and run this command again.' >&2
  exit 1
fi
exec "$python_bin" -B "$script_dir/$1.py" "${@:2}"
