#!/usr/bin/env bash
# No live API calls. The optional Debug contract is exercised with synthetic packets.
set -euo pipefail
cd "$(dirname "$0")/.."
python3 -B scripts/build_road_labels.py
bash scripts/test_intercity.sh
if [[ -n "${INDEX_ROOT:-}" ]]; then
    bash scripts/test_intercity.sh "$INDEX_ROOT" "$INDEX_ROOT/../SpectorRouting"
fi
bash scripts/test_city_routes.sh
bash scripts/test_passenger_roads.sh
bash scripts/test_product04.sh
