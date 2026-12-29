#!/usr/bin/env bash
set -eu
cd "$(dirname "$0")/.."
work="$(mktemp -d)"
trap 'rm -rf "$work"' EXIT
compiler="${SWIFTC:-swiftc}"
# Apple SDKs import SQLite3 directly. Linux CI can supply an explicit module map.
flags=(-swift-version 5)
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
  Spector/Core/AtlasMotorcarPolicy.swift Spector/Core/{AtlasTraffic,SpectorTrafficOverlay}.swift Spector/Core/AtlasRouting.swift Spector/Core/AtlasJourney.swift Spector/Core/{AtlasTaxiTransfer,PassengerDraft,PassengerLocalRoute}.swift scripts/TaxiTransferChecks.swift -lsqlite3 -o "$work/atlas"
"$work/atlas" "Spector/Resources/SpectorAtlas"
if [[ -n "${INDEX_ROOT:-}" ]]; then "$work/atlas" "$INDEX_ROOT"; fi
