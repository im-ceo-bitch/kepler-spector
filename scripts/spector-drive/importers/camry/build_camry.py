"""Convert a licensed source GLB for the SPECTOR Drive build pipeline.
NYPD Toyota Camry by Suzanne Studio, BlenderKit royalty-free license.
https://www.blenderkit.com/asset-gallery-detail/113a1553-9cbc-4d8a-a90c-3555a5da0e73/
https://www.blenderkit.com/docs/licenses/licensing-faq/
gltf file ID 71ac3811-b53c-4abf-bfcc-852536688867. Use gltf, not gltf_godot.
Use only a legally obtained copy of the source asset. No redistribution of
the standalone mesh, source data or unprotected intermediate output.
Dependencies: DracoPy==2.2.0 fast-simplification==0.2.0 embreex==4.4.0.post1 numpy scipy
Usage: python build_camry.py source.glb camry.bin
"""

import hashlib
import json
import struct
import sys
from pathlib import Path

import DracoPy
import numpy as np
from embreex.mesh_construction import TriangleMesh
from embreex.rtcore_scene import EmbreeScene
from scipy.sparse import coo_matrix
from scipy.sparse.csgraph import connected_components
from scipy.spatial import cKDTree
from scipy.spatial.transform import Rotation

from fast_simplification import simplify


def bv(i):
    m = d["bufferViews"][i]
    a = m.get("byteOffset", 0)
    return blob[a : a + m["byteLength"]]


def tree(j, m):
    nd = d["nodes"][j]
    t = np.eye(4)
    if "matrix" in nd:
        t = np.array(nd["matrix"]).reshape(4, 4).T
    else:
        if "rotation" in nd:
            t[:3, :3] = Rotation.from_quat(nd["rotation"]).as_matrix()
        if "translation" in nd:
            t[:3, 3] = nd["translation"]
        if "scale" in nd:
            t[:3, :3] = t[:3, :3] * np.array(nd["scale"])[None, :]
    tx = m @ t
    if "mesh" in nd:
        for p in d["meshes"][nd["mesh"]]["primitives"]:
            ext = p["extensions"]["KHR_draco_mesh_compression"]
            x = DracoPy.decode(bv(ext["bufferView"]))
            v = x.points @ tx[:3, :3].T + tx[:3, 3]
            nn = x.normals @ np.linalg.inv(tx[:3, :3])
            nn /= np.maximum(np.linalg.norm(nn, axis=1)[:, None], 1e-7)
            yield j, v, nn, x.faces, p["material"]
    for k in nd.get("children", []):
        yield from tree(k, tx)


def geos():
    for rt in d["scenes"][d["scene"]]["nodes"]:
        yield from tree(
            rt,
            np.array(
                [
                    [1.0, 0.0, 0.0, 0.0],
                    [0.0, 0.0, -1.0, 0.0],
                    [0.0, 1.0, 0.0, 0.0],
                    [0.0, 0.0, 0.0, 1.0],
                ]
            ),
        )


def components(v, f):
    # welded by position
    _, p = np.unique(np.rint(v * 10000).astype(int), axis=0, return_inverse=True)
    p = p.ravel()
    n = p.max() + 1
    a = coo_matrix(
        (np.ones(f.size, dtype="b"), (p[f.ravel()], p[np.roll(f, 1, axis=1).ravel()])),
        shape=(n, n),
    )
    _, ids = connected_components(a, False)
    comp = ids[p[f[:, 0]]]
    return comp


