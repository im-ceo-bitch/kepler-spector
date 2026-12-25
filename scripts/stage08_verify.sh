#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")/.."

bash scripts/preflight_macos.sh
bash scripts/test_core.sh
bash scripts/test_ios.sh
python3 scripts/verify_passenger_origin.py "$@"
