#!/usr/bin/env bash
# Run from an updated checkout: bash scripts/spector-drive/verify_on_mac.sh
# SIM_ID=<available iPhone simulator UUID> optionally pins a destination.
# Xcode can fetch the project's existing Swift package dependencies.
set -euo pipefail
cd "$(dirname "$0")/../.."
if [[ "$(uname -s)" != Darwin ]]; then
  echo 'Requires macOS, Xcode and an iOS 17 or newer iPhone simulator.' >&2
  exit 2
fi
for tool in xcodebuild xcrun python3; do
  command -v "$tool" >/dev/null || { echo "Missing $tool" >&2; exit 2; }
done
[[ -f Spector.xcodeproj/xcshareddata/xcschemes/Spector.xcscheme ]] || {
  echo 'Apply this update at the Spector iOS repository root first.' >&2
  exit 2
}
python3 scripts/validate_project.py
xcodebuild -version
phone=$(xcrun simctl list devices available --json | python3 -c '
import json, os, re, sys
requested = os.environ.get("SIM_ID", "").strip().upper()
choices = []
for runtime, devices in json.load(sys.stdin)["devices"].items():
    match = re.search(r"\.iOS-(\d+(?:-\d+)*)$",runtime)
    if not match: continue
    version = tuple(int(part) for part in match[1].split("-"))
    if version < (17,): continue
    for device in devices:
        ident = device["udid"]
        if requested and ident.upper() != requested: continue
        kind = device.get("deviceTypeIdentifier","").split(".")[-1]
        if not (kind.startswith("iPhone") or device["name"].startswith("iPhone")): continue
        if device.get("isAvailable"):
            choices.append((device.get("state") == "Booted", version, kind, ident))
if not choices:
    sys.exit("No matching available iPhone simulator with iOS 17+. Check SIM_ID and Xcode runtimes.")
print(max(choices)[-1])')
out=$(mktemp -d "${TMPDIR:-/tmp}/Spector-Drive.XXXXXXXX")
echo "Simulator $phone"
echo "Build log and test results: $out"
filters=(-only-testing:SpectorTests/DriveRenderTests
         -only-testing:SpectorTests/DriveMotionTests
         -only-testing:SpectorTests/SpectorDrivePolicyTests)
printf 'Running %s\n' "${filters[@]}"
xcodebuild test -project Spector.xcodeproj -scheme Spector -configuration Debug \
  -destination "platform=iOS Simulator,id=$phone" -destination-timeout 120 \
  -parallel-testing-enabled NO -derivedDataPath "$out/DerivedData" \
  -resultBundlePath "$out/Drive.xcresult" "${filters[@]}" \
  CODE_SIGNING_ALLOWED=NO CODE_SIGNING_REQUIRED=NO 2>&1 | tee "$out/xcodebuild.log"
# A filtered test run selecting zero tests is not a success.
if ! grep -Eq 'DriveRenderTests.*testMetalRendererBindsBundledScene.*passed' "$out/xcodebuild.log"; then
  echo "The Metal test was not confirmed. Inspect $out/Drive.xcresult" >&2
  exit 1
fi
echo "Drive XCTest completed. Results: $out/Drive.xcresult"
echo 'Use a physical iPhone for frame pacing, memory, thermal and touch checks.'