def ambient(v, faces):
    # Deterministic cosine sampling around the split normal; exclude clear
    # parts, lenses and emissive internals from occlusion receivers.
    k = v[:, 9].astype(int)
    scene = EmbreeScene()
    _mesh = TriangleMesh(scene, np.ascontiguousarray(v[:, :3]), faces.astype("i"))
    count = 64
    i = np.arange(count)
    angle = 2.39996323 * i
    r = ((i + 0.5) / count) ** 0.5
    xyz = np.stack(
        (r * np.cos(angle), r * np.sin(angle), np.sqrt(1 - r * r)), axis=1
    ).astype("f")
    eligible = ~np.isin(k, [2, 5, 6, 7, 8, 9, 10, 12, 13, 14, 17, 18, 19])
    ids = np.flatnonzero(eligible)
    for start in range(0, len(ids), 1792):
        rows = ids[start : start + 1792]
        normal = v[rows, 3:6]
        up = np.zeros_like(normal)
        up[:, 2] = 1.0
        up[abs(normal[:, 2]) > 0.9] = [0, 1, 0]
        axis = unit(np.cross(normal, up))
        frame = np.stack((axis, np.cross(normal, axis), normal), axis=1)
        dirs = (xyz @ frame).reshape(-1, 3)
        o = (v[rows, :3] + normal * 0.0022).repeat(count, axis=0)
        t = scene.run(o, dirs, query="DISTANCE").reshape(-1, count)
        t = np.clip(t, 0.0, 1.0)
        body = k[rows] == 1
        reach = np.where(body, 0.082, np.where(k[rows] == 15, 0.26, 0.16))
        strength = np.select(
            [body, k[rows] == 15, k[rows] == 104], [0.32, 0.68, 0.29], default=0.50
        )
        occlusion = (np.maximum(0, 1 - t / reach[:, None]) / (1 + t * 16)).mean(axis=1)
        v[rows, 6:9] *= (1 - strength * occlusion)[:, None]


X0 = 0.001805
HALF_WB = 1.3875
HALF_TRACK = 0.75955
RADIUS = 0.331
HALF_RAW = 1.57902812
SCALE = HALF_WB / HALF_RAW
VX = []
IX = []
paint = [234, 235, 236]
trim = [26, 27, 31]
chrome = [191, 196, 205]
colors = {
    5: [104, 10, 18],
    6: [128, 18, 17],
    7: [182, 29, 19],
    8: [170, 99, 34],
    9: [170, 99, 34],
    10: [208, 216, 241],
    12: [43, 52, 62],
    13: [42, 52, 62],
    14: [48, 58, 68],
    16: chrome,
    17: [181, 209, 219],
    18: [163, 7, 9],
}


def metric(v, nn, wheel):
    """Map the source rig to metres, +Y forwards, +Z up. Return inverse-transposed normals."""
    q = v.copy()
    x, y, z = q.T
    x[:] = X0 - x
    y[:] = -y - HALF_RAW
    if wheel:
        side = np.sign(x.mean())
        axle = np.sign(y.mean())
        sx = 0.795
        sy = sz = RADIUS / 0.3703014
        x[:] = (x - side * 0.84393) * sx + side * HALF_TRACK
        y[:] = (y - axle * HALF_RAW) * sy + axle * HALF_WB
        z[:] = (z - 0.3765046) * sz + RADIUS
        scale = np.array([-sx, -sy, sz])
    else:
        sx = 0.90
        sz = 0.91
        # Apply a separate scale to the overhangs, outside the axle envelopes.
        sxtra = (4.805 - (1.054 + 4.15748) * SCALE) / (1.054 + 4.15748 - 4.10)
        sy = SCALE + sxtra * (abs(y) > 2.05)
        x[:] *= sx
        y[:] = y * SCALE + np.sign(y) * np.maximum(abs(y) - 2.05, 0) * sxtra
        z[:] = (z - 0.00620324) * sz
        scale = np.stack(np.broadcast_arrays(-sx, -sy, sz), axis=1)
    no = nn / scale
    no /= np.linalg.norm(no, axis=1)[:, None]
    return q, no


def append(q, no, f, K, c=None, t=None):
    if len(f) == 0:
        return
    if c is None:
        c = colors[K]
    color = np.broadcast_to(np.asarray(c, dtype=float), q.shape) / 255.0
    if t is None:
        t = np.zeros((len(q), 2))
    i, fi = np.unique(f.ravel(), return_inverse=True)
    vc = np.column_stack((q[i], no[i], color[i], np.full(len(i), K), t[i]))
    fi = fi.reshape(-1, 3)
    index = sum(len(v) for v in VX)
    VX.append(vc)
    IX.append(fi + index)


