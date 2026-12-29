"""Bake two traffic LODs for each player vehicle, in DriveVehicle slot order.

Run offline with numpy, meshoptimizer==0.2.30a0 and a C compiler. The app does
not execute this tool or load the high-detail fleet to populate the highway.
traffic.bin contains eight little-endian, independently indexed meshes:
[near Comfort, Camry, W212, Rover, far Comfort, Camry, W212, Rover].
Each is u32 vertex count, u32 index count, vertex count x 12 f32, u32 indices.
"""

import argparse
import ctypes
import math
import struct
import zlib
from itertools import pairwise
from pathlib import Path

import numpy as np

ROOT = Path(__file__).resolve().parents[2] / "Spector/Resources/SpectorDrive"
HUB = [
    (0.82236, 1.48096, 0.34888),
    (0.75955, 1.3875, 0.331),
    (0.801799, 1.432468, 0.32932),
    (0.799988, 1.341858, 0.3830975),
]


def unpack(raw, offset=0):
    nv, ni = struct.unpack_from("<II", raw, offset)
    assert 3 <= nv <= 240000 and 3 <= ni <= 720000 and ni % 3 == 0
    start = offset + 8
    vertices = np.frombuffer(raw, "<f4", 12 * nv, start).reshape(-1, 12)
    indices = np.frombuffer(raw, "<u4", ni, start + nv * 48).reshape(-1, 3)
    return vertices, indices, start + nv * 48 + ni * 4


def fleet(slot):
    from asset_layout import unpack as decode
    from fleet_runtime import native_car

    raw = (
        native_car(slot) if slot else decode("car.bin", (ROOT / "car.bin").read_bytes())
    )
    v, f, end = unpack(raw)
    assert end == len(raw)
    return v, f


def weld(pts, ix, step):
    # Collapse only within the current material. Keep a real point from the
    # source for each cell. Averages alone shrink panel and window boundaries.
    key = np.ascontiguousarray(np.rint(pts[:, :3] / step), "<i4")
    _, first, inv = np.unique(
        key.view("V12").ravel(), return_index=True, return_inverse=True
    )
    tri = inv.ravel()[ix]
    tri = tri[
        (tri[:, 0] != tri[:, 1]) & (tri[:, 0] != tri[:, 2]) & (tri[:, 1] != tri[:, 2])
    ]
    key = np.sort(np.ascontiguousarray(tri, "<u4"), axis=1)
    match = np.unique(key.view("V12").ravel(), return_index=True)[1]
    return pts[first], np.ascontiguousarray(tri[match], "<u4")


def collapse(pts, tri, goal, influence):
    import meshoptimizer as m
    from meshoptimizer.simplifier import lib

    if len(tri) <= goal:
        return tri
    # Version 0.2.30a0 misdeclares the stride arguments in the Python loader.
    U = ctypes.POINTER(ctypes.c_uint)
    F = ctypes.POINTER(ctypes.c_float)
    S = ctypes.c_size_t
    lib.meshopt_simplifyWithAttributes.argtypes = [
        U,
        U,
        S,
        F,
        S,
        S,
        F,
        S,
        F,
        S,
        ctypes.POINTER(ctypes.c_ubyte),
        S,
        ctypes.c_float,
        ctypes.c_uint,
        F,
    ]
    lib.meshopt_simplifyWithAttributes.restype = S
    attrs = np.ascontiguousarray(pts[:, 3:7], "<f4")
    position = np.ascontiguousarray(pts[:, :3], "<f4")
    weights = np.array([influence] * 3 + [influence * 0.5], "<f4")
    ix = np.ascontiguousarray(tri.ravel(), "<u4")
    out = np.empty_like(ix)
    count = m.simplify_with_attributes(
        out,
        ix,
        position,
        attrs,
        weights,
        target_index_count=goal * 3,
        target_error=0.045,
        options=m.SIMPLIFY_ERROR_ABSOLUTE | m.SIMPLIFY_PRUNE,
    )
    return out[:count].reshape(-1, 3)


