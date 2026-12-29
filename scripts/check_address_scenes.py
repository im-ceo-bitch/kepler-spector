#!/usr/bin/env python3
"""Address fixtures for Product 02. Run python3 -B scripts/check_address_scenes.py
[--backend ../spector-backend] [--index-root ../Debug/Spector/Resources/SpectorAtlas].

Uses local files only. The optional backend check reads the Labs allowlist,
the Maps web viewer anchors, the navigation example and the Labs QA export.
Coordinates are [longitude, latitude]. Distances refer to representative points,
never the nearest road geometry, district boundary or an approved pickup.
"""
import argparse
import ast
from contextlib import closing
import hashlib
import json
import math
from pathlib import Path
import re
import sqlite3

from verify_map_language import ATLAS, VISION, attributes

SA, UZ, KSA = "sa-riyadh-ruh", "uz-tashkent", "sa-national"
DISPLAY_SHA = "5de95b9fe4afb5877399df51d4501cadd16860676e3d4deaee997b77b25fcaab"
# Camera, nearest card of a given kind, tile identity and selected label.
# The atlas road IDs are regional. A named street can span multiple OSM ways.
CASES = {
    "riyadh": (SA, [46.67533, 24.69065], "road", "local:road:8768", "way:40939375", "المازني"),
    "ruh": (SA, [46.7005984, 24.9628409], "airport", "way:80575197", "way:80575197", "Terminal 1"),
    "tashkent": (UZ, [69.27238, 41.31058], "road", "local:road:7428", "way:108583904", "Заравшан улица"),
    "house": (UZ, [69.3620807, 41.2416695], "address", "relation:13068899", "relation:13068899", "29"),
}
ENTRANCE = [69.3619801, 41.2415535]
TERMS = {
    KSA: {"riyadh": "n315358390"},
    SA: {"الرياض": "node:315358390", "al yarmouk district": "node:3856672158",
         "الصالة 1": "way:80575197", "amr bin umaia azzamri road 7054": "way:330086856"},
    UZ: {"tashkent": "node:27524773", "chilanzarskiy rayon": "node:309372675",
         "zarafshan 24": "way:44865278", "fidoiylar 29": "relation:13068899"},
}


def require(ok, reason):
    if not ok:
        raise ValueError(reason)


def compare_backend(root, pins):
    js = (root / "labs/spector-mobility-lab/src/maps.js").read_text(encoding="utf-8")
    allowed = re.search(r"export const archives\s*=\s*Object\.freeze\(\{([^}]+)\}", js)
    require(allowed and dict(re.findall(r"'([\w-]+)'\s*:\s*'([0-9a-f]{64})'", allowed[1])) == pins,
            "Labs regional archive allowlist changed")
    source = (root / "maps/scripts/maps04b_web_data.py").read_text(encoding="utf-8")
    centers, = [ast.literal_eval(stmt.value) for stmt in ast.parse(source).body
                if isinstance(stmt, ast.Assign) and any(getattr(t, "id", "") == "CENTERS" for t in stmt.targets)]
    for scene in ("riyadh", "tashkent"):
        region, center = CASES[scene][:2]
        require(centers[region] == center, f"Web viewer center changed for {region}")
    rust = (root / "maps/spector-maps-delivery/examples/navigation/main.rs").read_text(encoding="utf-8")
    for region, point in ((SA, CASES["ruh"][1]), (UZ, ENTRANCE)):
        case = re.search(r'"' + re.escape(region) + r'"\s*=>\s*\((.*?)\),', rust, re.S)
        require(case and json.dumps(point).replace(" ", "") in re.sub(r"\s", "", case[1]),
                f"Navigation anchor changed for {region}")
    qa = (root / "labs/docs/mobility-lab/MAPS_QA.md").read_text(encoding="utf-8")
    note = json.loads(qa.split("```json", 1)[1].split("```", 1)[0])["observations"][0]
    selected = note["selection"]
    require(note["region"] == UZ and note["map_sha256"] == pins[UZ] and
            selected["id"] == CASES["house"][3] and [selected["lon"], selected["lat"]] == CASES["house"][1]
            and "Amr Bin Umaia Azzamri Road 7054" in qa, "Labs QA fixtures changed")
    return {"source_files_only": True, "archive_matches": len(pins), "house_example_zoom": note["zoom"]}