def unit(a):
    return a / np.maximum(1e-12, np.linalg.norm(a, axis=-1, keepdims=True))


def reduce_mesh(q, no, f, target, tire=False):
    """Reduce dense honeycomb, tread and calipers, retaining the body and wheel silhouette."""
    if tire:
        _, idx, inv = np.unique(
            np.rint(q * 1e5).astype(int), axis=0, return_index=True, return_inverse=True
        )
        f = inv.ravel()[f]
        q = q[idx]
        no = no[idx]
    pts, fs = simplify(q.copy(), f.astype("i"), target_count=target, agg=7)
    dist, i = cKDTree(q).query(pts, k=5)
    nn = no[i]
    # Interpolate shading only among nearby samples from the same side.
    weights = np.maximum(0, (nn * nn[:, :1, :]).sum(axis=2)) / (dist**2 + 1e-11)
    norm = unit((weights[:, :, None] * nn).sum(axis=1))
    if tire:
        axle = np.sign(pts[:, 1].mean()) * HALF_WB
        r = pts[:, 1:] - [axle, RADIUS]
        r = unit(r) * np.minimum(RADIUS, np.linalg.norm(r, axis=1)[:, None])
        pts[:, 1:] = r + [axle, RADIUS]
    return pts, norm, fs


def panels(q, no, f):
    # Reconstruct continuous normals on broad painted panels. Preserve hard
    # folds by splitting vertices at a face-normal discontinuity.
    a, b, c = q[f].transpose(1, 0, 2)
    fn = np.cross(b - a, c - a)
    normal = unit(fn)
    area = np.linalg.norm(fn, axis=1)
    fv = f.ravel()
    face = np.arange(len(f)).repeat(3)
    p = q[fv]
    tree = cKDTree(p)
    near = tree.query_ball_point(p, r=0.0028)
    source = np.repeat(np.arange(len(fv)), [len(s) for s in near])
    nbr = np.concatenate(near)
    d = np.sum(normal[face[source]] * normal[face[nbr]], axis=1)
    weight = np.clip((d - 0.57) / 0.34, 0.0, 1.0) * area[face[nbr]] ** 0.63
    smooth = np.zeros_like(p)
    np.add.at(smooth, source, normal[face[nbr]] * weight[:, None])
    n = unit(smooth)
    reference = no[fv]
    align = (n * reference).sum(axis=1)
    n = unit(n + reference * np.clip(align, 0.0, 1.0)[:, None] * 0.115)
    n[align < -0.5] = reference[align < -0.5]
    n[np.linalg.norm(n, axis=1) < 0.99] = reference[np.linalg.norm(n, axis=1) < 0.99]
    return p, n, np.arange(len(fv)).reshape(-1, 3)


def plate(q, front):
    # An original fictional fleet ID on a slightly inclined two-tone insert.
    s = 1 if front else -1
    z = 0.397 if front else 0.807
    slope = 0.124
    y = s * np.max(s * q[:, 1] + slope * (q[:, 2] - z))
    a = np.array([0.0, y, z])
    b = np.array([-s, 0.0, 0.0])
    c = np.array([0.0, -s * slope, 1.0])
    n = unit(np.array([0.0, s, slope]))
    dark = [26, 30, 36]

    def band(x, h, w, H, depth, rgb):
        corners = np.array(
            [
                a + b * (x + u * w) + c * (h + v * H) + n * depth
                for u, v in [(-0.5, -0.5), (0.5, -0.5), (0.5, 0.5), (-0.5, 0.5)]
            ]
        )
        append(
            corners,
            np.broadcast_to(n, (4, 3)),
            np.array([[0, 1, 2], [0, 2, 3]]),
            19,
            rgb,
        )

    band(0.0, 0.0, 0.307, 0.145, 0.001, [229, 228, 215])
    band(-0.127, 0.0, 0.040, 0.145, 0.002, [13, 90, 72])
    band(-0.127, 0.0, 0.021, 0.006, 0.003, [242, 240, 233])
    for x in [-0.083, 0.128]:
        for h in [-0.056, 0.056]:
            band(x, h, 0.009, 0.008, 0.002, dark)
    for tx, text in [(-0.057, "S"), (0.021, "0"), (0.092, "1")]:
        for seg in {"S": "acdfg", "0": "abcdef", "1": "bc"}[text]:
            px, pz, w, h = {
                "a": (0, 0.035, 0.049, 0.011),
                "b": (0.019, 0.018, 0.011, 0.036),
                "c": (0.019, -0.018, 0.011, 0.036),
                "d": (0, -0.035, 0.049, 0.011),
                "e": (-0.019, -0.018, 0.011, 0.036),
                "f": (-0.019, 0.018, 0.011, 0.036),
                "g": (0, 0, 0.049, 0.011),
            }[seg]
            band(tx + px, pz, w, h, 0.002, dark)


