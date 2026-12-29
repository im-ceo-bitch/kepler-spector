#!/usr/bin/env bash
# Run without network calls on Linux. On macOS test_product01 also runs the Xcode suites.
set -euo pipefail
cd "$(dirname "$0")/.."
set --
if [[ -n "${BACKEND_ROOT:-}" ]]; then set -- "$@" --backend "$BACKEND_ROOT"; fi
if [[ -n "${INDEX_ROOT:-}" ]]; then set -- "$@" --index-root "$INDEX_ROOT"; fi
python3 -B scripts/check_address_scenes.py "$@"
bash scripts/test_addresses.sh
if [[ -n "${INDEX_ROOT:-}" ]]; then bash scripts/test_addresses.sh "$INDEX_ROOT"; fi
bash scripts/test_product01.sh
