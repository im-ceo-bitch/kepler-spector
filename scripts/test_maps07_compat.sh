#!/usr/bin/env bash
# Replay the external Maps 07 and optional 08 QA captures. Never run code from the supplied ZIP.
set -euo pipefail
ulimit -c 0
umask 077
if [[ $# != 1 ]]; then
    echo "Usage: bash scripts/test_maps07_compat.sh /path/to/Maps-01-07-or-newer.zip" >&2
    exit 2
fi
work="$(mktemp -d)"
trap 'rm -rf -- "$work"' EXIT
python3 -B - "$1" "$work" <<'PY'
import json
import sys
import zipfile
from pathlib import Path

out = Path(sys.argv[2])
legs = ['pickup', 'on_trip', 'history_unavailable', 'interrupted', 'limited_accuracy', 'traffic_generation', 'traffic_read']
endpoints = ['pickup', 'dropoff', 'reverse-pickup', 'reverse-dropoff', 'center-pickup', 'center-dropoff',
             'ruh-pickup', 'ruh-dropoff', 'limited-pickup', 'staging-pickup', 'overlap-pickup', 'opposite-pickup', 'uncertain-pickup']
journeys = [p+k for p in ['', 'alternate-', 'reverse-', 'reverse-alternate-', 'legacy-'] for k in ['route', 'quotes']]
requests = endpoints + journeys + ['prebook-general', 'prebook-limited', 'prebook-staging', 'comparison', 'reverse-comparison']
files = ['session', 'legacy-session', 'coverage'] + ['frames/' + k for k in legs] + requests + [k+'.request' for k in requests]
with zipfile.ZipFile(sys.argv[1]) as z:
    names = z.namelist()
    def capture(name, k):
        if names.count(name) != 1 or not 0 < z.getinfo(name).file_size <= 1_000_000:
            raise ValueError("Invalid capture " + k)
        payload = z.read(name)
        json.loads(payload)
        (out / (k.replace('/', '-') + '.json')).write_bytes(payload)
    for k in files:
        capture("maps/vision-07/qa/" + k + ".json", k)
    print("Maps 07 ·", len(files), "QA JSON captures loaded in temporary storage")
    if any(k.startswith("maps/vision-08/") for k in names):
        samples = ["directed-" + leg + "-" + basis for leg in ["pickup", "on_trip"]
                   for basis in ["static_baseline", "mixed", "fleet_probes"]]
        samples += ["directed-expired", "directed-resumed", "legacy-pickup", "legacy-passenger"]
        for k in samples:
            capture("maps/vision-08/eta/" + k + ".json", "eta-" + k)
PY
cd "$(dirname "$0")/.."
flags=(-swift-version 5 -Onone -whole-module-optimization -j 1 -parse-as-library -module-cache-path "$work/modules")
if [[ "$(uname -s)" == Linux ]]; then
    printf '#define OPENSSL_SUPPRESS_DEPRECATED\n#include <openssl/sha.h>\n' >"$work/sha.h"
    flags+=(-use-ld=lld -import-objc-header "$work/sha.h" -lcrypto)
fi
"${SWIFTC:-swiftc}" "${flags[@]}" \
    Spector/Core/{Models,BookingReview,TripPresentation,PassengerLocalArchive,HomeCatalog,TripPlan,JourneyEstimate}.swift \
    Spector/Core/{RideService,ActiveRide,RideSync,VehicleMotion,RideActivityPolicy}.swift Shared/RideActivityAttributes.swift \
    Spector/Core/{PassengerClient,SpectorMapRelease,MobileMapService,MobileRideService,PinSelection}.swift \
    scripts/Maps07Compatibility.swift -o "$work/replay"
"$work/replay" "$work"
