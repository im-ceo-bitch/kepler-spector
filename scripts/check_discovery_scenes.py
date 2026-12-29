#!/usr/bin/env python3
"""Product 04. Independent spherical-distance fixtures for the four Labs scenes.

Use --backend for read-only Labs source comparisons, --index-root for the
stand-alone Debug index and --write to regenerate the small Swift test input.
The default invocation validates the stored input without writing anything.
Counts represent indexed place IDs, not verified establishments or taxi stops.
"""
import argparse
from collections import defaultdict, namedtuple
import hashlib
import json
from math import asin, cos, floor, radians, sin, sqrt
from pathlib import Path

from check_address_scenes import (
    ATLAS, VISION, CASES, DISPLAY_SHA, KSA, SA, UZ, compare_backend, inspect_index, inspect_scene, require,
)
from check_card_scenes import connect


FIXTURE = Path(__file__).with_name("discovery_scenes.json")
RADII = [1000, 3000, 10000]
NON_POI = {"address", "road", "settlement", "city", "town", "village", "hamlet"}
GROUPS = {
    "all": None,
    "coffee": {"cafe", "coffee_shop"},
    "food": {"restaurant", "fast_food_restaurant", "casual_eatery"},
    "hotel": {"hotel"},
    "fuel": {"gas_station"},
    "pharmacy": {"pharmacy_and_drug_store"},
    "worship": {"worship", "muslim_place_of_worship"},
    "airport": {"airport"},
    "shopping": {"shopping", "shopping_mall", "convenience_store", "fashion_and_apparel_store",
                 "hardware_home_and_garden_store", "electronics_store"},
    "health": {"hospital", "outpatient_care_facility", "dental_clinic"},
    "transport": {"transport", "taxi_stand"},
    "bank": {"bank_or_credit_union"},
    "park": {"park"},
}

Point = namedtuple("Point", "id kind name lon lat source aliases phone")


def metres(origin, point):
    lon, lat = origin
    a = (sin(radians(lat - point.lat) / 2) ** 2
         + cos(radians(lat)) * cos(radians(point.lat)) * sin(radians(lon - point.lon) / 2) ** 2)
    return 12_742_000 * asin(sqrt(min(1, a)))


def inside(region, center):
    x0, y0, x1, y1 = region["bounds"]
    return x0 <= center[0] <= x1 and y0 <= center[1] <= y1


def places(db, region):
    inspect_index(db, region)
    tags = ",".join(["?"] * len(NON_POI))
    rows = db.execute(f"""SELECT id,kind,title,lon,lat,source,aliases,phone
                         FROM cards WHERE kind NOT IN ({tags}) ORDER BY id""", sorted(NON_POI))
    data = [Point(*row) for row in rows]
    key = region["id"]
    require(len(data) == {SA: 9793, UZ: 6229, KSA: 0}[key], f"Changed POI count in {key}")
    require(len({p.id for p in data}) == len(data), f"Repeated ID in {key}")
    require(all(p.id and p.name and inside(region, (p.lon, p.lat)) for p in data), f"Invalid POI in {key}")
    return data


def overlaps(points):
    # Matching names, even aliases across providers, or shared coordinates
    # cannot establish identity. Count these cases without merging their doors.
    by_name = defaultdict(set)
    by_position = defaultdict(list)
    by_record = defaultdict(list)
    for p in points:
        for label in [p.name] + json.loads(p.aliases):
            if label.strip():
                by_name[label.casefold()].add(p)
        by_position[p.lon, p.lat].append(p)
        if p.phone:
            by_record[p.kind, p.name, p.lon, p.lat, p.phone].append(p)
    close = set()
    for same in by_name.values():
        osm = [p for p in same if p.source == "OpenStreetMap"]
        directory = [p for p in same if "Overture" in p.source]
        for a in osm:
            for b in directory:
                if metres((a.lon, a.lat), b) <= 50:
                    close.add((a.id, b.id))
    return {
        "same_coordinate_groups": sum(len(g) > 1 for g in by_position.values()),
        "same_kind_name_position_phone_groups": sum(len(g) > 1 for g in by_record.values()),
        "same_label_within_50m_across_providers_pairs": len(close),
    }


