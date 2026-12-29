#!/usr/bin/env bash
# Local verification only. Production settings are built unsigned.
# Run from any directory. Xcode may fetch the exact MapLibre dependency.
set -euo pipefail
script_dir="$(cd "$(dirname "$0")" && pwd -P)"
exec python3 -E -B "$script_dir/check_ios10.py" --verify "$@"
