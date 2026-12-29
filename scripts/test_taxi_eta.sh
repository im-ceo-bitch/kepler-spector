#!/usr/bin/env bash
# Host-only arrival and Live Activity policy tests. No service or credentials.
set -euo pipefail
umask 077
ulimit -c 0
cd "$(dirname "$0")/.."
work="$(mktemp -d)"
trap 'rm -rf -- "$work"' EXIT
compiler="${SWIFTC:-swiftc}"
flags=(-swift-version 5 -parse-as-library -module-cache-path "$work/modules")
if [[ "$(uname -s)" == Linux ]]; then
  printf '#include <openssl/sha.h>\n' > "$work/sha.h"
  if command -v ld.lld >/dev/null; then flags+=(-use-ld=lld); fi
  flags+=(-import-objc-header "$work/sha.h" -lcrypto)
elif command -v xcrun >/dev/null; then
  export SDKROOT="$(xcrun --sdk macosx --show-sdk-path)"
fi
"$compiler" "${flags[@]}" -j 1 -module-name TaxiETAChecks \
  Spector/Core/{Models,BookingReview,TripPresentation,PassengerLocalArchive,HomeCatalog,TripPlan,JourneyEstimate}.swift \
  Spector/Core/{RideService,ActiveRide,RideSync,VehicleMotion}.swift Shared/RideActivityAttributes.swift \
  Spector/Core/{RideActivityPolicy,PassengerClient,SpectorMapRelease,MobileMapService,MobileRideService,PinSelection}.swift \
  scripts/TaxiETAChecks.swift -o "$work/taxi-eta"
"$work/taxi-eta"
