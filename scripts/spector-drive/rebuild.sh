#!/usr/bin/env bash
# Optional offline authoring only. The iOS build uses checked-in resources.
# Keep fleet.sdf, traffic.bin and the audio bank installed. For traffic mesh
# re-authoring use the separately documented traffic_mesh.py requirements.
set -euo pipefail
cd "$(dirname "$0")"
export OPENBLAS_NUM_THREADS=1
python3 car.py
c++ -O3 -std=c++17 contact.cpp -o contact
./contact car.bin
python3 corridor.py .
python3 -c 'import road; road.textures()'
python3 stone.py
python3 horn.py
c++ -O3 -std=c++17 bake.cpp -o bake
./bake canyon.bin road.bin oasis.bin
python3 - <<'PYCODE'
from pathlib import Path
from asset_layout import detail
for filename in ('stone.rgba','noise.rgba'):
    p=Path(filename)
    p.write_bytes(detail(p.read_bytes()))
PYCODE
python3 render.py 128x128 env
python3 metal.py
python3 metal.py --check
python3 install.py
python3 qa_route.py
