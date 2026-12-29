#!/usr/bin/env python3
"""Product 03: read-only fixtures for place cards and entrance identities.

python3 -B scripts/check_card_scenes.py [--backend ../spector-backend]
    [--index-root ../Debug/Spector/Resources/SpectorAtlas]

Checks the local data behind four Labs scenes and additional real POIs.
Coordinates are projected from the source, never from an Apple or Google map.
A point in a vector tile does not establish visibility, access or stopping rights.
"""
import argparse
from collections import Counter, defaultdict
from contextlib import closing
import gzip
import hashlib
from itertools import zip_longest
import json
import math
from pathlib import Path
import sqlite3

from check_address_scenes import (
    ATLAS, VISION, SA, UZ, KSA, DISPLAY_SHA, CASES, compare_backend, inspect_scene, require,
)
from verify_map_language import fields, varint

# A nearby building is a separate QA fixture, not the address of the camera.
# (card ID, category, title, source layers at the card point, number of site entrance rows)
SITES = {
    SA: {
        "riyadh": ("way:1298959133", "address", "Prince Muhammad Bin Abdulaziz Rd, Al Olaya, 4114",
                   ("buildings", "addresses"), 0),
        "ruh": ("way:80575197", "airport", "Terminal 1", ("buildings", "places"), 0),
        "terminal_4": ("way:80575203", "airport", "Terminal 4", ("buildings", "places"), 7),
        "hilton": ("way:334204107", "hotel", "Hilton Riyadh Hotel & Residences", ("places",), 1),
        "narcissus": ("way:1380326963", "hotel", "فندق نارسيس", ("buildings", "places"), 1),
        "pampa": ("0073a194-5697-45c9-a8b5-48ca7ce2bfd7", "restaurant", "Pampa Grill", ("overture_places",), 0),
        "amr": ("way:330086856", "address", "Amr Bin Umaia Azzamri Road, 7054", ("buildings", "addresses"), 2),
    },
    UZ: {
        "tashkent": ("way:44865278", "address", "Zarafshan ko'chasi, 24", ("buildings", "addresses"), 1),
        "house": ("relation:13068899", "address", "Fidoiylar ko'chasi, 29", ("buildings", "addresses"), 1),
        "palace": ("relation:7746525", "hotel", "City Palace", ("places",), 1),
        "safar": ("000221d2-3c63-4320-9555-66e8ac43d8af", "hotel", "Safar Hotel", ("overture_places",), 0),
        "many_doors": ("way:32133588", "address", "18", ("buildings", "addresses"), 16),
    },
}
# Relationships without a parent card cannot be treated as verified site selections.
ORPHANS = {
    SA: {("way:330157670", "node:14061011128")},
    UZ: {("relation:8339113", "node:3532643593"), ("way:102931996", "node:6441883311")},
    KSA: set(),
}
DOOR_CASES = {
    "tashkent": {("node:2482228949", "main_entrance", 1)},
    "house": {("node:8990335511", "entrance", 1)},
    "hilton": {("node:14411698500", "main_entrance", 0)},
    "narcissus": {("node:14429136628", "main_entrance", 0)},
    "palace": {("node:3925351086", "main_entrance", 1)},
    "amr": {("node:14060887993", "entrance", 0), ("node:3370529349", "entrance", 0)},
}


def connect(path):
    db = sqlite3.connect(path.resolve().as_uri() + "?mode=ro&immutable=1", uri=True)
    db.execute("PRAGMA query_only=ON")
    return closing(db)


def compare_index(source, index):
    for table, order in [("cards", "rid"), ("doors", "site_id,id"), ("terms", "term,card"), ("metadata", "name")]:
        sql = f"SELECT * FROM {table} ORDER BY {order}"
        require(all(a == b for a, b in zip_longest(source.execute(sql), index.execute(sql))),
                f"Debug and bundled {table} differ")


def project(lon, lat):
    n = 1 << 16
    return ((lon + 180) * n / 360, (1 - math.asinh(math.tan(math.radians(lat))) / math.pi) * n / 2)


