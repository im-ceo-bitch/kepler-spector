#!/usr/bin/env bash
# All taxi checks are local. No credentials, HTTP, real dispatch or payments.
set -euo pipefail
cd "$(dirname "$0")/.."
for name in stops frames status transfer; do
    bash "scripts/test_taxi_${name}.sh"
done
bash scripts/spector-drive/verify_native_core.sh
bash scripts/test_product06.sh
