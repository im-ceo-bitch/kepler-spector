#!/usr/bin/env bash
# Read-only input packs. Host checks use temporary files outside the app.
set -euo pipefail
cd "$(dirname "$0")/.."
set --
if [[ -n "${BACKEND_ROOT:-}" ]]; then set -- "$@" --backend "$BACKEND_ROOT"; fi
if [[ -n "${INDEX_ROOT:-}" ]]; then set -- "$@" --index-root "$INDEX_ROOT"; fi
python3 -B scripts/check_discovery_scenes.py "$@"
set -- Spector/Resources/SpectorAtlas
if [[ -n "${INDEX_ROOT:-}" ]]; then set -- "$@" "$INDEX_ROOT"; fi
for suite in spelling discovery favorites passenger_discovery; do
    bash "scripts/test_${suite}.sh" "$@"
done
bash scripts/test_product03.sh
