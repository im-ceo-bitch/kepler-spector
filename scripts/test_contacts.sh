#!/usr/bin/env bash
# No browsing, calls, downloads, clipboard or network access.
set -euo pipefail
cd "$(dirname "$0")/.."
work="$(mktemp -d)"
trap 'rm -rf "$work"' EXIT
flags=(-swift-version 5 -parse-as-library)
if [[ "$(uname -s)" == Linux ]]; then flags+=(-use-ld=lld); fi
python3 -B - "${1:-Spector/Resources/SpectorAtlas}" "$work/listings.json" <<'PY'
import json
from pathlib import Path
import sqlite3, sys
from contextlib import closing
root = Path(sys.argv[1]).resolve()
samples = {}
for name in ["sa-riyadh-ruh", "uz-tashkent"]:
    url = (root / name / "map.mbtiles").as_uri() + "?mode=ro&immutable=1"
    with closing(sqlite3.connect(url, uri=True)) as db:
        rows = db.execute("SELECT phone,website,hours FROM cards WHERE phone IS NOT NULL OR website IS NOT NULL OR hours IS NOT NULL ORDER BY id")
        samples[name] = rows.fetchall()
Path(sys.argv[2]).write_text(json.dumps(samples))
PY
"${SWIFTC:-swiftc}" "${flags[@]}" -module-cache-path "$work/modules" \
    Spector/Core/AtlasContact.swift scripts/AtlasContactChecks.swift -o "$work/contacts"
"$work/contacts" "$work/listings.json"
