# SPECTOR Drive • Compact SUV sample

The original geometry and materials are credited to Dariusz Ślanda (PolyCraft).
The sample calls this a Range Rover. Its shape resembles the compact Evoque.
Neither the precise model year nor an association with Jaguar Land Rover is established.
The sample does not represent an official manufacturer CAD model.

## Source and clearance

- [HARFANG sample projects, frozen revision](https://github.com/harfang3d/sample-projects/tree/615069c7b13c3d37a85fa3a09d08d96e50dd5692/range-rover)
- [Artist credit in the sample](https://github.com/harfang3d/sample-projects/blob/615069c7b13c3d37a85fa3a09d08d96e50dd5692/range-rover/AUTHORS.txt) and [artist profile](https://www.cgtrader.com/polycraft)
- [Upstream repository CC0 dedication](https://github.com/harfang3d/sample-projects/blob/615069c7b13c3d37a85fa3a09d08d96e50dd5692/LICENSE), copied verbatim as HARFANG-CC0.txt

This is a private technical evaluation. The upstream repository includes a CC0 dedication,
but the model credit supplies no separate confirmation from the artist. The import metadata
refers to RealisticCar-HD-01_LOD0.FBX. PolyCraft separately offers a closely matching
[Realistic Car HD 01](https://www.cgtrader.com/3d-models/car/suv/realistic-car-hd-01).
This conversion used the public HARFANG sample only. No store licence was purchased.
Before commercial release or publication of project assets, verify rights with the artist
or license the model for the intended distribution. Clear any applicable third-party
branding or design rights separately. The upstream licence text concerns that upstream
publication. It does not grant rights to the SPECTOR name, custom software or third-party marks.

## Rebuild the intermediate game model

From this folder use Python 3.12, NumPy 2.3.5, SciPy 1.17.0 and Pillow 13.0.0
(the versions tested). Preserve the pinned folder layout if supplying inputs manually.

1. Run `python fetch_sample.py --fetch` to retrieve the upstream geometry, scene and texture inputs from GitHub. Omit `--fetch` for an offline integrity check. Every input is verified against inputs.json. No account or payment is used.
2. Run `python rover.py` to create rover.bin in the working directory. This intermediate file still needs the game project's sorting and packing stage.

The converter reads the sample geometry and its own transform hierarchy directly.
It resets the front hubs, assigns independent tyre, disc and caliper motion, corrects
coordinate conventions, bakes texture colours and ambient occlusion, maps glazing
and lamp sections to game materials, and adds two custom SPECTOR plaques. UV
sampling adds triangles where needed for per-vertex colour. The added triangles do
not increase the detail of the original body shape. The door and roof graphics are
applied separately by the renderer. The source holds 42,411 usable triangles before
the bake. Intermediate game output has 202,012 vertices and 179,250 triangles.

Wheel centres are at X ±0.799988 m, Y ±1.341858 m, Z 0.383098 m.
The front points in the positive Y direction and Z is up.
