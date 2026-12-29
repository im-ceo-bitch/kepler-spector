#!/usr/bin/env bash
# Tests use bundled regional data and local coordinates only.
set -euo pipefail
cd "$(dirname "$0")/.."
python3 -B scripts/build_motorcar_policy.py
python3 -B scripts/export_drive_samples.py
bash scripts/test_motorcar_policy.sh
PROFILE=car bash scripts/test_city_routes.sh
bash scripts/test_maneuvers.sh
bash scripts/test_progress.sh
bash scripts/test_drive_session.sh
if [[ -n "${INDEX_ROOT:-}" ]]; then
    bash scripts/test_drive_session.sh "$INDEX_ROOT" "$INDEX_ROOT/../SpectorRouting"
fi
PROFILE=regional bash scripts/test_product05.sh
