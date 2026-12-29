#!/usr/bin/env bash
# Compile exactly the Foundation-only passenger sources for the host.
set -euo pipefail
umask 077
root="$(cd "$(dirname "$0")/.." && pwd)"
cd "$root"
compiler="${SWIFTC:-swiftc}"
if [[ "$(uname -s)" == "Darwin" ]] && command -v xcrun >/dev/null; then
  export SDKROOT="$(xcrun --sdk macosx --show-sdk-path)"
  if [[ -z "${SWIFTC:-}" ]]; then compiler="$(xcrun --sdk macosx --find swiftc)"; fi
fi
if ! command -v "$compiler" >/dev/null; then
  echo 'Swift compiler required. Put swiftc on PATH or set SWIFTC to its absolute path.' >&2
  exit 1
fi
build="$(mktemp -d "${TMPDIR:-/tmp}/spector-core.XXXXXXXX")"
trap 'rm -rf -- "$build"' EXIT
"$compiler" -version
# Linux Swift distributions may default to gold even when only lld or bfd is installed.
set --
if [[ "$(uname -s)" == "Linux" ]]; then
  with_compiler="$(dirname "$(command -v "$compiler")")"
  export PATH="$with_compiler:$PATH"
  if command -v ld.lld >/dev/null; then set -- -use-ld=lld
  elif command -v ld.bfd >/dev/null; then set -- -use-ld=bfd
  fi
  printf '#include <openssl/sha.h>\n' >"$build/sha.h"
  set -- "$@" -import-objc-header "$build/sha.h" -lcrypto
fi
"$compiler" "$@" -j 1 -swift-version 5 -parse-as-library -module-name AtlasFrameChecks \
  -module-cache-path "$build/modules" \
  Spector/Core/Models.swift Spector/Core/BookingReview.swift Spector/Core/TripPresentation.swift Spector/Core/PassengerLocalArchive.swift \
  Spector/Core/HomeCatalog.swift Spector/Core/TripPlan.swift Spector/Core/JourneyEstimate.swift \
  Spector/Core/RideService.swift Spector/Core/ActiveRide.swift Spector/Core/RideSync.swift Spector/Core/VehicleMotion.swift \
  Shared/RideActivityAttributes.swift Spector/Core/RideActivityPolicy.swift \
  Spector/Core/{PassengerClient,SpectorMapRelease,MobileMapService,MobileRideService,PinSelection}.swift \
  scripts/AtlasFrameChecks.swift -o "$build/atlas-frame-checks"
"$build/atlas-frame-checks" "$build/frame-journal.json"
