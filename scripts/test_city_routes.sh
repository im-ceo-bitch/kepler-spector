#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")/.."
work="$(mktemp -d)"
trap 'rm -rf "$work"' EXIT
compiler="${SWIFTC:-swiftc}"
flags=(-swift-version 5 -O -whole-module-optimization)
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
  Spector/Core/AtlasCatalog.swift Spector/Core/AtlasMotorcarPolicy.swift Spector/Core/{AtlasTraffic,SpectorTrafficOverlay}.swift Spector/Core/AtlasRouting.swift Spector/Core/NavigationReplay.swift \
  scripts/AtlasCityRouteChecks.swift -o "$work/routes"
run_city_routes() {
  "$work/routes" "$1" "$2" "$work/paths.json" "${PROFILE:-regional}"
  python3 -B scripts/check_route_scenes.py "$work/paths.json" "$1" "$2" "${PROFILE:-regional}"
}
run_city_routes "${1:-Spector/Resources/SpectorAtlas}" "${2:-Spector/Resources/SpectorRouting}"
if [[ $# == 0 && -n "${INDEX_ROOT:-}" ]]; then
  run_city_routes "$INDEX_ROOT" "$INDEX_ROOT/../SpectorRouting"
fi
