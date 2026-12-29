"""Bake the HARFANG sample into SPECTOR Drive's uncooked car buffer.
See NOTICE.md for source and rights. Run in this directory with Python 3.11+
and NumPy, SciPy, Pillow. Does not require Blender or GLB interchange.
"""

import json
import struct
from itertools import pairwise
from pathlib import Path

import numpy as np
from PIL import Image
from scipy.spatial.transform import Rotation

D = Path(__file__).resolve().parent / "range-rover/car_rangerover"
d = json.loads((D / "scene_range.scn").read_text())


def mesh(path):
    b = path.read_bytes()
    off = 9
    assert b[:9] == b"HGFF \1\0\0\0"

    def take(w, fmt="<f4"):
        nonlocal off
        n = struct.unpack_from("<I", b, off)[0]
        arr = np.frombuffer(b, dtype=fmt, offset=off + 4, count=n * w).reshape(n, w)
        off += 4 + arr.nbytes
        return arr

    v = take(3)
    pol = take(2, "u1")
    indices = take(1, "<u4")
    norm = take(3)
    take(4)  # Skip the colour channel. Texture colours are sampled later.
    take(6)  # The game shader uses normals without a tangent basis.
    uv = take(2)
    assert pol[:, 0].sum() == len(indices)
    assert len(indices) == len(norm) == len(uv)
    return v, pol, indices.reshape(-1), norm, uv


def image(name):
    with Image.open(D / ("Car01_" + name + ".png")) as im:
        return np.asarray(im.convert("RGBA").convert("RGB"))


textures = {
    0: ("Body_Paint02_Albedo", "Body_ORM"),
    1: ("Parts_Albedo_Chrome", "Parts_chrome_ORM"),
    3: ("Interior_Albedo01", "Interior_ORM"),
    4: ("Wheel_Albedo02", "Wheel_ORM"),
}
tex = {k: tuple(image(x) for x in v) for k, v in textures.items()}


def sample(im, uv):
    h, w = im.shape[:2]
    x, y = np.moveaxis(uv * [w, h] - 0.5, -1, 0)
    i = np.floor(x).astype(int)
    j = np.floor(y).astype(int)
    s = (x - i)[..., None]
    t = (y - j)[..., None]
    return (
        ((1 - s) * im[j % h, i % w] + s * im[j % h, (i + 1) % w]) * (1 - t)
        + ((1 - s) * im[(j + 1) % h, i % w] + s * im[(j + 1) % h, (i + 1) % w]) * t
    ) / 255.0


def surface(i):
    t = d["transforms"][i]
    x, y, z = t["rot"]
    r = (
        Rotation.from_euler("YXZ", [y, x, z], degrees=True).as_matrix()
        if max(abs(x), abs(y), abs(z)) > 0.001 and i not in [4, 6, 40, 41]
        else np.eye(3)
    )
    q = np.array(t["pos"])
    if t["parent"] is not None:
        a, b = surface(t["parent"])
        return a @ r, a @ q + b
    # Native +X left, +Y up, -Z forward. Halfway between axles, tyres on the road.
    a = np.array([[-1, 0, 0], [0, 0, -1], [0, 1, 0]], float)
    return a @ r, a @ q + np.array([0, 0.03265380859, -0.00063056])


def split(tri):
    # Midpoint subdivision preserves panel geometry and discontinuities in the source UVs.
    a, b, c = tri.transpose(1, 0, 2)
    ab, bc, ca = (a + b) / 2, (b + c) / 2, (c + a) / 2
    return np.vstack(
        [
            np.stack(x, axis=1)
            for x in [(a, ab, ca), (ab, b, bc), (ca, bc, c), (ab, bc, ca)]
        ]
    )


def unit(a):
    return a / np.maximum(1e-12, np.linalg.norm(a, axis=-1, keepdims=True))


