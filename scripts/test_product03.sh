#!/usr/bin/env bash
# Works offline with the packaged atlas. On Darwin, Product 01 also runs Xcode.
set -euo pipefail
cd "$(dirname "$0")/.."
set --
if [[ -n "${BACKEND_ROOT:-}" ]]; then set -- "$@" --backend "$BACKEND_ROOT"; fi
if [[ -n "${INDEX_ROOT:-}" ]]; then set -- "$@" --index-root "$INDEX_ROOT"; fi
python3 -B scripts/build_place_links.py
python3 -B scripts/check_card_scenes.py "$@"
bash scripts/test_contacts.sh
set -- Spector/Resources/SpectorAtlas
if [[ -n "${INDEX_ROOT:-}" ]]; then
    bash scripts/test_contacts.sh "$INDEX_ROOT"
    bash scripts/test_atlas_journey.sh "$INDEX_ROOT" "$INDEX_ROOT/../SpectorRouting"
    set -- "$@" "$INDEX_ROOT"
fi
bash scripts/test_cards.sh "$@"
bash scripts/test_product02.sh
