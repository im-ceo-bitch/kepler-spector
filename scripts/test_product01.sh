#!/usr/bin/env bash
# Local, read-only verification. No device signing, uploads, or backend writes.
set -euo pipefail
cd "$(dirname "$0")/.."
python3 -B scripts/validate_project.py
python3 -B scripts/verify_map_language.py
python3 -B scripts/measure_product01.py --display Spector/Resources/SpectorVision/display.json
if [[ -n "${BACKEND_ROOT:-}" ]]; then
    for check in mobile_contract local_profile release_readiness; do
        python3 -B "scripts/validate_$check.py" "$BACKEND_ROOT"
    done
fi
bash scripts/test_core.sh
if [[ -n "${VISION_SITE:-}" ]]; then
    python3 -B scripts/measure_product01.py --site "$VISION_SITE"
    bash scripts/test_atlas.sh Spector/Resources/SpectorAtlas "$VISION_SITE" "${VISION_BASE:?Set VISION_BASE including trailing slash}"
else
    bash scripts/test_atlas.sh
fi
bash scripts/test_atlas_routing.sh
bash scripts/test_atlas_journey.sh
bash scripts/test_navigation.sh
if [[ "$(uname -s)" == Darwin ]]; then
    xcodebuild build -project Spector.xcodeproj -scheme Spector -configuration Release \
        -destination 'generic/platform=iOS' CODE_SIGNING_ALLOWED=NO
    bash scripts/test_ios.sh
else
    echo "Host checks only. The Apple SDK, simulator and device remain unverified."
fi