def bake(tri, m, name):
    if m in (0, 1, 4):
        tri = split(tri)
    # Further sample large triangles and the lamp assemblies to preserve fine texture details.
    if m == 0 or (m == 1 and name == "Body"):
        pts = tri[:, :, :3]
        wide = (
            np.max(np.linalg.norm(np.roll(pts, -1, axis=1) - pts, axis=2), axis=1)
            > 0.127
        )
        if m == 1:
            x, y, z = pts.mean(1).T
            wide |= ((y < -1.7) & (z > 0.965) & (z < 1.1) & (np.abs(x) > 0.58)) | (
                (y > 1.5) & (z > 0.82) & (z < 0.99) & (np.abs(x) > 0.43)
            )
        tri = np.concatenate([tri[~wide], split(tri[wide])])
    v = tri[:, :, :3]
    n = unit(tri[:, :, 3:6])
    uv = tri[:, :, 6:]
    t = np.zeros_like(uv)
    k = np.zeros(len(tri))
    center = v.mean(1)
    x, y, z = center.T
    w = np.abs(x)
    if m != 2:
        sample_uv = uv * 0.965 + uv.mean(1, keepdims=True) * 0.035
        col, orm = [sample(im, sample_uv) for im in tex[m]]
        base = col * (0.24 + 0.76 * np.sqrt(orm[:, :, :1]))
        c = col.mean(1)
        metal = orm.mean(1)[:, 2]
    if m == 0:
        k[:] = 1
        # Keep the original black roof and copper finish while suppressing UV edge bleed.
        orange = c[:, 0] > 0.47
        base[orange] = np.maximum(base[orange], np.array([0.64, 0.27, 0.03]))
        base[~orange] = np.minimum(base[~orange], 0.17)
    elif m == 1:
        k[metal > 0.59] = 3
        base[metal > 0.59] *= 0.71
        k[(metal < 0.25) & (c[:, 0] > 0.42)] = 19
        if name.startswith("BrakeDisc"):
            k[:] = 103
        if name.startswith("BrakeCaliper"):
            k[:] = 200
        if name.startswith("Door"):
            k[(w > 1) & (n.mean(1)[:, 1] < -0.68)] = 2
        if name == "Body":
            satin = ((y > 1.94) & (w < 0.452) & (z > 0.79) & (z < 0.95)) | (
                (y < -1.76) & (w < 0.72) & (z < 0.667)
            )
            base[satin] *= 0.51
            rear = (y < -1.68) & (z > 0.965) & (z < 1.091) & (w > 0.583)
            k[rear] = 5
            amber = np.where(x < 0, 8, 9)
            brake = rear & (w < 0.713) & (w > 0.607) & (z > 0.979) & (z < 1.077)
            turn = rear & (w > 0.731) & (z > 1.018)
            rim = brake & (np.hypot((w - 0.66) * 0.88, z - 1.026) > 0.033)
            k[brake] = 7
            k[rim] = 6
            k[turn] = amber[turn]
            red = (c[:, 0] > 0.25) & (c[:, 0] > 1.7 * c[:, 1]) & (y < -1.9)
            k[red & ~rear] = 5
            base[brake] = np.array([0.68, 0.057, 0.037])
            front = (y > 1.53) & (z > 0.835) & (z < 0.985) & (w > 0.445)
            proj = front & (w < 0.585) & (y > 1.918)
            core = proj & (np.hypot((w - 0.518) * 0.865, z - 0.891) < 0.044)
            k[core] = 10
            base[core] = [0.75, 0.81, 0.84]
            base[proj & ~core] *= 0.45
            turn = front & (w > 0.626) & (z > 0.886) & (z < 0.964) & (c[:, 0] > 0.33)
            k[turn] = amber[turn]
            fog = (
                (y > 1.95)
                & (z > 0.61)
                & (z < 0.645)
                & (w > 0.612)
                & (w < 0.76)
                & (c[:, 0] > 0.48)
            )
            k[fog] = 10
    elif m == 2:
        # Remove inner duplicate sheets. The SPECTOR shader shades back faces itself.
        side = np.full(len(k), name != "Glass") | ((z > 1.12) & (y < -1) & (w > 0.695))
        rear = (~side) & (y < -1.5) & (z > 1.16)
        front = (~side) & (y > 0) & (z > 1.06)
        k[:] = 17
        k[y < 0] = 18
        k[side] = 12
        k[rear] = 13
        k[front] = 14
        base = np.broadcast_to([0.08, 0.13, 0.17], n.shape).copy()
        t[rear, :, 0] = np.clip(v[rear, :, 0] / 1.30 + 0.5, 0, 1)
        t[rear, :, 1] = np.clip((1.473 - v[rear, :, 2]) / 0.218, 0, 1)
        nx, ny, nz = n.mean(1).T
        keep = np.select(
            [side, rear, front], [nx * x > 0, nz - ny > 0, ny + nz > 0], True
        )
        v, n, base, k, t = [a[keep] for a in (v, n, base, k, t)]
    elif m == 3:
        k[:] = 15
    elif m == 4:
        k[:] = 103
        # Tyre UV strip occupies the first 33 percent of the texture.
        tyre = uv.mean(1)[:, 1] < 0.333
        k[tyre] = 104
        t[tyre] = uv[tyre] % 1
        base[tyre] *= 0.69
        base[~tyre] *= 0.80
    return np.concatenate([v, n, base, np.tile(k[:, None, None], (1, 3, 1)), t], axis=2)


