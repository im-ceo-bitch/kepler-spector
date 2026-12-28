#!/usr/bin/env bash
# Builds a host-side executable from the app's passenger sources. Never part of CI.
set -euo pipefail
set +x
umask 077
cd "$(dirname "$0")/.."
if [[ $# -lt 1 || $# -gt 2 ]]; then
    echo 'Usage: bash scripts/test_passenger_sandbox.sh HTTPS_ORIGIN [--fixture-complete|--fixture-cancel|--fixture-airport|--fixture-jobs|--fixture-directed]' >&2
    exit 2
fi
build=$(mktemp -d "${TMPDIR:-/tmp}/spector-sandbox.XXXXXXXX")
trap 'rm -rf -- "$build"' EXIT
compile() {
    "$@" -swift-version 5 -parse-as-library -whole-module-optimization \
        Spector/Core/{Models,BookingReview,TripPresentation,PassengerLocalArchive,HomeCatalog,TripPlan,JourneyEstimate}.swift \
        Spector/Core/{RideService,ActiveRide,RideSync,VehicleMotion,PinSelection,RideActivityPolicy}.swift \
        Spector/Core/{MobileMapService,MobileRideService,PassengerClient,SpectorMapRelease}.swift \
        Shared/RideActivityAttributes.swift scripts/PassengerSandboxCheck.swift -o "$build/check"
}
case "$(uname -s)" in
    Darwin)
        export MACOSX_DEPLOYMENT_TARGET=14.0
        compile xcrun --sdk macosx swiftc
        ;;
    Linux)
        printf '%s\n' '#include <openssl/sha.h>' > "$build/sha.h"
        compile swiftc -use-ld=lld -import-objc-header "$build/sha.h" -lcrypto
        ;;
    *) echo 'Use macOS 14+ or Linux with Swift 6.4.2+, lld and libcrypto headers.' >&2; exit 2 ;;
esac
if [[ -t 0 ]]; then
    # Shell builtin read keeps the code out of argv and the process environment.
    IFS= read -r -s -p 'Private sandbox passenger code: ' pairing
    printf '\n' >&2
    printf '%s\n' "$pairing" | "$build/check" "$@"
else
    "$build/check" "$@"
fi
