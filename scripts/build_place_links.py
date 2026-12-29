#!/usr/bin/env python3
"""Product 03. Offline hints from measured OSM footprints and mapped POI points.
Rebuild with --write. Without it, compare with the packaged version.
No geocoding, nearest-neighbour joins or server access. Python 3.10+.
"""
import argparse
from collections import defaultdict
from contextlib import closing
import gzip
import hashlib
import json
import math
import re
import sqlite3

from verify_map_language import ATLAS, RES, fields, varint

OUT = RES / "SpectorPlaces/footprints.json"


def require(ok, reason):
    if not ok:
        raise ValueError(reason)


def rings(data):
    # MVT delta coordinates are cumulative over all rings of a feature.
    pos = x = y = 0
    ring = []
    while pos < len(data):
        key, pos = varint(data, pos)
        cmd, count = key & 7, key >> 3
        require(0 < count <= 100000, 'command count')
        if cmd == 7:
            require(count == 1 and len(ring) >= 3, 'incomplete polygon')
            yield ring
            ring = []
        else:
            require((cmd == 1 and not ring and count == 1) or (cmd == 2 and ring), 'line command')
            for _ in range(count):
                dx, pos = varint(data, pos)
                dy, pos = varint(data, pos)
                x += (dx >> 1) ^ -(dx & 1)
                y += (dy >> 1) ^ -(dy & 1)
                ring.append((x, y))
    require(not ring, 'unclosed ring')


def relation(x, y, shapes, margin):
    """0 outside, 1 inside, -1 boundary or insufficient precision."""
    inside = False
    for ring in shapes:
        x0, y0 = ring[-1]
        for x1, y1 in ring:
            dx, dy = x1 - x0, y1 - y0
            t = max(0, min(1, ((x - x0) * dx + (y - y0) * dy) / max(1, dx * dx + dy * dy)))
            if (x - x0 - t * dx) ** 2 + (y - y0 - t * dy) ** 2 <= margin ** 2:
                return -1
            if (y0 > y) != (y1 > y) and x < x0 + (y - y0) * dx / dy:
                inside = not inside
            x0, y0 = x1, y1
    return int(inside)


def buildings(blob):
    for layer in fields(gzip.decompress(blob), 3):
        if next(fields(layer, 1)) != b'buildings':
            continue
        extent = next(fields(layer, 5), 4096)
        require(extent == 4096, 'extent')
        keys = list(fields(layer, 3))
        names = [next(fields(v, 1), b'').decode() for v in fields(layer, 4)]
        for feature in fields(layer, 2):
            require(next(fields(feature, 3)) == 3, 'building layer must contain polygons')
            tags = next(fields(feature, 2))
            i, identity = 0, None
            while i < len(tags):
                k, i = varint(tags, i)
                v, i = varint(tags, i)
                if keys[k] == b'osm_id':
                    identity = names[v]
            require(identity and re.fullmatch(r'(way|relation):[1-9][0-9]*', identity), 'OSM ID')
            shape = list(rings(next(fields(feature, 4))))
            xs, ys = zip(*(p for r in shape for p in r))
            yield identity, shape, (min(xs), max(xs), min(ys), max(ys))


def groups(region):
    db = ATLAS / region["id"] / "map.mbtiles"
    with db.open('rb') as f:
        sha = hashlib.sha256()
        for part in iter(lambda: f.read(1 << 20), b''):
            sha.update(part)
    require(sha.hexdigest() == region['mbtiles_sha256'] and region['maxzoom'] == 16, 'atlas changed')
    n = 1 << 16
    with closing(sqlite3.connect(db.as_uri() + '?mode=ro&immutable=1', uri=True)) as con:
        queries = defaultdict(list)
        for uid, lon, lat in con.execute("""SELECT id,lon,lat FROM cards
            WHERE kind NOT IN ('address','road','settlement','transport','taxi_stand','airport','park') ORDER BY id"""):
            x = (lon + 180) * n / 360
            y = (1 - math.asinh(math.tan(math.radians(lat))) / math.pi) * n / 2
            u, v = 4096 * (x % 1), 4096 * (y % 1)
            # Ignore points within 1 m of a tile edge or a polygon boundary.
            margin = n * 4096 / (40075016.686 * math.cos(math.radians(lat)))
            if min(u, v, 4096 - u, 4096 - v) > margin:
                queries[int(x), n - 1 - int(y)].append((uid, u, v, margin))
        output = defaultdict(list)
        for (col, row), items in queries.items():
            tile = con.execute("SELECT tile_data FROM tiles WHERE zoom_level=16 AND tile_column=? AND tile_row=?",
                               (col, row)).fetchone()
            if not tile:
                continue
            matched = defaultdict(set)
            boundary = set()
            for building, shape, (west, east, north, south) in buildings(tile[0]):
                for uid, u, v, margin in items:
                    if west - margin <= u <= east + margin and north - margin <= v <= south + margin:
                        hit = relation(u, v, shape, margin)
                        if hit == -1:
                            boundary.add(uid)
                        if hit == 1:
                            matched[uid].add(building)
            for uid, choices in matched.items():
                if uid in boundary or len(choices) != 1 or uid in choices:
                    continue
                output[next(iter(choices))].append(uid)
        # Avoid a point becoming a child of a different building if it is itself
        # the ID of a parent polygon. No transitive inference.
        return {parent: sorted(k for k in members if k not in output)
                for parent, members in output.items() if any(k not in output for k in members)}


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--write', action='store_true')
    args = parser.parse_args()
    outer = [(0, 0), (100, 0), (100, 100), (0, 100)]
    hole = [(20, 20), (20, 40), (40, 40), (40, 20)]
    for x, y, status in [(30, 30, 0), (70, 80, 1), (1, 50, -1), (100, 70, -1), (150, 70, 0), (21, 28, -1)]:
        require(relation(x, y, [outer, hole], 2) == status, 'ring test')
    raw = (ATLAS / 'atlas.json').read_bytes()
    result = {"schema": 1, "atlas": hashlib.sha256(raw).hexdigest(), "regions": {}}
    for r in json.loads(raw)["regions"]:
        if not r["graph_sha256"]:
            continue
        hints = groups(r)
        result["regions"][r["id"]] = {"archive": r["archive_sha256"], "groups": hints}
        print(r["id"], len(hints), "footprints,", sum(map(len, hints.values())), "points, max", max(map(len, hints.values())))
    data = json.dumps(result, sort_keys=True, separators=(',', ':')).encode() + b'\n'
    if args.write:
        OUT.parent.mkdir(exist_ok=True)
        OUT.write_bytes(data)
    require(data == OUT.read_bytes(), 'rebuild and review hints')
    print('PASS', len(data), 'bytes', hashlib.sha256(data).hexdigest())


if __name__ == '__main__':
    main()