def plaques():
    # Small raised registration inserts with a silver perimeter and a custom stroked wordmark.
    # Local face coordinates are right/up as viewed standing at the bumper.
    for s, cy, cz in [(-1, -2.052, 0.961), (1, 2.202, 0.655)]:
        out = []

        def point(x, z, depth, s=s, cy=cy, cz=cz):
            return [-s * x, cy + s * depth, cz + z, 0, s, 0]

        def tri(a, b, c, color, mat, out=out):
            for v in [a, b, c]:
                out.append(v + list(color) + [mat, 0, 0])

        def polygon(ring, d, color, mat=0):
            p = [point(a, b, d) for a, b in ring]
            for j in range(1, len(p) - 1):
                tri(p[0], p[j], p[j + 1], color, mat)

        def panel(w, h, r, depth, color, mat):
            ring = []
            for a, b, t in [(1, 1, 0), (-1, 1, 0.5), (-1, -1, 1), (1, -1, 1.5)]:
                for k in range(5):
                    ang = (t + k / 8) * np.pi
                    ring.append(
                        (a * (w - r) + r * np.cos(ang), b * (h - r) + r * np.sin(ang))
                    )
            polygon(ring, depth, color, mat)
            if depth == 0:
                for i in range(len(ring)):
                    p = ring[i - 1]
                    q = ring[i]
                    edge = [
                        point(*q, 0),
                        point(*p, 0),
                        point(*p, -0.015),
                        point(*q, -0.015),
                    ]
                    norm = unit(
                        np.cross(
                            np.array(edge[1][:3]) - edge[0][:3],
                            np.array(edge[2][:3]) - edge[0][:3],
                        )
                    )
                    for j in edge:
                        j[3:6] = norm.tolist()
                    for a, b, c in [(0, 1, 2), (0, 2, 3)]:
                        tri(edge[a], edge[b], edge[c], color, mat)

        panel(0.259, 0.063, 0.015, 0, [0.025, 0.03, 0.04], 0)
        panel(0.253, 0.058, 0.012, 0.0015, [0.52, 0.52, 0.55], 3)
        panel(0.249, 0.054, 0.009, 0.003, [0.037, 0.044, 0.049], 0)
        for x in [-0.228, 0.228]:
            ring = [
                (x + 0.0047 * np.cos(t), 0.0047 * np.sin(t))
                for t in np.arange(12) * np.pi / 6
            ]
            polygon(ring, 0.0045, [0.50, 0.5, 0.51], 3)
        paths = {
            "S": [
                [
                    (0.98, 0.83),
                    (0.81, 1),
                    (0.17, 1),
                    (0, 0.86),
                    (0, 0.64),
                    (0.14, 0.54),
                    (0.86, 0.46),
                    (1, 0.36),
                    (1, 0.14),
                    (0.83, 0),
                    (0.17, 0),
                    (0, 0.14),
                ]
            ],
            "P": [
                [
                    (0, 0),
                    (0, 1),
                    (0.82, 1),
                    (1, 0.86),
                    (1, 0.65),
                    (0.82, 0.51),
                    (0, 0.51),
                ]
            ],
            "E": [[(1, 0), (0, 0), (0, 1), (1, 1)], [(0, 0.50), (0.87, 0.50)]],
            "C": [
                [
                    (1, 0.81),
                    (0.83, 1),
                    (0.20, 1),
                    (0, 0.82),
                    (0, 0.18),
                    (0.20, 0),
                    (0.83, 0),
                    (1, 0.19),
                ]
            ],
            "T": [[(0, 1), (1, 1)], [(0.5, 1), (0.5, 0)]],
            "O": [
                [
                    (0.21, 0),
                    (0, 0.18),
                    (0, 0.82),
                    (0.21, 1),
                    (0.79, 1),
                    (1, 0.82),
                    (1, 0.18),
                    (0.79, 0),
                    (0.21, 0),
                ]
            ],
            "R": [
                [
                    (0, 0),
                    (0, 1),
                    (0.82, 1),
                    (1, 0.86),
                    (1, 0.65),
                    (0.82, 0.51),
                    (0, 0.51),
                ],
                [(0.48, 0.51), (1, 0)],
            ],
        }
        for i, c in enumerate("SPECTOR"):
            for line in paths[c]:
                pts = np.array(line) * [0.034, 0.055] + [
                    (i - 3) * 0.057 - 0.017,
                    -0.0275,
                ]
                for p, q in pairwise(pts):
                    d = unit(q - p) * 0.0045
                    g = d[::-1] * [-1, 1]
                    polygon(
                        [
                            p - g - 0.66 * d,
                            q - g + 0.66 * d,
                            q + g + 0.66 * d,
                            p + g - 0.66 * d,
                        ],
                        0.005,
                        [0.96, 0.97, 0.99],
                        19,
                    )
        yield np.array(out, dtype="<f4").reshape(-1, 3, 12)


