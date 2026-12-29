#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")/.."

work="$(mktemp -d)"
trap 'rm -rf "$work"' EXIT
compiler="${SWIFTC:-swiftc}"
# Apple SDKs import SQLite3 directly. Linux CI can supply an explicit module map.
site="${1:-$work/site}"
if [[ $# -lt 1 ]]; then
    python3 -B scripts/build_offline_fixtures.py "$site"
fi
atlas="${2:-$work/lite/Spector/Resources/SpectorAtlas}"
if [[ $# -lt 2 ]]; then
    python3 -B scripts/prepare_vision_test.py --origin https://maps.invalid/vision01/ \
      --pin 4dbfa9575091eb600dad639688c8803d5baca7f018f968650b40fa1a9a2e9498 \
      --game-origin https://maps.invalid/game --out "$work/lite"
fi
flags=(-swift-version 5 -D DEBUG -D OFFLINE_CHECKS -O -whole-module-optimization)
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
  Spector/Core/AtlasCatalog.swift Spector/Core/AtlasIndex.swift Spector/Core/AtlasAddress.swift Spector/Core/AtlasCards.swift \
  Spector/Core/AtlasMotorcarPolicy.swift Spector/Core/{AtlasTraffic,SpectorTrafficOverlay}.swift Spector/Core/AtlasRouting.swift Spector/Core/AtlasJourney.swift Spector/Core/AtlasTrafficStore.swift Spector/Core/{AtlasPackArchive,AtlasPackClient,AtlasPackPolicy,AtlasOfflineVault,AtlasOfflineModel,VisionDelivery}.swift \
  Spector/Core/{NavigationReplay,AtlasRoadLabels,AtlasManeuvers,AtlasProgress,AtlasDriveSession,SpectorCopy,AtlasGuideText}.swift \
  scripts/{AtlasDriveChecks,PackClientChecks,OfflineTransferChecks,AtlasOfflineChecks}.swift -lz -lsqlite3 -o "$work/offline"
"$work/offline" "$atlas" "$site" "$work/storage"
