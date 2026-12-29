#!/usr/bin/env bash
set -eu
cd "$(dirname "$0")/.."
work="$(mktemp -d)"
trap 'rm -rf "$work"' EXIT
compiler="${SWIFTC:-swiftc}"
# Apple SDKs import SQLite3 directly. Linux CI can supply an explicit module map.
flags=(-swift-version 5 -O -whole-module-optimization -D DEBUG)
if [[ "$(uname -s)" == Linux ]]; then
  printf '#include <openssl/sha.h>\n' > "$work/sha.h"
  flags+=(-use-ld=lld -import-objc-header "$work/sha.h" -lcrypto)
  if [[ -n "${SWIFT_SQLITE_FLAGS:-}" ]]; then
    read -r -a sqlite_flags <<< "$SWIFT_SQLITE_FLAGS"
    flags+=("${sqlite_flags[@]}")
  fi
fi
"$compiler" "${flags[@]}" -j 1 -parse-as-library -module-cache-path "$work/modules" \
  Spector/Core/Models.swift Spector/Core/BookingReview.swift Spector/Core/TripPresentation.swift Spector/Core/PassengerLocalArchive.swift \
  Spector/Core/HomeCatalog.swift Spector/Core/TripPlan.swift Spector/Core/JourneyEstimate.swift \
  Spector/Core/RideService.swift Spector/Core/ActiveRide.swift Spector/Core/RideSync.swift Spector/Core/VehicleMotion.swift \
  Shared/RideActivityAttributes.swift Spector/Core/RideActivityPolicy.swift \
  Spector/Core/{PassengerClient,SpectorMapRelease,MobileMapService,MobileRideService,PinSelection}.swift \
  Spector/Core/AtlasCatalog.swift Spector/Core/AtlasIndex.swift Spector/Core/AtlasAddress.swift Spector/Core/AtlasCards.swift \
  Spector/Core/AtlasMotorcarPolicy.swift Spector/Core/{AtlasTraffic,SpectorTrafficOverlay}.swift Spector/Core/AtlasRouting.swift Spector/Core/AtlasJourney.swift Spector/Core/AtlasTrafficStore.swift scripts/AtlasTrafficChecks.swift scripts/Maps08TrafficReplay.swift -lsqlite3 -o "$work/atlas"
python3 -B - "$work" <<'PYEX'
import hashlib, json, os, re, sys, zipfile
from pathlib import Path
examples = re.findall(r'\x60\x60\x60json\n(.*?)\n\x60\x60\x60', Path("docs/PRODUCT_08.md").read_text(), re.S)
assert len(examples) == 2
for name, example in zip(["report","arrival"], examples):
    (Path(sys.argv[1])/(name+".json")).write_text(json.dumps(json.loads(example)))
archive = os.environ.get("MAPS08_ZIP")
if archive:
    folder = Path(sys.argv[1])
    with zipfile.ZipFile(archive) as bundle:
        def read(kind, name):
            key = f"maps/vision-08/qa/{kind}/{region}/{name}.json"
            info = bundle.getinfo(key)
            if info.file_size > 2_000_000 or bundle.namelist().count(key) != 1:
                raise ValueError(key)
            raw = bundle.read(info)
            (folder / f"{region}-{name}.json").write_bytes(raw)
            return raw
        for region in ("sa-riyadh-ruh", "uz-tashkent"):
            for case in ("base", "empty", "speeds", "opposite", "closed", "combined", "expired", "sealed"):
                digest = None
                if case not in ("base", "expired"):
                    digest = hashlib.sha256(read("reports", case)).hexdigest()
                if case == "sealed":
                    continue
                for priority in ("time", "distance"):
                    scene = json.loads(read("scenes", case+"-"+priority))
                    if not (scene["synthetic"] is True and scene["region"] == region and
                            scene["case"] == case and scene["priority"] == priority and
                            scene.get("response_sha256") == digest):
                        raise ValueError(f"Scene mismatch in {region}/{case}/{priority}")
    (folder / "maps08").touch()
PYEX
"$work/atlas" "${1:-Spector/Resources/SpectorAtlas}" "${2:-Spector/Resources/SpectorRouting}" "$work"
