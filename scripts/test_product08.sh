#!/usr/bin/env bash
# All observations, disruptions and taxi decisions for product 08 are local fixtures.
set -euo pipefail
cd "$(dirname "$0")/.."
for component in traffic_overlay traffic drive_eta taxi_eta; do
    bash "scripts/test_${component}.sh"
done
bash scripts/test_product07.sh