def features(db, x, y, layers):
    row = db.execute("SELECT tile_data FROM tiles WHERE zoom_level=16 AND tile_column=? AND tile_row=?",
                     (x, 65535 - y)).fetchone()
    if not row:
        return
    for layer in fields(gzip.decompress(row[0]), 3):
        name = next(fields(layer, 1)).decode()
        if name not in layers:
            continue
        extent = next(fields(layer, 5), 4096)
        names = [key.decode() for key in fields(layer, 3)]
        values = [next(fields(value, 1), b"").decode() for value in fields(layer, 4)]
        for feature in fields(layer, 2):
            attrs = {}
            for sequence in fields(feature, 2):
                offset = 0
                while offset < len(sequence):
                    key, offset = varint(sequence, offset)
                    value, offset = varint(sequence, offset)
                    attrs[names[key]] = values[value]
            key = "source_id" if name == "overture_places" else "osm_id"
            yield name, attrs.get(key), attrs, feature, extent


def verify_points(db):
    # Check every Overture POI, local OSM hotel and airport and every distinct
    # door coordinate. Site identity comes exclusively from the doors table.
    grouped = defaultdict(dict)
    for identity, lon, lat, source in db.execute("""
        SELECT id,lon,lat,source FROM cards WHERE source LIKE '%Overture%' OR kind IN ('hotel','airport')
        UNION ALL SELECT DISTINCT id,lon,lat,'door' FROM doors"""):
        x, y = project(lon, lat)
        layer = "overture_places" if "Overture" in source else "places"
        grouped[int(x), int(y)][layer, identity] = (x, y, source)
    counts = Counter()
    for (col, row), pending in grouped.items():
        # A few directory coordinates round onto a tile boundary. Try adjacent
        # tiles with the same exact ID, never proximity-based identity.
        for dx, dy in [(0, 0)] + [(i, j) for i in (-1, 0, 1) for j in (-1, 0, 1) if i or j]:
            if not pending:
                break
            for layer, identity, tags, feature, extent in features(db, col + dx, row + dy, {"places", "overture_places"}):
                if (layer, identity) not in pending:
                    continue
                x, y, source = pending.pop((layer, identity))
                if source == "door":
                    require(tags["class"] == "mapped_entrance", f"Not an entrance {identity}")
                elif layer == "overture_places":
                    require(tags["source_attribution"] == source, f"Provider mismatch {identity}")
                geom = next(fields(feature, 4))
                command, pos = varint(geom, 0)
                a, pos = varint(geom, pos)
                b, pos = varint(geom, pos)
                require(next(fields(feature, 3)) == 1 and command == 9 and pos == len(geom), f"Not a point {identity}")
                u, v = (a >> 1) ^ -(a & 1), (b >> 1) ^ -(b & 1)
                # Allow MVT quantization and seven-decimal-place index rounding.
                error = max(abs((x - col - dx) * extent - u), abs((y - row - dy) * extent - v))
                require(error <= 0.6, f"Coordinate mismatch {identity}")
                counts["entrance" if source == "door" else layer] += 1
        require(not pending, f"Missing MVT point(s) {list(pending)[:3]}")
    return dict(counts)


def site_fixture(db, key, spec):
    identity, kind, name, layers, expected = spec
    card = db.execute("""
        SELECT kind,title,lon,lat,number,phone,website,hours,address_text
        FROM cards WHERE id=?""", (identity,)).fetchone()
    require(card and card[:2] == (kind, name), f"Card mismatch {key}")
    _, _, lon, lat, number, phone, website, hours, text = card
    if key in ("hilton", "palace", "safar", "pampa"):
        require(phone and website, f"Missing contact fields {key}")
    if key == "palace":
        require(hours == "24/7", "Changed source hours")
    if key in ("pampa", "safar"):
        require(text and number is None, f"Directory text was promoted to a mapped house {key}")
    x, y = project(lon, lat)
    found = {layer: attrs for layer, item, attrs, _, _ in features(db, int(x), int(y), layers) if item == identity}
    require(set(layers) == found.keys(), f"Tile identity mismatch {key}")
    if "addresses" in found:
        require(found["addresses"]["number"] == number, f"Number mismatch {key}")
    doors = set(db.execute("SELECT id,kind,linked FROM doors WHERE site_id=?", (identity,)))
    require(len(doors) == expected, f"Entrance count mismatch {key}")
    if key in DOOR_CASES:
        require(doors == DOOR_CASES[key], f"Entrance identity mismatch {key}")
    return {"id": identity, "title": name, "layers": layers, "entrances": len(doors),
            "road_links": sum(linked for _, _, linked in doors)}


