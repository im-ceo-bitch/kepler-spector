#!/usr/bin/env bash
# Explicit stage 08 invocation only. Runs local SDK checks, Swift and unsigned
# simulator tests. Does not deploy the backend, provision or upload TestFlight.
set -euo pipefail
cd "$(dirname "$0")/.."
if [[ $# -ne 1 || ! -d "$1/crates/spector-api" ]]; then
  echo "Usage: bash scripts/stage08_verify.sh /absolute/path/to/spector-backend-main" >&2
  exit 2
fi
backend="$(cd "$1" && pwd)"
bash scripts/preflight_macos.sh
python3 scripts/validate_project.py
python3 scripts/validate_mobile_contract.py "$backend"
python3 scripts/validate_local_profile.py "$backend"
python3 scripts/validate_release_readiness.py "$backend"
bash scripts/test_core.sh
# The following is the first operation which may fetch a pinned Swift package.
# The exact version remains in the Xcode project; no substitute package is used.
xcodebuild -resolvePackageDependencies -project Spector.xcodeproj -scheme Spector
bash scripts/test_ios.sh
echo "Local tests completed. The stage 08 device, Rust sandbox and visual acceptance matrix still requires inspection."
