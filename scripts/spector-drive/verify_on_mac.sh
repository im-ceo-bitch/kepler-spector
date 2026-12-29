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
export PYTHONDONTWRITEBYTECODE=1
python3 scripts/validate_project.py
python3 scripts/spector-drive/metal.py --check
bash scripts/spector-drive/verify_native_core.sh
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
         -only-testing:SpectorTests/DriveDeckTests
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
for suite in DriveMotionTests DriveDeckTests DriveRenderTests SpectorDrivePolicyTests; do
  grep -Eq "$suite.*test.*passed" "$out/xcodebuild.log" || {
    echo "No passed tests confirmed for $suite" >&2
    exit 1
  }
done
app="$out/DerivedData/Build/Products/Debug-iphonesimulator/Spector.app"
test -x "$app/Spector"
test -x "$app/PlugIns/SpectorRideWidget.appex/SpectorRideWidget"
test -s "$app/default.metallib"
python3 - "$app" <<'PYTHON'
import hashlib, pathlib, sys
app = pathlib.Path(sys.argv[1])
directory = app/"SpectorDrive"
for line in pathlib.Path("Spector/Resources/SpectorDrive/SHA256SUMS").read_text().splitlines():
    expected, name = line.split("  ", 1)
    if hashlib.sha256((directory / name).read_bytes()).hexdigest() != expected:
        sys.exit("Asset changed or missing from iOS build: " + name)
if (app / "PlugIns/SpectorRideWidget.appex/SpectorDrive").exists():
    sys.exit("Unexpected game resources in widget")
print("Verified built app, metallib, widget, and all Drive resources.")
PYTHON
echo "Drive XCTest completed. Results: $out/Drive.xcresult"
echo 'Use a physical iPhone for frame pacing, memory, thermal and touch checks.'

if [[ "${DRIVE_VISUAL_TESTS:-0}" == 1 ]]; then
  xcodebuild test -project Spector.xcodeproj -scheme SpectorVisualQA -configuration Debug \
    -destination "platform=iOS Simulator,id=$phone" -destination-timeout 120 \
    -parallel-testing-enabled NO -derivedDataPath "$out/DerivedData" \
    -resultBundlePath "$out/DriveVisual.xcresult" -only-testing:SpectorUITests/DriveVisualTests \
    CODE_SIGNING_ALLOWED=NO CODE_SIGNING_REQUIRED=NO 2>&1 | tee "$out/visual.log"
  for lang in English Russian Arabic; do
    grep -Eq "DriveVisualTests.*test${lang}Drive.*passed" "$out/visual.log" || exit 1
  done
  if xcrun xcresulttool help export attachments >/dev/null 2>&1; then
    xcrun xcresulttool export attachments --path "$out/DriveVisual.xcresult" --output-path "$out/screens"
  fi
  echo "Recorded UI attachments in $out/DriveVisual.xcresult"
fi
