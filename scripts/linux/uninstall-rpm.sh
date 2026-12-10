#!/usr/bin/env bash
set -euo pipefail
if (( EUID != 0 )); then exec sudo dnf --setopt=clean_requirements_on_remove=False remove obs-track-filter; fi
exec dnf --setopt=clean_requirements_on_remove=False remove obs-track-filter