def convert():
    yield from plaques()
    for node in d["nodes"]:
        i, _, k = node["components"][:3]
        if i >= 43 or k >= 1e6:
            continue
        path = D / Path(d["objects"][k]["name"]).name
        v, p, ind, n, uv = mesh(path)
        a, b = surface(i)
        raw = np.column_stack([v[ind] @ a.T + b, n @ a.T, uv])
        starts = np.r_[0, np.cumsum(p[:-1, 0], dtype=int)]
        for mat in np.unique(p[:, 1]):
            f = np.vstack(
                [
                    starts[(p[:, 0] > k) & (p[:, 1] == mat), None]
                    + np.array([0, k - 1, k])
                    for k in range(2, int(p[:, 0].max()))
                ]
            )
            x, y, z = raw[f, :3].transpose(1, 0, 2)
            face = np.cross(y - x, z - x)
            bad = np.einsum("ij,ij->i", face, raw[f, 3:6].mean(1)) < 0
            f[bad] = f[bad, ::-1]
            tri = raw[f[np.linalg.norm(face, axis=1) > 1e-12]]
            yield bake(tri, mat, path.name[6:-9]).astype("<f4")


def write(path):
    raw = np.concatenate(list(convert())).reshape(-1, 12)
    assert np.isfinite(raw).all() and np.allclose(
        np.linalg.norm(raw[:, 3:6], axis=1), 1, atol=0.001
    )
    assert (np.ptp(raw[:, 9].reshape(-1, 3), axis=1) == 0).all()
    # Coalesce identical geometry with sub-LSB colour variations for compact storage.
    raw[:, 6:9] = np.round(raw[:, 6:9] * 255) / 255
    rows, idx = np.unique(raw, axis=0, return_inverse=True)
    print(
        "vertices",
        len(rows),
        "triangles",
        len(idx) // 3,
        "size",
        len(rows) * 48 + len(idx) * 4,
    )
    print(
        "materials",
        dict(
            zip(
                *[
                    a.tolist()
                    for a in np.unique(raw[::3, 9].astype(int), return_counts=True)
                ]
            )
        ),
    )
    print("bounds", rows[:, :3].min(0), rows[:, :3].max(0))
    out = Path(str(path) + ".tmp")
    out.write_bytes(
        struct.pack("<II", len(rows), len(idx))
        + rows.tobytes()
        + idx.astype("<u4").tobytes()
    )
    out.replace(path)


if __name__ == "__main__":
    write("rover.bin")
