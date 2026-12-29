#!/usr/bin/env python3
"""Offline data checks for the map. This cannot verify iOS shaping or label placement."""
import gzip
import json
import math
from pathlib import Path
import re
import sqlite3

ROOT = Path(__file__).resolve().parents[1]
RES = ROOT / "Spector/Resources"
ATLAS = RES / "SpectorAtlas"
VISION = RES / "SpectorVision"


def varint(data, offset):
    value = 0
    for shift in range(0, 70, 7):
        byte = data[offset]
        offset += 1
        value |= (byte & 127) << shift
        if not byte & 128:
            return value, offset
    raise ValueError("bad protobuf integer")


def fields(data, wanted):
    """Read repeated protobuf fields in local vector tiles and font stacks."""
    offset = 0
    while offset < len(data):
        key, offset = varint(data, offset)
        wire = key & 7
        if wire == 0:
            item, offset = varint(data, offset)
        else:
            if wire == 2:
                size, offset = varint(data, offset)
            else:
                size = {1: 8, 5: 4}[wire]
            item = data[offset:offset + size]
            assert len(item) == size, "truncated protobuf field"
            offset += size
        if key >> 3 == wanted:
            yield item


def attributes(tile):
    for layer in fields(gzip.decompress(tile), 3):
        name = next(fields(layer, 1)).decode()
        if name not in {"roads", "places", "overture_places", "addresses"}:
            continue
        keys = [k.decode() for k in fields(layer, 3)]
        strings = [next(fields(v, 1), b"").decode() for v in fields(layer, 4)]
        for feature in fields(layer, 2):
            attrs = {}
            for tags in fields(feature, 2):
                idx = 0
                while idx < len(tags):
                    key, idx = varint(tags, idx)
                    value, idx = varint(tags, idx)
                    attrs[keys[key]] = strings[value]
            yield attrs


def glyphs(region):
    folder = ATLAS / region / "glyphs/Spector Sans Regular"
    return {next(fields(glyph, 1)) for path in folder.glob("*.pbf")
            for stack in fields(path.read_bytes(), 1) for glyph in fields(stack, 3)
            if next(fields(glyph, 2), b"")}


def sample(scene, region, codes):
    lng, lat = scene["center"]
    z = min(region["maxzoom"], int(scene["zoom"]))
    x = int((lng + 180) / 360 * (1 << z))
    y = int((1 - math.asinh(math.tan(math.radians(lat))) / math.pi) / 2 * (1 << z))
    db = ATLAS / region["id"] / "map.mbtiles"
    with sqlite3.connect(db.as_uri() + "?mode=ro", uri=True) as sql:
        row = sql.execute("SELECT tile_data FROM tiles WHERE zoom_level=? AND tile_column=? AND tile_row=?",
                          (z, x, (1 << z) - 1 - y)).fetchone()
    assert row, scene
    features = list(attributes(row[0]))
    language = scene["lang"]
    key = "name_" + language
    names = {f.get(key) or f.get("name") or f.get("name_ar" if language == "en" else "name_en")
             for f in features} - {"", None}
    missing = sorted({c for s in names for c in s if c.isalnum() and ord(c) not in codes})
    print(scene["id"], f"XYZ {z}/{x}/{y}", f"{len(names)} distinct names incl. fallbacks",
          f"{sum(bool(f.get(key)) for f in features)} features with {key}", f"missing glyphs {missing}")
    if scene["id"] == "house":
        assert any(f.get("number") == "29" and f.get("osm_id") == "relation:13068899" for f in features)
    else:
        assert names, scene
    assert not missing, (scene, missing)


def main():
    display = json.loads((VISION / "display.json").read_text())
    catalog = json.loads((ATLAS / "atlas.json").read_text())
    regions = {r["id"]: r for r in catalog["regions"]}
    tokens = {line.split("\t")[0] for line in (ROOT / "scripts/localizations.tsv").read_text().splitlines() if line}
    # Catch literal keys passed as pre-resolved strings, even on the unpaired
    # launch screen and in accessibility text. Dynamic values are tested in XCTest.
    raw_label = re.compile(r'\b(?:Text|Button|Label|TextField|navigationTitle|accessibilityLabel|accessibilityHint)'
                           r'\(\s*(?:verbatim:\s*)?"([^"\n]+)"')
    lookup = re.compile(r'\b(?:SpectorCopy\.text|copy|localized)\(\s*"([A-Za-z][\w.-]+)"\s*[,)]')
    for src in [*(ROOT / "Spector").rglob("*.swift"), *(ROOT / "SpectorRideWidget").glob("*.swift")]:
        source = src.read_text()
        assert not (keys := set(raw_label.findall(source)) & tokens), (src, keys)
        assert not (keys := set(lookup.findall(source)) - tokens), (src, keys)
    for lang in ("en", "ar", "ru"):
        path = RES / f"{lang}.lproj/Localizable.strings"
        values = dict(re.findall(r'^"([^"]+)" = "(.*)";$', path.read_text(), re.M))
        assert values.keys() == tokens and all(v.strip() and v not in tokens for v in values.values()), lang
    styles = 0
    for region, info in regions.items():
        codes = glyphs(region)
        for language in info["locales"]:
            assert "atlas.lang." + language in tokens
            if language == "ar":
                # Base letters and example contextual forms for Arabic.
                assert all(ord(c) in codes for c in "الرياضمطارﻣﺎ"), region
            if language == "ru":
                assert all(ord(c) in codes for c in "Ташкентулица"), region
            for mode in (["style"] if region == "sa-national" else ["style", "drive"]):
                for suffix in ("", "-dark"):
                    rel = f"styles/{region}/{mode}-{language}{suffix}.json"
                    assert rel in display["files"]
                    layers = json.loads((VISION / rel).read_text())["layers"]
                    labels = [l["layout"] for l in layers if "text-field" in l.get("layout", {})]
                    assert labels and all(l["text-font"] == ["Spector Sans Regular"] for l in labels)
                    for label in labels:
                        expr = label["text-field"]
                        if expr == ["get", "number"]:
                            continue
                        if expr[1] == ["get", "ref"]:
                            expr = expr[2]
                        assert expr == ["coalesce", ["get", "name_" + language], ["get", "name"],
                                        ["get", "name_ar" if language == "en" else "name_en"], ""], rel
                    styles += 1
        for scene in display["scenes"]:
            if scene["region"] == region:
                sample(scene, info, codes)
    assert styles == len(display["files"]) == 28
    print(f"PASS: {len(tokens)} keys × 3, {styles} styles, {len(display['scenes'])} source tiles.")


if __name__ == "__main__":
    main()
