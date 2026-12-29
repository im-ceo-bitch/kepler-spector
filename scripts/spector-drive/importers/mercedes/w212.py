"""Bake Peter_D's Mercedes-Benz W212 GLB for Spector Drive.
See W212-credits.txt for exact original GLB and attribution.
Dependencies: Python 3.12, numpy, scipy, Pillow, meshoptimizer==0.2.30a0.
"""

import io, sys, struct, json
from functools import lru_cache
import numpy as np
from PIL import Image
from scipy.spatial.transform import Rotation


def read(name):
    with open(name, "rb") as f:
        m, v, n, size = struct.unpack("<4s3I", f.read(16))
        assert m == b"glTF" and f.read(4) == b"JSON"
        d = json.loads(f.read(size))
        size, kind = struct.unpack("<I4s", f.read(8))
        assert kind == b"BIN\x00"
        data = f.read(size)
        assert size == len(data)
        return d, data


def unit(a):
    return a / np.maximum(1e-8, np.linalg.norm(a, axis=-1, keepdims=True))


def accessor(i):
    a = d["accessors"][i]
    b = d["bufferViews"][a["bufferView"]]
    typ = np.dtype({5126: "<f4", 5123: "<u2", 5125: "<u4"}[a["componentType"]])
    dim = {"SCALAR": 1, "VEC3": 3, "VEC2": 2, "VEC4": 4}[a["type"]]
    return np.ndarray(
        (a["count"], dim),
        dtype=typ,
        buffer=blob,
        offset=b.get("byteOffset", 0) + a.get("byteOffset", 0),
        strides=(b.get("byteStride", dim * typ.itemsize), typ.itemsize),
    )


def meshes(i, world):
    n = d["nodes"][i]
    t = np.eye(4)
    if "matrix" in n:
        t = np.array(n["matrix"]).reshape(4, 4).T
    else:
        t[:3, :3] = Rotation.from_quat(
            n.get("rotation", [0.0, 0.0, 0.0, 1.0])
        ).as_matrix() * n.get("scale", [1] * 3)
        t[:3, 3] = n.get("translation", [0] * 3)
    w = world @ t
    if "mesh" in n:
        for p in d["meshes"][n["mesh"]]["primitives"]:
            a = p["attributes"]
            points = accessor(a["POSITION"]) @ w[:3, :3].T + w[:3, 3]
            normals = unit(accessor(a["NORMAL"]) @ np.linalg.inv(w[:3, :3]))
            uv = accessor(a["TEXCOORD_0"])
            f = accessor(p["indices"]).astype("uint32").reshape(-1, 3)
            if np.linalg.det(w[:3, :3]) < 0:
                f = f[:, ::-1].copy()
            yield (
                n["name"].replace("mesh_", "").split("_mat_")[0],
                p["material"],
                points,
                normals,
                uv,
                f,
            )
    for j in n.get("children", []):
        yield from meshes(j, w)


def walk():
    for i in d["scenes"][d.get("scene", 0)]["nodes"]:
        yield from meshes(
            i,
            np.array(
                [[1.0, 0, 0, 0], [0, 0, -1, -0.0481019], [0, 1, 0, -0.000069], [0, 0, 0, 1.0]]
            ),
        )


@lru_cache(maxsize=4)
def image(n):
    b = d["bufferViews"][d["images"][d["textures"][n]["source"]]["bufferView"]]
    s = b.get("byteOffset", 0)
    with Image.open(io.BytesIO(blob[s : s + b["byteLength"]])) as im:
        return np.array(im.convert("RGBA"))


def sample(tex, uv):
    pix = image(tex)
    h, w = pix.shape[:2]
    xy = uv * np.array([w, h]) - 0.5
    p = np.floor(xy).astype("int32")
    a, b = (xy - p).T[:, :, None]
    x, y = p.T
    return (
        (1 - b) * ((1 - a) * pix[y % h, x % w] + a * pix[y % h, (x + 1) % w])
        + b * ((1 - a) * pix[(y + 1) % h, x % w] + a * pix[(y + 1) % h, (x + 1) % w])
    ) / 255.0


def load(path):
    global d, blob
    d, blob = read(path)


# Choose a K separately on each independent reflector and light bar. The
# headlamp has a clear cover in mat_glass and optical inserts in lights_glass.
from scipy.sparse.csgraph import connected_components
from scipy.sparse import coo_matrix


def islands(p, f):
    _, mapping = np.unique(p.round(5), axis=0, return_inverse=True)
    mapping = mapping.ravel()
    e = mapping[f]
    idx = e.ravel()
    nc, label = connected_components(
        coo_matrix(
            (np.ones(len(idx)), (idx, np.roll(e, 1, axis=1).ravel())),
            shape=(mapping.max() + 1,) * 2,
        ),
        directed=False,
    )
    return label[e[:, 0]]