def simplify(verts, f, mat, goal, far):
    used, remap = np.unique(f, return_inverse=True)
    pts, tri = weld(verts[used], remap.reshape(-1, 3), 1.0 / 4096)
    factor = 0.012 if far else 0.032
    filtered = collapse(pts, tri, goal, factor)
    # Some imported upholstery and trim contain small disconnected islands.
    # Weld over a wider neighbourhood only where the error-limited pass stalls.
    if len(filtered) > goal * 1.35:
        step = 0.002
        while step < (0.075 if far else 0.031):
            p, t = weld(pts, tri, step)
            reduced = collapse(p, t, goal, factor)
            if len(reduced) <= goal * 1.25 or step > (0.05 if far else 0.020):
                if len(reduced) > 0:
                    pts, filtered = p, reduced
                break
            step *= 1.73
    used, remap = np.unique(filtered, return_inverse=True)
    pts = pts[used].copy()
    pts[:, 10:] = 0
    if mat == 1:
        # Remove the fleet paint hue but preserve baked crease occlusion.
        # The big, nearly planar door skins otherwise inherit sharp normal
        # discontinuities from nearby handle cutouts after aggressive decimation.
        f = remap.reshape(-1, 3)
        a, b, c = pts[f, :3].transpose(1, 0, 2)
        normals = np.cross(b - a, c - a)
        # Reorient the side of the outer envelope lit from outside.
        centre = (a + b + c) / 3 - (0, 0, 0.71)
        extent = np.max(np.abs(centre) / (0.9, 2.38, 0.79), axis=1)
        dot = np.sum(normals * centre, axis=1)
        normals[(extent > 0.7) & (dot < 0)] *= -1
        sums = np.zeros_like(pts[:, 3:6])
        for i in range(3):
            np.add.at(sums, f[:, i], normals)
        directions = sums / np.maximum(
            np.linalg.norm(sums, axis=1, keepdims=True), 1e-10
        )
        src = pts[:, 3:6]
        agree = np.sum(directions * src, axis=1, keepdims=True)
        t = 1 - np.clip((agree - 0.43) / 0.495, 0.0, 1.0)
        t *= np.linalg.norm(directions, axis=1, keepdims=True) > 0.8
        result = src + t * (directions - src)
        pts[:, 3:6] = result / np.linalg.norm(result, axis=1, keepdims=True)
        vals = np.clip(pts[:, 6:7] / 0.92, 0.32, 1.0)
        pts[:, 6:9] = vals * (0.53 if far else 0.70) + (0.47 if far else 0.30)
    return pts, remap.reshape(-1, 3)


def wheels(slot, far):
    # Refit the sidewalls at the original four hubs. Compact annular profiles
    # retain the tyre radius at each LOD, with separately lit rotating spokes.
    hub, base, radius = HUB[slot]
    half = (0.119, 0.112, 0.125, 0.143)[slot]
    n = 12 if far else 24
    spokes = (6, 5, 5, 7)[slot]
    rim = (0.733, 0.698, 0.704, 0.76)[slot]
    vertices, faces = [], []
    for side in (-1, 1):
        for axle in (-1, 1):

            def vertex(x, r, theta, nx, nr, shade, k=103, side=side, axle=axle):
                a, b = math.cos(theta), math.sin(theta)
                vertices.append(
                    [
                        side * (hub + x * half),
                        axle * base + a * r * radius,
                        radius * (1 + b * r),
                        side * nx,
                        nr * a,
                        nr * b,
                        shade,
                        shade,
                        shade * (1.07 if k == 104 else 1.025),
                        k,
                        0,
                        0,
                    ]
                )
                return len(vertices) - 1

            def row(x, r, nx, nr, shade, material):
                return [
                    vertex(x, r, 2 * math.pi * i / n, nx, nr, shade, material)
                    for i in range(n)
                ]

            def band(ring):
                for a, b in pairwise(ring):
                    for i in range(n):
                        faces.extend(
                            [(a[i - 1], b[i - 1], b[i]), (a[i - 1], b[i], a[i])]
                        )

            def disk(x, r, shade):
                a = vertex(x, 0, 0, 1, 0, shade)
                ring = row(x, r, 1, 0, shade, 103)
                for i in range(n):
                    faces.append((a, ring[i - 1], ring[i]))

            tyre = [
                (-0.92, 1, -0.22, 0.975, 0.04),
                (0.75, 1, 0.23, 0.973, 0.046),
                (0.998, 0.921, 0.94, 0.341, 0.078),
                (0.977, rim - 0.013, 1, 0, 0.047),
            ]
            if far:
                tyre.pop(2)
            band([row(*spec, 104) for spec in tyre])
            band(
                [
                    row(0.99, rim, 0.96, 0.28, 0.73, 103),
                    row(0.99, rim - 0.064, 0.96, -0.28, 0.40, 103),
                ]
            )
            disk(0.73, rim, 0.113)
            disk(1.0, 0.16, 0.43)
            for j in range(spokes):
                phi = 2 * math.pi * j / spokes
                w = 0.153 if slot == 2 else 0.107
                a = vertex(0.95, 0.142, phi - 0.42, 1, 0, 0.33)
                b = vertex(0.95, 0.142, phi + 0.42, 1, 0, 0.48)
                c = vertex(0.977, rim - 0.026, phi + w, 0.96, -0.28, 0.7)
                d = vertex(0.977, rim - 0.026, phi - w, 0.96, -0.28, 0.59)
                faces.extend([(a, b, c), (c, d, a)])
                if not far and slot != 2:
                    a = vertex(0.967, 0.245, phi + 0.075, 1.0, 0, 0.42)
                    b = vertex(0.967, 0.245, phi + 0.282, 1.0, 0, 0.54)
                    c = vertex(0.99, rim - 0.035, phi + 0.26, 0.98, -0.20, 0.55)
                    d = vertex(0.99, rim - 0.035, phi + 0.193, 0.98, -0.20, 0.63)
                    faces.extend([(a, b, c), (c, d, a)])
    return np.array(vertices), np.array(faces)


