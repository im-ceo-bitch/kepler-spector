#!/usr/bin/env bash
# Add offline map checks before the previous local product suites.
set -euo pipefail
cd "$(dirname "$0")/.."
bash scripts/test_pack_archive.sh
bash scripts/test_pack_client.sh
if [[ -n "${VISION_SITE:-}" ]]; then
    bash scripts/test_offline_regions.sh "$VISION_SITE"
else
    bash scripts/test_offline_regions.sh
fi
bash scripts/test_product08.sh