def rims(q, no, f):
    side = np.sign(q[:, 0].mean())
    y, z = (q[:, 1:] - [np.sign(q[:, 1].mean()) * HALF_WB, RADIUS]).T
    radial = np.hypot(y, z)
    face = radial[f].mean(axis=1)
    flank = side * no[f, 0].mean(axis=1)
    cap = face < 0.034
    bolt = (face >= 0.034) & (face < 0.052)
    machined = (flank > 0.67) & (face > 0.055)
    c = np.empty((len(f), 3))
    c[:] = [78, 83, 91]
    c[machined] = [151, 156, 165]
    c[face > 0.233] = [175, 180, 190]
    c[bolt] = [85, 87, 93]
    c[cap] = [51, 54, 61]
    for color in np.unique(c, axis=0):
        append(q, no, f[np.all(c == color, axis=1)], 103, color)


def model():
    for j, v, nn, f, m in geos():
        if j in (24, 32, 36, 37):
            continue  # remove lightbar, mounts and marque badges
        q, no = metric(v, nn, j >= 47)
        if j == 16:
            q, no, f = reduce_mesh(q, no, f, 14200)
        if j in (48, 53, 58, 63):
            q, no, f = reduce_mesh(q, no, f, 9300, tire=True)
        if j in (67, 70, 73, 76):
            q, no, f = reduce_mesh(q, no, f, 1300)
        if j in (6, 7, 8, 12, 13, 19, 28, 30, 31, 34, 38, 39, 40):
            q, no, f = panels(q, no, f)

        def part(K, c=None, q=q, no=no, f=f):
            append(q, no, f, K, c)

        if j in (0, 5):
            part(0, trim)
            plate(q, j == 5)
        elif j in (1, 17, 42):
            comp = components(v, f)
            ids, counts = np.unique(comp, return_counts=True)
            for cl, num in zip(ids, counts):
                fs = f[comp == cl]
                idx = np.unique(fs)
                x, y, z = v[idx].mean(axis=0)
                turn = 8 if x > X0 else 9
                if j == 1:
                    # Factory left and right clusters share a mesh. Component size
                    # and centre resolve the bulbs on this hash-checked revision.
                    if num == 624:
                        vc = v[fs].mean(axis=1)
                        bulb = (vc[:, 2] > 0.96) & (abs(vc[:, 0] - X0) < 0.868)
                        append(q, no, fs[bulb], 7)
                        append(q, no, fs[~bulb], 5)
                    else:
                        K = (
                            6
                            if num == 388 or (num == 76 and z > 0.97)
                            else turn
                            if z < 0.94
                            else 7
                        )
                        append(q, no, fs, K)
                elif j == 17:
                    if num == 382 or (num in (40, 80) and abs(x) > 0.8 and z > 0.6):
                        append(q, no, fs, turn)
                    elif num in (40, 80, 164):
                        append(q, no, fs, 10)
                    elif num == 252:
                        append(q, no, fs, 3, [46, 49, 57])
                    elif num == 370:
                        append(q, no, fs, 3, [103, 110, 122])
                    else:
                        append(q, no, fs, 16)
                else:
                    K = 12 if abs(x) > 0.1 else 14 if y < -1 else 13
                    t = np.zeros((len(q), 2))
                    t[idx, 0] = np.clip(0.5 + q[idx, 0] / np.ptp(q[idx, 0]), 0, 1)
                    t[idx, 1] = (q[idx, 1].max() - q[idx, 1]) / np.ptp(q[idx, 1])
                    if K == 14:
                        t[idx, 1] = 1.0 - t[idx, 1]
                    append(q, no, fs, K, t=t)
        elif j == 2:
            part(18)
        elif j == 23:
            part(17)
        elif j in (6, 8, 12, 13, 19, 28, 30, 31, 34, 38, 40):
            part(1, paint)
        elif j in (7, 11, 33, 39):
            part(16, [139, 144, 154])
        elif j == 29:
            part(2, chrome)
        elif j in (4, 9, 10, 14, 20, 21, 22, 35):
            c = {
                20: [47, 45, 45],
                22: [96, 99, 108],
                35: [82, 76, 71],
                21: [111, 110, 106],
            }.get(j, [39, 38, 38])
            part(15, c)
        elif j == 15:
            part(3, [91, 96, 99]) if m == 16 else part(0, [12, 11, 11])
        elif j in (16, 25):
            part(3, [70, 72, 77])
        elif j == 26 and m == 28:
            part(16, chrome)
        elif j == 27:
            part(16, [154, 161, 168])
        elif j in (47, 52, 57, 62):
            part(103, [85, 84, 84])
        elif j in (48, 53, 58, 63):
            part(104, [26, 26, 26])
        elif j in (49, 54, 59, 64):
            rims(q, no, f)
        elif j in (67, 70, 73, 76):
            part(200, [59, 59, 62])
        else:
            part(0, trim)