def fixtures(slot):
    # Since all glazing is opaque at traffic distance, give the centre brake
    # lamp a surface on the outside, following the angle of the rear window.
    vertices, faces = [], []

    def quad(a, b, c, d, material, shade):
        j = len(vertices)
        for p in (a, b, c, d):
            vertices.append([*p, 0, -1, 0, *shade, material, 0, 0])
        faces.extend([(j, j + 1, j + 2), (j + 2, j + 3, j)])

    y, z, slope, width = [
        (-1.901, 1.148, 2.41, 0.157),
        (-1.816, 1.158, 2.53, 0.162),
        (-2.009, 1.096, 2.23, 0.183),
        (-1.724, 1.441, 1.06, 0.254),
    ][slot]
    quad(
        (-width, y, z),
        (width, y, z),
        (width, y + 0.019 * slope, z + 0.019),
        (-width, y + 0.019 * slope, z + 0.019),
        7,
        (0.206, 0.038, 0.032),
    )
    # The W212 filament groups sit deep inside the original multi-layer lens.
    # Preserve their distinct bands on a single swept surface for traffic.
    if slot == 2:
        section = [
            (0.457, -2.508, 0.838),
            (0.535, -2.493, 0.876),
            (0.632, -2.478, 0.906),
            (0.711, -2.439, 0.919),
            (0.779, -2.387, 0.919),
            (0.823, -2.274, 0.910),
            (0.85, -2.155, 0.896),
        ]
        for side in (-1, 1):
            for p, q in pairwise(section):
                for lo, hi, m in [
                    (0.773, 0.796, 6),
                    (0.802, 0.828, 7),
                    (0.844, 0.88, 7),
                ]:

                    def point(v, t, side=side):
                        x, y, top = v
                        return (
                            side * x,
                            y,
                            min(top, 0.773 + (top - 0.773) * (t - 0.773) / 0.107),
                        )

                    quad(
                        point(p, lo),
                        point(q, lo),
                        point(q, hi),
                        point(p, hi),
                        m,
                        (0.51, 0.033, 0.026),
                    )
        for side in (-1, 1):

            def led(x, y, z, side=side):
                return (side * x, y, z)

            quad(
                led(0.625, 2.064, 0.592),
                led(0.715, 2.033, 0.606),
                led(0.714, 2.011, 0.660),
                led(0.625, 2.041, 0.656),
                10,
                (0.74, 0.79, 0.84),
            )
            quad(
                led(0.704, 1.979, 0.709),
                led(0.802, 1.868, 0.748),
                led(0.804, 1.836, 0.767),
                led(0.701, 1.948, 0.731),
                8 if side < 0 else 9,
                (0.47, 0.37, 0.25),
            )
    if slot == 1:
        # The cabin is removed for opaque glazing. Restore the B-pillars
        # between the two original side glass meshes.
        for side in (-1, 1):
            section = [(0.780, 1.004), (0.701, 1.204), (0.65, 1.307), (0.594, 1.423)]
            for (u, h), (v, k) in pairwise(section):

                def edge(x, y, z, side=side):
                    return (x * side, y, z)

                quad(
                    edge(u, -0.355, h),
                    edge(u, -0.094, h),
                    edge(v, -0.094, k),
                    edge(v, -0.355, k),
                    0,
                    (0.037, 0.045, 0.048),
                )
    # Small unbranded licence panels. Keep the Camry registration already
    # present in the source, printed as geometry in both LODs.
    if slot != 1:
        trims = {
            0: [(-2.329, 0.781, 0.212, -0.04), (2.231, 0.525, 0.204, 0.046)],
            2: [(-2.502, 0.789, 0.227, -0.117), (2.301, 0.404, 0.222, 0.147)],
            3: [(-2.061, 0.961, 0.227, 0), (2.211, 0.655, 0.227, 0)],
        }
        for y, z, w, slope in trims[slot]:

            def patch(x, h, width, height, d, col, y=y, z=z, slope=slope):
                def pt(a, b):
                    return (a, y + math.copysign(d, y) - slope * b, z + b)

                quad(
                    pt(x - width, h - height),
                    pt(x + width, h - height),
                    pt(x + width, h + height),
                    pt(x - width, h + height),
                    19,
                    col,
                )

            ink = (0.1, 0.12, 0.14)
            patch(0, 0, w, 0.049, 0, (0.83, 0.82, 0.79))
            patch(-w * 0.91, 0, w * 0.075, 0.049, 0.0015, (0.057, 0.286, 0.23))
            for j in range(7):
                x = (-0.64 + j * 0.223 + 0.087 * (j > 2)) * w
                patch(x, -0.006, 0.009, 0.021, 0.002, ink)
                patch(x + 0.011, (-1) ** j * 0.012 - 0.005, 0.008, 0.006, 0.002, ink)
    return np.array(vertices), np.array(faces)