def bake(n, m, p, norm, u, f):
    mat = d["materials"][m]
    pbr = mat["pbrMetallicRoughness"]
    albedo = pbr.get("baseColorTexture", {}).get("index")
    texcoord = np.zeros_like(u)
    if albedo is None:
        rgb = np.tile([0.937, 0.938, 0.942], (len(p), 1))
    else:
        # Bias boundary samples a fraction of a texel into each UV chart.
        base = sample(albedo, u)[:, :3]
        index = f.ravel()
        count = np.maximum(1, np.bincount(index, minlength=len(p)))[:, None]
        centroid = u[f].mean(axis=1)
        inward = (
            np.stack(
                [np.bincount(index, np.repeat(c, 3), minlength=len(p)) for c in centroid.T],
                axis=1,
            )
            / count
            - u
        )
        bias = inward * np.minimum(
            0.22,
            0.96
            / image(albedo).shape[0]
            / np.maximum(1e-9, np.linalg.norm(inward, axis=1, keepdims=True)),
        )
        rgb = 0.34 * base + 0.66 * sample(albedo, u + bias)[:, :3]
    if "occlusionTexture" in mat:
        ao = sample(mat["occlusionTexture"]["index"], u)[:, :1]
        strength = {9: 0.09, 4: 0.21, 12: 0.30, 13: 0.42, 3: 0.18, 1: 0.16, 14: 0.15}.get(m, 0.10)
        rgb *= 1.0 - strength * (1.0 - np.sqrt(ao))
    kinds = np.full(len(f), [200, 0, 12, 0, 3, 5, 15, 15, 15, 1, 17, 18, 103, 104, 0, 15][m])
    if m == 0:
        if "Disk" in n:
            kinds[:] = 103
            rgb *= 0.69
        elif n == "BrakeRR":
            # Source contains an extra off-axis rotor joined into the caliper.
            # Keep only the actual caliper and compensate for that node's z drift.
            lab = islands(p, f)
            kinds[lab != np.bincount(lab).argmax()] = -1
            p[:, 2] += 0.015
    elif m == 1:
        rgb *= 0.50
    elif m == 2:
        center = p[f].mean(1)
        if n == "Body":
            kinds[center[:, 1] < 0] = 13
            kinds[(center[:, 1] > 0) & (center[:, 1] < 1.5)] = 14
            kinds[center[:, 1] >= 1.5] = 17
            texcoord[:, 0] = 0.5 + p[:, 0] / 1.27
            texcoord[:, 1] = np.where(
                p[:, 1] < 0, (-p[:, 1] - 1.33) / 0.70, (p[:, 1] - 0.214) / 0.659
            )
            np.clip(texcoord, 0, 1, out=texcoord)
        else:
            kinds[np.abs(center[:, 0]) > 0.91] = 17
    elif m == 3:
        if n in ("DoorFL", "DoorFR"):
            center = p[f].mean(1)
            kinds[
                (np.abs(center[:, 0]) > 0.925)
                & (center[:, 2] > 0.95)
                & (norm[f].mean(1)[:, 1] < -0.88)
            ] = 2
    elif m in (5, 10, 11):
        lab = islands(p, f)
        for j in np.unique(lab):
            sel = lab == j
            vi = np.unique(f[sel])
            pt = p[vi]
            x, y, z = pt.mean(0)
            turn = 8 if x < 0 else 9
            if y > 0:
                if n.startswith("Door"):
                    k = turn
                elif m == 10:
                    # Clear projector lens and amber front indicator LED optics.
                    k = turn if 140 <= sel.sum() <= 185 else 17
                else:
                    k = turn if sel.sum() <= 30 and abs(x) > 0.63 else 10
                    if k == 10:
                        rgb[vi] = rgb[vi] * 0.80
            elif m == 10:
                k = 18
            elif m == 11:
                k = 17
            elif abs(x) < 0.39:
                k = 7
            elif z < 0.775:
                if n == "Trunk":
                    k = 16
                    rgb[vi] *= 0.76
                else:
                    k = turn
                    rgb[vi] = np.maximum(rgb[vi] * 0.85, [0.43, 0.38, 0.31])
            else:
                k = 5 if np.ptp(pt[:, 2]) > 0.12 else (7 if z > 0.838 else 6)
                rgb[vi] = np.maximum(rgb[vi], [0.50, 0.013, 0.011])
            kinds[sel] = k
    elif m == 13:
        rgb = rgb * 0.92 + 0.008
    return np.clip(rgb, 0, 1), kinds, texcoord


