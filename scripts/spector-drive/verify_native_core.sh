#!/usr/bin/env bash
# No writes to the checkout. Uses only C17 and the bundled assets.
set -euo pipefail
cd "$(dirname "$0")/../.."
F=Spector/Features
D=scripts/spector-drive
R=Spector/Resources/SpectorDrive
out=$(mktemp -d "${TMPDIR:-/tmp}/SpectorCore.XXXXXXXX")
trap 'rm -rf "$out"' EXIT
compiler=${CC:-cc}
flags=(-O2 -std=c17 -Wall -Wextra -Werror -I"$F")
for test in dynamics traffic; do
    "$compiler" "${flags[@]}" "$D/${test}_test.c" -lm -o "$out/$test"
    "$out/$test"
done
"$compiler" "${flags[@]}" "$D/check_fleet.c" -lm -o "$out/fleet"
"$out/fleet" "$R/fleet.sdf"
for test in audio passing; do
    "$compiler" "${flags[@]}" -pthread "$D/${test}_test.c" "$F/DriveAudio.c" -lm -o "$out/$test"
    "$out/$test" "$R/comfort.sdb"
done