def assemble(parts):
    import meshoptimizer as m

    base = 0
    verts, indices = [], []
    for points, tri in parts:
        verts.append(points)
        indices.append(tri + base)
        base += len(points)
    v = np.vstack(verts).astype("<f4")
    # Binary-fraction precision lets ZIP compress the direct GPU layout.
    scales = np.array([2048] * 3 + [128] * 3 + [64] * 3 + [1] * 3)
    v[:] = np.rint(v * scales) / scales
    f = np.vstack(indices).astype("<u4")
    a, b, c = v[f, :3].transpose(1, 0, 2)
    f = f[np.linalg.norm(np.cross(b - a, c - a), axis=1) > 1e-9]
    ix = np.ascontiguousarray(f.ravel(), "<u4")
    out = np.empty_like(ix)
    m.optimize_vertex_cache(out, ix, vertex_count=len(v))
    _, first, remap = np.unique(out, return_index=True, return_inverse=True)
    order = np.argsort(first)
    v = v[out[first[order]]]
    idx = np.argsort(order)[remap.ravel()].astype("<u4")
    return struct.pack("<II", len(v), len(idx)) + v.tobytes() + idx.tobytes()


NEAR = {
    0: 2960,
    1: 6970,
    2: 75,
    3: 1420,
    5: 220,
    6: 240,
    7: 220,
    8: 140,
    9: 140,
    10: 240,
    12: 185,
    13: 128,
    14: 124,
    16: 190,
    19: 90,
}
FAR = {
    0: 468,
    1: 1540,
    2: 18,
    3: 139,
    5: 40,
    6: 56,
    7: 52,
    8: 34,
    9: 34,
    10: 65,
    12: 49,
    13: 27,
    14: 28,
    16: 36,
    19: 16,
}


