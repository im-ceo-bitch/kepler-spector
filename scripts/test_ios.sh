#!/usr/bin/env bash
# Build both targets and exercise passenger UI on an iPhone simulator.
set -euo pipefail
cd "$(dirname "$0")/.."
if ! command -v xcodebuild >/dev/null || ! command -v xcrun >/dev/null; then
  echo "This suite requires macOS with Xcode and an installed iPhone simulator runtime." >&2
  exit 1
fi
if [[ -z "${SIM_ID:-}" ]]; then
  SIM_ID=$(xcrun simctl list devices available --json | python3 -c '
import json,sys,re
devices=json.load(sys.stdin)["devices"]
def rank(runtime):
    return tuple(map(int,re.findall(r"\d+", runtime)))
for runtime in sorted(devices, key=rank, reverse=True):
    if "iOS-" not in runtime or rank(runtime)<(17,): continue
    phones=[d for d in devices[runtime] if d.get("isAvailable") and d["name"].startswith("iPhone")]
    if phones:
        print(max(phones,key=lambda d:("Pro" in d["name"],rank(d["name"])))["udid"])
        break')
fi
test -n "$SIM_ID" || { echo "No supported iPhone simulator is installed" >&2; exit 1; }
out=$(mktemp -d "${TMPDIR:-/tmp}/Spector-QA.XXXXXXXX")
echo "Simulator $SIM_ID"
echo "Results $out"
for scheme in Spector SpectorVisualQA; do
  xcodebuild test -project Spector.xcodeproj -scheme "$scheme" \
    -destination "platform=iOS Simulator,id=$SIM_ID" \
    -parallel-testing-enabled NO -resultBundlePath "$out/$scheme.xcresult" \
    -derivedDataPath "$out/DerivedData" CODE_SIGNING_ALLOWED=NO
done
appex="$out/DerivedData/Build/Products/Debug-iphonesimulator/Spector.app/PlugIns/SpectorRideWidget.appex"
test -f "$appex/Info.plist" && test -x "$appex/SpectorRideWidget" || { echo "Widget extension missing" >&2; exit 1; }
if xcrun xcresulttool help export attachments >/dev/null 2>&1; then
  if ! xcrun xcresulttool export attachments --path "$out/SpectorVisualQA.xcresult" --output-path "$out/screens"; then
    echo "WARNING: optional screenshot export failed; inspect the preserved xcresult in Xcode." >&2
  fi
fi
echo "Inspect $out/SpectorVisualQA.xcresult in Xcode. Verify the Island and Lock Screen separately on device."
