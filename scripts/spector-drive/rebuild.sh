#!/usr/bin/env bash
# Optional offline asset production. All required iOS resources are already bundled.
set -euo pipefail
cd "$(dirname "$0")"
export OPENBLAS_NUM_THREADS=1
python3 car.py
python3 canyon.py
python3 oasis.py
python3 road.py
python3 stone.py
python3 horn.py
c++ -O3 -std=c++17 bake.cpp -o bake
./bake canyon.bin road.bin oasis.bin
python3 render.py 256x256 env
python3 metal.py
python3 export_comfort.py . Spector-Comfort.glb
python3 make_web.py
node qa_web.cjs
python3 qa_camera.py
python3 metal.py --check
python3 install.py
