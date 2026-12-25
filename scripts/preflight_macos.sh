#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")/.."

if [[ "$(uname -s)" != Darwin ]]; then
    echo "Xcode verification requires macOS." >&2
    exit 1
fi
xcodebuild -version
xcrun swift --version
xcrun --sdk iphoneos --show-sdk-version
xcrun --sdk iphonesimulator --show-sdk-version
python3 scripts/validate_project.py
xcodebuild -resolvePackageDependencies -project Spector.xcodeproj -scheme Spector \
    -packageAuthorizationProvider netrc
