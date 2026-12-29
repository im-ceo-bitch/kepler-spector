#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")/.."
work="$(mktemp -d)"
trap 'rm -rf "$work"' EXIT
compiler="${SWIFTC:-swiftc}"
printf '#include "%s/Spector/Features/SpectorRoadUnpack.h"\n' "$PWD" > "$work/headers.h"
flags=(-swift-version 5 -O -whole-module-optimization -D SPECTOR_COMPACT_ASSETS -lz -import-objc-header "$work/headers.h")
if [[ "$(uname -s)" == Linux ]]; then
  printf '#define OPENSSL_SUPPRESS_DEPRECATED\n#include <openssl/sha.h>\n' >> "$work/headers.h"
  flags+=(-use-ld=lld -lcrypto)
fi
"$compiler" "${flags[@]}" -j 1 -parse-as-library -module-cache-path "$work/modules" \
  Spector/Core/Models.swift Spector/Core/BookingReview.swift Spector/Core/TripPresentation.swift Spector/Core/PassengerLocalArchive.swift \
  Spector/Core/HomeCatalog.swift Spector/Core/TripPlan.swift Spector/Core/JourneyEstimate.swift \
  Spector/Core/RideService.swift Spector/Core/ActiveRide.swift Spector/Core/RideSync.swift Spector/Core/VehicleMotion.swift \
  Shared/RideActivityAttributes.swift Spector/Core/RideActivityPolicy.swift \
  Spector/Core/{PassengerClient,SpectorMapRelease,MobileMapService,MobileRideService,PinSelection}.swift \
  Spector/Core/{AtlasCatalog,AtlasPackArchive,AtlasBundledCity}.swift Spector/Core/AtlasMotorcarPolicy.swift Spector/Core/{AtlasTraffic,SpectorTrafficOverlay}.swift Spector/Core/AtlasRouting.swift Spector/Core/NavigationReplay.swift \
  scripts/AtlasCityRouteChecks.swift -o "$work/routes"
mkdir "$work/SpectorRouting" "$work/SpectorVision"
cp -R Spector/Resources/SpectorVision/motorcar "$work/SpectorVision/"
python3 -B - "$work" <<'PYTEST'
import sys
from pathlib import Path
from scripts.road_pack11 import pack, verify
for path in sorted(Path("Spector/Resources/SpectorRouting").glob("*.sgr")):
    dest = Path(sys.argv[1]) / "SpectorRouting" / (path.stem+".sgrz")
    pack(path, dest)
    assert verify(path, dest)
    print(path.name, path.stat().st_size, "->", dest.stat().st_size, flush=True)
    raw = dest.read_bytes()
    for invalid in [b"SPCRDZ01", raw[:-1], raw+b"x", raw[:154]+bytes(4)+raw[158:]]:
        dest.write_bytes(invalid)
        try:
            verify(path, dest)
        except ValueError:
            continue
        raise AssertionError("Accepted malformed graph")
    dest.write_bytes(raw)
PYTEST
for mode in car regional; do
    "$work/routes" Spector/Resources/SpectorAtlas "$work/SpectorRouting" "$work/packed.json" "$mode"
    "$work/routes" Spector/Resources/SpectorAtlas Spector/Resources/SpectorRouting "$work/raw.json" "$mode"
    python3 -B - "$work" <<'PYTEST'
import json, sys
from pathlib import Path
read = lambda name: json.loads((Path(sys.argv[1]) / name).read_bytes())
assert read("packed.json") == read("raw.json")
print("PASS: packed and original route geometry, distances and durations match")
PYTEST
done
