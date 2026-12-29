#!/usr/bin/env bash
set -euo pipefail
ulimit -c 0
cd "$(dirname "$0")/.."
work="$(mktemp -d)"
trap 'rm -rf "$work"' EXIT
compiler="${SWIFTC:-swiftc}"
# Apple SDKs import SQLite3 directly. Linux CI can supply an explicit module map.
app="$work/Spector.app"
mkdir "$app"
export SRCROOT="$PWD" TARGET_BUILD_DIR="$work" UNLOCALIZED_RESOURCES_FOLDER_PATH=Spector.app CONFIGURATION=Release
python3 -I -B scripts/stage_maps11.py
python3 -I -B scripts/stage_maps11.py --verify
python3 -B - "$app" <<'PYMEASURE'
from pathlib import Path
import shutil, sys
from scripts.measure_product01 import inventory
app = Path(sys.argv[1])
for asset in Path('Spector/Resources').iterdir():
    if asset.name in ('SpectorDrive', 'SpectorAtlas', 'SpectorRouting', '.DS_Store'): continue
    if asset.is_dir(): shutil.copytree(asset, app/asset.name)
    else: shutil.copyfile(asset, app/asset.name)
result = inventory(app, True)['total']
print("Staged resources before Xcode, not app size:", dict(result))
PYMEASURE
flags=(-swift-version 5 -D SPECTOR_COMPACT_ASSETS -lz)
if [[ "$(uname -s)" == Linux ]]; then
  printf '#define OPENSSL_SUPPRESS_DEPRECATED\n#include <openssl/sha.h>\n#include <zlib.h>\n' > "$work/sha.h"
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
  Spector/Core/{AtlasBundledCity,AtlasPackArchive,MapHandoff,DrivePackedAssets,PreparedResourceCache}.swift Spector/Core/AtlasCatalog.swift Spector/Core/VisionDelivery.swift Spector/Core/AtlasIndex.swift Spector/Core/AtlasAddress.swift Spector/Core/AtlasCards.swift \
  scripts/PackagedMapsChecks.swift -lsqlite3 -o "$work/check"
# Give Foundation an isolated temporary caches directory on the test host.
HOME="$work" CFFIXED_USER_HOME="$work" XDG_CACHE_HOME="$work/cache" "$work/check" "$app" "$work/check-cache"