def examine(points, region, name):
    key, center = CASES[name][:2]
    require(region["id"] == key and inside(region, center), f"Wrong region for {name}")
    # Search exhaustively, independently of the app's SQL bounds or pagination.
    # Distances are rounded only for display. Preserve equal-distance ties by ID.
    ranked = sorted((metres(center, p), p) for p in points)
    groups, titles = {}, {}
    for group, kinds in GROUPS.items():
        hits = [(d, p) for d, p in ranked if d <= RADII[-1] and (kinds is None or p.kind in kinds)]
        counts = [sum(d <= r for d, _ in hits) for r in RADII]
        first = hits[0] if hits else None
        groups[group] = {
            "counts": counts,
            "id": first[1].id if first else None,
            "metres": floor(first[0] + 0.5) if first else None,
        }
        titles[group] = {"title": first[1].name, "distance_m": round(first[0], 3)} if first else None
    if name == "ruh":
        # Four unrelated businesses share a position inside Terminal 1.
        same = [p for d, p in ranked if d < 1000 and p.id in {
            "3db8fde2-d611-43c0-ac63-118dd775ba31", "53994754-d896-4576-9e5f-11e76c19f7ce",
            "64d83573-622f-4531-90f6-472cf9eeb35a", "969250c6-f929-4f52-8320-cd1d219fc398",
        }]
        require(len({p.name for p in same}) == 4 and len({(p.lon, p.lat) for p in same}) == 1,
                "RUH shared point changed")
        require(groups["all"]["id"] == "way:80575197", "Terminal 1 lost its distance ordering")
    return {"region": key, "lat": center[1], "lon": center[0], "groups": groups}, titles


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--backend", type=Path)
    parser.add_argument("--index-root", type=Path)
    parser.add_argument("--write", action="store_true")
    args = parser.parse_args()
    raw = (VISION / "display.json").read_bytes()
    require(hashlib.sha256(raw).hexdigest() == DISPLAY_SHA, "Unexpected display release")
    display = json.loads(raw)
    atlas = (ATLAS / "atlas.json").read_bytes()
    require(hashlib.sha256(atlas).hexdigest() == display["base_atlas_sha256"], "Unexpected atlas")
    regions = json.loads(atlas)["regions"]
    pins = {r["id"]: r["archive_sha256"] for r in regions}
    require(set(pins) == {SA, UZ, KSA}, "Unexpected regions")
    report = {"labs": compare_backend(args.backend, pins) if args.backend else None,
              "debug_index_compared": args.index_root is not None, "regions": {}, "nearest": {}}
    scenes = {}
    for region in regions:
        key = region["id"]
        path = ATLAS / key / "map.mbtiles"
        sha = hashlib.sha256()
        with path.open("rb") as stream:
            for block in iter(lambda: stream.read(1024 * 1024), b""):
                sha.update(block)
        require(sha.hexdigest() == region["mbtiles_sha256"], f"Modified source in {key}")
        with connect(path) as source:
            data = places(source, region)
            report["regions"][key] = {"points": len(data), **overlaps(data)}
            if args.index_root:
                with connect(args.index_root / key / "map.mbtiles") as index:
                    require(places(index, region) == data, f"Different Debug discovery index for {key}")
            for scene in display["scenes"]:
                name = scene["id"]
                if scene["region"] != key or name not in CASES:
                    continue
                inspect_scene(source, scene, region["maxzoom"])
                scenes[name], report["nearest"][name] = examine(data, region, name)
    require(scenes.keys() == CASES.keys(), "Missing discovery scene")
    fixture = {"radii": RADII, "scenes": scenes}
    if args.write:
        FIXTURE.write_text(json.dumps(fixture, sort_keys=True, separators=(",", ":")) + "\n", encoding="utf-8")
    require(fixture == json.loads(FIXTURE.read_text(encoding="utf-8")), "Discovery fixtures changed")
    print(json.dumps({**report, **fixture}, ensure_ascii=False, indent=2))


if __name__ == "__main__":
    main()
