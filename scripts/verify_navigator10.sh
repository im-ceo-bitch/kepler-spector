#!/usr/bin/env bash
# Run in the full kepler-spector checkout, after merging the update.
# No signing, uploads, modifications to provisioning or calls to a ride service.
set -euo pipefail
cd "$(dirname "$0")/.."

case "${1:-}" in
  --sources) mode=sources ;;
  "") mode=native ;;
  *) printf '%s\n' 'Usage: bash scripts/verify_navigator10.sh [--sources]' >&2; exit 2 ;;
esac
if (( $# > 1 )); then printf '%s\n' 'Unexpected argument' >&2; exit 2; fi

python3 -E -B scripts/validate_mobile_contract.py
python3 -E -B scripts/validate_local_profile.py
python3 -E -B scripts/test_ios10.py
python3 -E -B scripts/test_coverage10.py
if [[ "$mode" == sources ]]; then
  python3 -E -B scripts/check_navigator_cartography.py
  printf '%s\n' 'Source checks and Python fixtures only. The full resource check, Swift, Xcode and device tests have not run.'
  exit 0
fi

bash scripts/preflight_macos.sh
python3 -E -B scripts/validate_project.py
python3 -E -B scripts/check_navigator_cartography.py --swift
for suite in cards contacts favorites discovery atlas_journey drive_session drive_eta taxi_transfer; do
  printf 'Running %s\n' "$suite"
  bash "scripts/test_${suite}.sh"
done
# Existing isolated Release builds, unit tests and Debug UI scenarios.
# Performance tests are opt-in on a physical device, see the Navigator guide.
exec bash scripts/verify_ios10.sh
