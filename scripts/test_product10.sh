#!/usr/bin/env bash
# Run local checks. For an isolated Xcode build instead, use verify_ios10.sh.
set -euo pipefail
cd "$(dirname "$0")/.."
python3 -B scripts/test_ios10.py
python3 -B scripts/test_coverage10.py
coverage=()
if [[ -n "${VISION_SITE:-}" ]]; then
    coverage+=(--site "$VISION_SITE")
fi
python3 -B scripts/check_coverage10.py ${coverage[@]+"${coverage[@]}"}
if [[ -n "${MAPS08_ZIP:-}" ]]; then
    bash scripts/test_maps07_compat.sh "$MAPS08_ZIP"
elif [[ -n "${MAPS07_ZIP:-}" ]]; then
    bash scripts/test_maps07_compat.sh "$MAPS07_ZIP"
else
    echo "External Maps QA captures skipped. Supply MAPS08_ZIP to include ETA and traffic replay."
fi
bash scripts/test_product09.sh