def save(path):
    """Write the unprotected intermediate, never a standalone distributable asset."""
    v = np.concatenate(VX).astype("<f4")
    f = np.concatenate(IX).astype("<u4")
    # Merge only identical attributes (UV seams and creases stay split).
    key = np.rint(
        v * np.array([1e6] * 3 + [1e4] * 3 + [1e3] * 3 + [1] * 1 + [1e5] * 2)
    ).astype(np.int32)
    _, idx, inv = np.unique(key, axis=0, return_index=True, return_inverse=True)
    v = v[idx]
    f = inv.ravel()[f].astype("<u4")
    a, b, c = v[f, :3].transpose(1, 0, 2)
    cross = np.cross(b - a, c - a)
    keep = np.linalg.norm(cross, axis=1) > 1e-10
    f = f[keep]
    cross = cross[keep]
    flip = np.sum(cross * v[f, 3:6].sum(axis=1), axis=1) < 0
    f[flip] = f[flip, ::-1]
    glass = np.isin(v[f[:, 0], 9], [12, 13, 14, 17, 18])
    f = f[np.argsort(glass, kind="stable")]
    ambient(v, f[~np.isin(v[f[:, 0], 9], [12, 13, 14, 17, 18])])
    assert np.isfinite(v).all()
    assert np.allclose(np.linalg.norm(v[:, 3:6], axis=1), 1)
    assert np.all(np.ptp(v[f, 9], axis=1) == 0)
    assert np.min(v[:, 6:9]) >= 0 and np.max(v[:, 6:9]) <= 1
    print(
        "Vertices",
        len(v),
        "Triangles",
        len(f),
        "Bounds",
        v[:, :3].min(axis=0),
        v[:, :3].max(axis=0),
    )
    with open(path, "wb") as file:
        file.write(struct.pack("<II", len(v), f.size))
        file.write(v.tobytes())
        file.write(f.tobytes())


def main():
    global d, blob
    if len(sys.argv) != 3:
        raise SystemExit(__doc__)
    b = Path(sys.argv[1]).read_bytes()
    if (
        hashlib.sha256(b).hexdigest()
        != "223eae6fadeaffc70e7ff5572d3f26326eadc82108bf3b574dfdcdb1cc4dccf3"
    ):
        raise SystemExit("Unsupported GLB revision")
    n = struct.unpack_from("<I", b, 12)[0]
    d = json.loads(b[20 : 20 + n])
    blob = b[28 + n :]
    model()
    save(sys.argv[2])


if __name__ == "__main__":
    main()