# Relative budgets per material. Optimise on XYZ + split normals + colour,
# preserving lamp islands and full-precision original positions.
ratios = [
    0.28,
    0.34,
    0.66,
    0.32,
    0.47,
    0.69,
    0.11,
    0.09,
    0.12,
    0.65,
    0.52,
    0.39,
    0.55,
    0.68,
    0.10,
    0.045,
]


def simplify(p, norm, rgb, m, f):
    import meshoptimizer as meshopt
    import ctypes
    from meshoptimizer.simplifier import lib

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
    if len(f) < 30:
        return f
    pts = np.ascontiguousarray(p, "<f4")
    idx = np.ascontiguousarray(f.ravel(), "<u4")
    attrs = np.ascontiguousarray(np.c_[norm, rgb], "<f4")
    weights = np.array([0.19, 0.19, 0.19, 0.08, 0.08, 0.08], dtype="<f4")
    result = np.empty_like(idx)
    goal = max(15, int(len(f) * ratios[m]) * 3)
    err = [
        0.009,
        0.008,
        0.002,
        0.006,
        0.003,
        0.002,
        0.019,
        0.018,
        0.020,
        0.0025,
        0.0015,
        0.0025,
        0.0028,
        0.0018,
        0.024,
        0.023,
    ][m]
    options = meshopt.SIMPLIFY_ERROR_ABSOLUTE | meshopt.SIMPLIFY_PRUNE
    out = meshopt.simplify_with_attributes(
        result,
        idx,
        pts,
        attrs,
        weights,
        target_index_count=goal,
        target_error=err,
        options=options,
    )
    return result[:out].reshape(-1, 3)


