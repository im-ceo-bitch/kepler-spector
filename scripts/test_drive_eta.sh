#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")/.."
work="$(mktemp -d)"
trap 'rm -rf "$work"' EXIT
compiler="${SWIFTC:-swiftc}"
flags=(-swift-version 5 -Onone -whole-module-optimization)
if [[ "$(uname -s)" == Linux ]]; then
  printf '#include <openssl/sha.h>\n' > "$work/sha.h"
  flags+=(-use-ld=lld -import-objc-header "$work/sha.h" -lcrypto)
fi
"$compiler" "${flags[@]}" -j 1 -parse-as-library -module-cache-path "$work/modules" \
  Spector/Core/Models.swift Spector/Core/BookingReview.swift Spector/Core/TripPresentation.swift Spector/Core/PassengerLocalArchive.swift \
  Spector/Core/HomeCatalog.swift Spector/Core/TripPlan.swift Spector/Core/JourneyEstimate.swift \
  Spector/Core/RideService.swift Spector/Core/ActiveRide.swift Spector/Core/RideSync.swift Spector/Core/VehicleMotion.swift \
  Shared/RideActivityAttributes.swift Spector/Core/RideActivityPolicy.swift \
  Spector/Core/{PassengerClient,SpectorMapRelease,MobileMapService,MobileRideService,PinSelection}.swift \
  Spector/Core/{AtlasTraffic,SpectorTrafficOverlay}.swift Spector/Core/AtlasCatalog.swift Spector/Core/AtlasMotorcarPolicy.swift Spector/Core/AtlasRouting.swift Spector/Core/NavigationReplay.swift \
  Spector/Core/AtlasRoadLabels.swift Spector/Core/AtlasManeuvers.swift Spector/Core/AtlasProgress.swift \
  Spector/Core/AtlasArrivalClock.swift Spector/Core/AtlasDriveSession.swift Spector/Core/SpectorCopy.swift Spector/Core/AtlasGuideText.swift \
  scripts/AtlasDriveETAChecks.swift -o "$work/arrival"
"$work/arrival" "${1:-Spector/Resources/SpectorAtlas}" "${2:-Spector/Resources/SpectorRouting}"