def inspect_index(db, region):
    key = region["id"]
    meta = dict(db.execute("SELECT name,value FROM metadata"))
    require(meta["region"] == key and meta["archive_sha256"] == region["archive_sha256"] and
            (meta.get("graph_sha256") or None) == region["graph_sha256"], f"Wrong regional metadata in {key}")
    for term, identity in TERMS[key].items():
        require(db.execute("SELECT 1 FROM terms t JOIN cards c ON c.rid=t.card WHERE t.term=? AND c.id=?",
                           (term, identity)).fetchone(), f"Missing {identity} under {term}")
    if key == UZ:
        row = db.execute("SELECT street,number,lon,lat FROM cards WHERE id=?", (CASES["house"][3],)).fetchone()
        require(row == ("Fidoiylar ko'chasi", "29", *CASES["house"][1]), "House point changed")
        door = db.execute("SELECT lon,lat FROM doors WHERE site_id=? AND id=? AND linked=1",
                          (CASES["house"][3], "node:8990335511")).fetchone()
        require(door == tuple(ENTRANCE), "Linked entrance changed")
    q = db.execute("""
        SELECT count(*) cards, count(CASE WHEN kind='city' THEN 1 END) city,
               count(CASE WHEN kind='settlement' THEN 1 END) settlement_points,
               count(CASE WHEN kind='road' THEN 1 END) road_points,
               count(NULLIF(trim(address_text),'')) directory_texts,
               count(CASE WHEN trim(number)<>'' AND coalesce(trim(street),'')='' THEN 1 END) number_only,
               count(CASE WHEN trim(number)<>'' AND trim(street)<>'' THEN 1 END) street_number_all_cards,
               count(CASE WHEN kind='address' AND trim(number)<>'' AND trim(street)<>'' THEN 1 END)
                   street_number_address_cards
        FROM cards""")
    stats = dict(zip((col[0] for col in q.description), q.fetchone()))
    stats["distinct_street_number_strings"] = db.execute("""
        SELECT count(*) FROM (SELECT DISTINCT trim(street),trim(number) FROM cards
                              WHERE trim(number)<>'' AND trim(street)<>'')""").fetchone()[0]
    require(stats["cards"] == region["counts"]["cards"], f"Card count changed in {key}")
    return stats


def inspect_scene(db, scene, top_zoom):
    key = scene["id"]
    region, center, category, card, feature, label = CASES[key]
    require((scene["region"], scene["center"]) == (region, center), f"Unexpected camera for {key}")
    lon, lat = center
    z = min(top_zoom, int(scene["zoom"]))
    n = 1 << z
    x = int((lon + 180) * n / 360)
    y = int((1 - math.asinh(math.tan(math.radians(lat))) / math.pi) * n / 2)
    tile = db.execute("SELECT tile_data FROM tiles WHERE zoom_level=? AND tile_column=? AND tile_row=?",
                      (z, x, n - 1 - y)).fetchone()
    require(tile, f"Missing {key} tile")
    attr = next(a for a in attributes(tile[0]) if a.get("osm_id") == feature)
    language = scene["lang"]
    fields = ("number",) if key == "house" else ("name_" + language, "name", "name_ar" if language == "en" else "name_en")
    field = next(k for k in fields if attr.get(k))
    require(attr[field] == label, f"Changed map label for {key}")
    # Local equirectangular distance matches the short-range AtlasIndex calculation.
    db.create_function("metres", 2, lambda a, b: 111195 * math.hypot((a - lon) * math.cos(math.radians(lat)), b - lat))
    nearest = {}
    for kind in ["settlement", "road", "address"] + (["airport"] if key == "ruh" else []):
        identity, title, distance = db.execute("""
            SELECT id,title,metres(lon,lat) AS d FROM cards
            WHERE kind=? AND (kind!='address' OR (trim(street)<>'' AND trim(number)<>''))
            ORDER BY d,id LIMIT 1""", (kind,)).fetchone()
        nearest[kind] = {"id": identity, "title": title, "approx_m": round(distance, 1)}
    require(nearest[category]["id"] == card, f"Nearest {category} point changed for {key}")
    return {"center": center, "zoom": scene["zoom"], "feature": feature, "label_field": field, "label": label,
            "nearest_points_only": nearest}


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--backend", type=Path, help="Read-only checkout of spector-backend")
    parser.add_argument("--index-root", type=Path, help="Also compare the Debug search fixtures")
    args = parser.parse_args()
    raw = (VISION / "display.json").read_bytes()
    require(hashlib.sha256(raw).hexdigest() == DISPLAY_SHA, "Unexpected display revision")
    display = json.loads(raw)
    atlas = (ATLAS / "atlas.json").read_bytes()
    require(hashlib.sha256(atlas).hexdigest() == display["base_atlas_sha256"], "Unexpected atlas revision")
    regions = json.loads(atlas)["regions"]
    pins = {r["id"]: r["archive_sha256"] for r in regions}
    report = {"backend": compare_backend(args.backend, pins) if args.backend else None,
              "debug_index_compared": args.index_root is not None, "coverage": {}, "scenes": {}}
    for region in regions:
        key = region["id"]
        path = ATLAS / key / "map.mbtiles"
        sha = hashlib.sha256()
        with path.open("rb") as data:
            for block in iter(lambda: data.read(1024 * 1024), b""):
                sha.update(block)
        require(sha.hexdigest() == region["mbtiles_sha256"], f"Wrong map file in {key}")
        with closing(sqlite3.connect(path.as_uri() + "?mode=ro&immutable=1", uri=True)) as db:
            report["coverage"][key] = inspect_index(db, region)
            for scene in display["scenes"]:
                if scene["region"] == key and scene["id"] in CASES:
                    report["scenes"][scene["id"]] = inspect_scene(db, scene, region["maxzoom"])
        if args.index_root:
            index = args.index_root.resolve() / key / "map.mbtiles"
            with closing(sqlite3.connect(index.as_uri() + "?mode=ro&immutable=1", uri=True)) as db:
                require(inspect_index(db, region) == report["coverage"][key], f"Debug coverage changed in {key}")
    require(report["scenes"].keys() == CASES.keys(), "Incomplete address scenes")
    print(json.dumps(report, ensure_ascii=False, indent=2))


if __name__ == "__main__":
    main()