def bake(slot, v, f, far):
    parts = []
    for group, budget in (FAR if far else NEAR).items():
        if slot == 3 and group == 19:
            continue  # Remove the raised lettering on the Rover number plates.
        ids = f[v[f[:, 0], 9] == group]
        if not len(ids):
            continue
        if group in (6, 7, 8, 9, 10):
            # Protect signal groups at both ends. A single error threshold
            # over the whole model can eliminate an entire smaller emitter.
            centre = v[ids, :3].mean(1)
            if group in (8, 9):
                regions = np.sign(centre[:, 1]) * (np.abs(centre[:, 1]) > 1.5)
            else:
                regions = np.sign(centre[:, 0]) * (np.abs(centre[:, 0]) > 0.35)
            count = len(np.unique(regions))
            for region in np.unique(regions):
                parts.append(
                    simplify(
                        v, ids[regions == region], group, max(15, budget // count), far
                    )
                )
        else:
            if far and slot in (2, 3) and group in (0, 3):
                # Remove fine, unresolvable trim below the distance changeover.
                a, b, c = v[ids, :3].transpose(1, 0, 2)
                area = np.linalg.norm(np.cross(b - a, c - a), axis=1)
                # At the distant scale a 3cm triangle projects below a pixel.
                ids = ids[area > (0.0013 if group == 0 else 0.00065)]
            if group == 19:
                budget = max(budget, len(ids))
            parts.append(simplify(v, ids, group, budget, far))
    parts.append(fixtures(slot))
    parts.append(wheels(slot, far))
    return assemble(parts)


def verify(raw):
    offset = 0
    for i in range(8):
        v, f, offset = unpack(raw, offset)
        assert f.max() < len(v) and np.isfinite(v).all()
        assert np.all(v[f[:, 0], 9:10] == v[f, 9])
        assert np.all(np.abs(np.linalg.norm(v[:, 3:6], axis=1) - 1.0) < 0.022)
        assert {1, 6, 7, 8, 9, 10, 12, 13, 14, 103, 104} <= set(v[:, 9])
        assert set(v[:, 9]) <= set(NEAR) | {103, 104}
        assert len(f) <= (16000 if i < 4 else 5000)
        a, b, c = v[f, :3].transpose(1, 0, 2)
        assert np.all(np.linalg.norm(np.cross(b - a, c - a), axis=1) > 1e-9)
        assert np.all(np.isfinite(a + b + c))
        assert v[:, 2].min() >= -0.002 and v[:, 2].min() <= 0.002
        assert v[:, 2].max() >= 1.40 and np.abs(v[:, :3]).max() < 2.70
        for side in (-1, 1):
            for end in (-1, 1):
                q = v[(v[:, 0] * side > 0) & (v[:, 1] * end > 0)]
                assert np.sum(q[:, 9] == 104) >= 24
                assert np.sum(q[:, 9] == 103) >= 24
                # Brake bars and blinkers must survive simplification on
                # both sides and not get pruned just on the low-detail mesh.
                corners = q[(np.abs(q[:, 1]) > 1.5) & (np.abs(q[:, 0]) > 0.35)]
                assert np.any(corners[:, 9] == (8 if side < 0 else 9))
                assert np.any(corners[:, 9] == (10 if end > 0 else 7))
                wheel = q[q[:, 9] >= 100]
                x, y, z = HUB[i % 4]
                radii = np.hypot(wheel[:, 1] - y * end, wheel[:, 2] - z)
                assert abs(radii.max() - z) < 0.001
                assert abs(np.mean(wheel[wheel[:, 9] == 104, 0]) - side * x) < 0.095
        print(i, len(v), "vertices", len(f), "triangles")
    assert offset == len(raw)
    assert len(zlib.compress(raw, 9)) <= 1_100_000
    print("bytes", len(raw), "deflate", len(zlib.compress(raw, 9)))


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--check", action="store_true")
    parser.add_argument("--output", type=Path, default=ROOT / "traffic.bin")
    args = parser.parse_args()
    if args.check:
        verify(args.output.read_bytes())
    else:
        meshes = [None] * 8
        for slot in range(4):
            v, f = fleet(slot)
            for lod in range(2):
                meshes[slot + lod * 4] = bake(slot, v, f, bool(lod))
        raw = b"".join(meshes)
        verify(raw)
        args.output.write_bytes(raw)