def coverage(db, region):
    key = region["id"]
    expected = region["counts"]
    require(db.execute("SELECT count(*) FROM cards").fetchone()[0] == expected["cards"], f"Missing cards {key}")
    doors = db.execute("""SELECT d.id,d.site_id,d.kind,d.linked,c.kind FROM doors d
                           LEFT JOIN cards c ON c.id=d.site_id""").fetchall()
    require(len(doors) == expected["doors"], f"Missing entrance links {key}")
    require({(s, i) for i, s, _, _, k in doors if not k} == ORPHANS[key], f"Orphan set changed {key}")
    require(all(t in ("main_entrance", "entrance") and (k or not link) for _, _, t, link, k in doors),
            f"Invalid entrance type or orphan with road evidence {key}")
    shared = {i for i, n in Counter(d[0] for d in doors).items() if n > 1}
    require(shared == ({"node:5919410873"} if key == UZ else set()), f"Changed shared entrance set {key}")
    stats = {"cards": expected["cards"], "door_rows": len(doors), "unique_doors": len(set(d[0] for d in doors)),
             "orphan_rows": len(ORPHANS[key]), "shared_doors": len(shared),
             "indexed_parents": len({s for _, s, _, _, k in doors if k}),
             "road_links": sum(d[3] for d in doors)}
    if key != KSA:
        stats["points_matched"] = verify_points(db)
        require(stats["points_matched"]["entrance"] == stats["unique_doors"], f"Missing entrance MVT IDs {key}")
        for kind in ["hotel", "restaurant", "airport"]:
            counts = db.execute("""SELECT count(*), count(NULLIF(trim(phone),'')), count(NULLIF(trim(website),'')),
                                        count(NULLIF(trim(hours),'')), count(NULLIF(trim(address_text),''))
                                   FROM cards WHERE kind=?""", (kind,)).fetchone()
            stats[kind] = dict(zip(("total", "phone", "website", "hours", "directory_address"), counts))
            stats[kind]["with_entrances"] = len({s for _, s, _, _, k in doors if k == kind})
    return stats


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--backend", type=Path, help="Optional read-only Labs and Maps checkout")
    parser.add_argument("--index-root", type=Path, help="Optional tile-free Debug SpectorAtlas directory")
    args = parser.parse_args()
    raw = (VISION / "display.json").read_bytes()
    require(hashlib.sha256(raw).hexdigest() == DISPLAY_SHA, "Unexpected display revision")
    display = json.loads(raw)
    atlas = (ATLAS / "atlas.json").read_bytes()
    require(hashlib.sha256(atlas).hexdigest() == display["base_atlas_sha256"], "Unexpected Atlas revision")
    regions = json.loads(atlas)["regions"]
    pins = {r["id"]: r["archive_sha256"] for r in regions}
    report = {"labs": compare_backend(args.backend, pins) if args.backend else None,
              "debug_index_compared": args.index_root is not None, "regions": {}, "fixtures": {}, "cameras": {}}
    for region in regions:
        key = region["id"]
        path = ATLAS / key / "map.mbtiles"
        sha = hashlib.sha256()
        with path.open("rb") as data:
            for block in iter(lambda: data.read(1024 * 1024), b""):
                sha.update(block)
        require(sha.hexdigest() == region["mbtiles_sha256"], f"Changed source file {key}")
        with connect(path) as db:
            report["regions"][key] = coverage(db, region)
            for name, spec in SITES.get(key, {}).items():
                report["fixtures"][name] = site_fixture(db, name, spec)
            for scene in display["scenes"]:
                if scene["region"] != key or scene["id"] not in CASES:
                    continue
                info = inspect_scene(db, scene, region["maxzoom"])
                name = scene["id"]
                anchor = "airport" if name == "ruh" else "address"
                candidate = info["nearest_points_only"][anchor]
                require(candidate["id"] == SITES[key][name][0], f"Changed scene reference {name}")
                report["cameras"][name] = {"feature": info["feature"], "label": info["label"],
                                            "independent_fixture_m": candidate["approx_m"]}
            if args.index_root:
                with connect(args.index_root / key / "map.mbtiles") as index:
                    compare_index(db, index)
    require(report["cameras"].keys() == CASES.keys(), "Missing camera")
    print(json.dumps(report, ensure_ascii=False, indent=2))


if __name__ == "__main__":
    main()