def additions(parts):
    def surface(P, N, col, k, uv=None):
        nr, nc = P.shape[:2]
        i = np.arange((nr - 1) * nc).reshape(nr - 1, nc)[:, :-1].flatten()
        f = np.vstack([np.c_[i, i + 1, i + nc], np.c_[i + 1, i + nc + 1, i + nc]])
        p = P.reshape(-1, 3)
        n = unit(N.reshape(-1, 3))
        rgb = np.broadcast_to(col, P.shape).reshape(-1, 3)
        T = np.zeros((len(p), 2)) if uv is None else uv.reshape(-1, 2)
        a, b, c = p[f].transpose(1, 0, 2)
        flip = np.sum(np.cross(b - a, c - a) * n[f].sum(1), axis=1) < 0
        f[flip] = f[flip, ::-1]
        return np.c_[p, n, rgb, np.full(len(p), k), T], f

    for end in (-1, 1):
        # Interpolate the *original* gently curved number plate housings.
        def plate(width, height, depth, kind):
            s, t = np.meshgrid(
                np.array([0.0, *np.linspace(0.11065, 0.88935, 23), 1.0]),
                [0.0, 0.1917, 0.50, 0.8083, 1.0],
            )
            x = -end * (s - 0.5) * width
            z = (0.40206 if end > 0 else 0.79375) + (0.5 - t) * height
            if end > 0:
                y = np.interp(
                    abs(x),
                    [0, 0.06587, 0.13599, 0.20272, 0.24482],
                    [2.28471, 2.28314, 2.27910, 2.27393, 2.2701],
                )
            else:
                y = -np.interp(
                    abs(x),
                    [0, 0.06976, 0.13978, 0.20652, 0.24867],
                    [2.4798, 2.4791, 2.47708, 2.47408, 2.47185],
                ) + 0.068 * (z - 0.79375)
            y += end * depth
            yhat = np.full_like(x, end)
            return surface(
                np.dstack([x, y, z]),
                np.dstack([x * 0.34, yhat, yhat * (0.0 if end > 0 else -0.068)]),
                [0.96, 0.95, 0.92],
                kind,
                np.clip(
                    np.dstack(
                        [0.5 + (s - 0.5) * width / 0.373, 0.5 + (t - 0.5) * height / 0.0555]
                    ),
                    0.0,
                    1.0,
                )
                if kind == 11
                else None,
            )

        yield plate(0.479, 0.090, 0.003, 11)
        for side in (-1, 1):
            # The authored car has a hollow shell. Line the arch to occlude the road
            # through gaps between the tyre and the inside of the fender.
            angle, v = np.meshgrid(np.linspace(-0.37, np.pi + 0.37, 41), [0.0, 1.0])
            r = 0.358 + 0.041 * np.cos(angle) ** 2
            x = side * (0.63 + v * 0.244)
            y = end * 1.432468 + r * np.cos(angle)
            z = 0.32932 + r * np.sin(angle)
            yield surface(
                np.dstack([x, y, z]),
                np.dstack([x * 0, -np.cos(angle), -np.sin(angle)]),
                [0.032, 0.031, 0.033],
                0,
            )
            back, fan = surface(
                np.dstack(
                    [
                        side * (0.626 + v * 0.004),
                        end * 1.432468 + v * r * np.cos(angle),
                        0.32932 + v * r * np.sin(angle),
                    ]
                ),
                np.dstack([x, x * 0, x * 0]),
                [0.034, 0.034, 0.037],
                0,
            )
            yield back, fan[len(fan) // 2 :]
    # An opening door has two rolled edges. Preserve the thin occlusion line
    # between them after decimation, using cross-sections of the original.
    for door, limit, top in [("DoorFL", -1, 0.923), ("DoorFL", 1, 0.908), ("DoorRL", -1, 0.952)]:
        p, f = parts[door]
        edges = p[np.vstack([f[:, [0, 1]], f[:, [1, 2]], f[:, [2, 0]]])]
        edges = edges[(edges[:, 0, 0] < -0.79) & (edges[:, 0, 2] < edges[:, 1, 2])]
        res = []
        for z in np.linspace(0.306, top, 74):
            a, b = edges[(edges[:, 0, 2] <= z) & (edges[:, 1, 2] > z)].transpose(1, 0, 2)
            pts = a + (b - a) * ((z - a[:, 2]) / (b[:, 2] - a[:, 2]))[:, None]
            target = pts[np.argmax(limit * pts[:, 1]), 1]
            if door == "DoorRL" and target > -0.9:
                continue
            local = pts[abs(pts[:, 1] - target) < 0.009]
            x = -np.min(local[:, 0])
            res.append((x + 0.0018, target, z))
        path = np.array(res)
        from scipy.ndimage import median_filter, gaussian_filter1d

        smooth = median_filter(path[:, :2], size=(5, 1), mode="nearest")
        path[:, :2] = gaussian_filter1d(smooth, 0.62, axis=0, mode="nearest")
        path[:, 0] += 0.0011
        for side in [-1, 1]:
            x, y, z = path.T[:, None, :]
            X = side * (x + np.zeros((2, 1)))
            Y = y + np.array([[-0.0018], [0.0018]]) * np.hypot(1, np.gradient(y[0], z[0]))
            Z = z + np.zeros_like(Y)
            yield surface(
                np.dstack([X, Y, Z]), np.dstack([X, Y * 0, Y * 0]), [0.38, 0.37, 0.37], 0
            )


def build(path, dest):
    load(path)
    parts = {}
    vs = []
    fs = []
    count = 0
    stats = np.zeros((16, 2), int)
    for name, m, p, norm, u, f in walk():
        if m in [0, 12, 13] and p[0, 1] > 0:
            p[:, 2] -= 0.000234
        if m == 9 and name in ("DoorFL", "DoorRL"):
            parts[name] = (p, f)
        rgb, kinds, texcoords = bake(name, m, p, norm, u, f)
        stats[m, 0] += len(f)
        for k in np.unique(kinds):
            if k < 0:
                continue
            group = f[kinds == k]
            used, local = np.unique(group, return_inverse=True)
            local = local.reshape(-1, 3)
            reduced = simplify(p[used], norm[used], rgb[used], m, local)
            if len(reduced) == 0:
                continue
            f2 = used[reduced]
            a, b, c = np.transpose(p[f2], (1, 0, 2))
            cross = np.cross(b - a, c - a)
            sign = np.sum(cross * norm[f2].sum(1), axis=1)
            f2[sign < 0] = f2[sign < 0, ::-1]
            f2 = f2[np.linalg.norm(cross, axis=1) > 1e-10]
            used, local = np.unique(f2, return_inverse=True)
            row = np.c_[p[used], norm[used], rgb[used], np.full(len(used), k), texcoords[used]]
            vs.append(row)
            fs.append(local.reshape(-1, 3) + count)
            count += len(row)
            stats[m, 1] += len(f2)
    for row, local in additions(parts):
        vs.append(row)
        fs.append(local + count)
        count += len(row)
    v = np.vstack(vs).astype("<f4")
    f = np.vstack(fs).astype("<u4")
    print("source, game triangles", stats, stats.sum(0))
    print("raw", len(v), "vertices", len(f), "triangles", v.nbytes + f.nbytes + 8, "bytes")
    print("min/max", v.min(0), v.max(0))
    fk = v[f[:, 0], 9]
    for k in np.unique(fk):
        print(int(k), np.sum(fk == k))
    assert np.isfinite(v).all() and max(abs(np.linalg.norm(v[:, 3:6], axis=1) - 1)) < 0.001
    assert np.all(v[f, 9] == fk[:, None])
    transparent = np.isin(fk, [12, 13, 14, 17, 18])
    f = np.vstack([f[~transparent], f[transparent]])
    with open(dest, "wb") as out:
        out.write(struct.pack("<II", len(v), f.size))
        out.write(v.tobytes())
        out.write(f.tobytes())


if __name__ == "__main__":
    build(sys.argv[1], sys.argv[2])
