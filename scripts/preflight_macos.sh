#!/usr/bin/env bash
# Stage 08: read-only local environment inventory. No build, sign, upload,
# provisioning changes, package resolution, simulator boot, or network calls.
set -euo pipefail
cd "$(dirname "$0")/.."
if [[ "$(uname -s)" != "Darwin" ]]; then
  echo "BLOCKED: stage 08 requires macOS; stage 07 source validation is separate." >&2
  exit 2
fi
for command in xcodebuild xcode-select xcrun python3 git; do
  command -v "$command" >/dev/null || { echo "BLOCKED: missing $command" >&2; exit 2; }
done
echo "macOS $(sw_vers -productVersion) | $(uname -m)"
xcode-select -p
xcodebuild -version
if ! xcodebuild -checkFirstLaunchStatus >/dev/null 2>&1; then
  echo "BLOCKED: complete Xcode's first-launch setup before running stage 08." >&2
  exit 2
fi
sdk=$(xcrun --sdk iphoneos --show-sdk-version)
sim_sdk=$(xcrun --sdk iphonesimulator --show-sdk-version)
echo "Device SDK: $sdk; simulator SDK: $sim_sdk"
python3 - "$sdk" "$sim_sdk" <<'PY'
import sys, shutil
if sys.version_info < (3, 9):
    raise SystemExit("BLOCKED: Python 3.9+ required.")
for value in sys.argv[1:]:
    if int(value.split(".")[0]) < 18:
        raise SystemExit("BLOCKED: iOS 18+ SDK required to compile newer guarded SwiftUI APIs.")
free = shutil.disk_usage(".").free
print(f"Free workspace disk: {free / 1024**3:.1f} GiB")
if free < 20 * 1024**3:
    print("WARNING: less than 20 GiB free; Xcode/MapLibre may need more space.")
PY
xcrun --sdk macosx --find swiftc
xcrun swiftc --version
# Count installed phones without making simulator/device changes.
xcrun simctl list devices available --json | python3 -c '
import json,sys,re
devices=json.load(sys.stdin)["devices"]
phones=[]
for runtime,items in devices.items():
    match=re.search(r"iOS-(\d+)",runtime)
    if not match or int(match.group(1))<17: continue
    phones.extend(d["name"] for d in items if d.get("isAvailable") and d["name"].startswith("iPhone"))
print("Supported available iPhone simulators:",len(phones))
if not phones: raise SystemExit("BLOCKED: install an iOS 17+ iPhone simulator runtime.")
'
echo "PASS: basic local environment. MapLibre resolution, code signing, devices, backend and visual acceptance remain unverified."
