#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")/.."
umask 077
ulimit -c 0
work="$(mktemp -d)"
trap 'rm -rf -- "$work"' EXIT
python3 -B scripts/pack_drive11.py
flags=(-swift-version 5 -O -j 1 -parse-as-library -lz -module-cache-path "$work/modules")
if [[ "$(uname -s)" == Linux ]]; then
    printf '#define OPENSSL_SUPPRESS_DEPRECATED\n#include <openssl/sha.h>\n#include <zlib.h>\n' > "$work/headers.h"
    flags+=(-use-ld=lld -import-objc-header "$work/headers.h" -lcrypto)
fi
"${SWIFTC:-swiftc}" "${flags[@]}" Spector/Core/{AtlasPackArchive,DrivePackedAssets}.swift \
    scripts/DrivePackedChecks.swift -o "$work/check"
"$work/check" Spector/Resources/DrivePacked Spector/Resources/SpectorDrive "$work/cache"
