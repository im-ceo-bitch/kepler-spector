#!/usr/bin/env python3
"""Read-only source, local scene and Xcode export checks. Python 3.10+, standard library."""
import argparse
from collections import Counter
from contextlib import closing
import gzip
import hashlib
import json
import math
from pathlib import Path
import re
import sqlite3
import zlib

RESOURCES = Path(__file__).resolve().parents[1] / "Spector/Resources"


def files(root):
    if not root.is_dir():
        raise ValueError(f"Expected directory: {root}")
    for path in sorted(root.rglob("*")):
        if not path.is_symlink() and path.is_file() and path.name != ".DS_Store":
            yield path


def inventory(root, deflate):
    # Logical bytes only. A compiled asset catalog, MapLibre, binaries, signing,
    # thinning and asset packs all affect delivery and do not enter these totals.
    groups = {}
    total = Counter()
    for path in files(root):
        parts = path.relative_to(root).parts
        if parts[0] == "SpectorDrive" and (root/"DrivePacked").is_dir():
            continue  # Source-only copies of the 17 game files are no longer linked.
        group = "/".join(parts[:2] if parts[0] == "SpectorAtlas" and len(parts) > 2 else parts[:1])
        entry = Counter(files=1, bytes=path.stat().st_size)
        if deflate:
            encoder = zlib.compressobj(level=6, wbits=-15)
            with path.open("rb") as stream:
                entry["raw_deflate_bytes"] = sum(len(encoder.compress(block))
                                                  for block in iter(lambda: stream.read(1 << 20), b""))
            entry["raw_deflate_bytes"] += len(encoder.flush())
        groups.setdefault(group, Counter()).update(entry)
        total.update(entry)
    return {"groups": groups, "total": total}


def thinning(path):
    # Preserve the units and rounding reported by Xcode. Never use the
    # universal IPA or the App + ODR line as a device's initial download.
    variants = []
    for line in path.read_text(encoding="utf-8-sig").splitlines():
        key, _, value = line.partition(":")
        key, value = key.strip().lower(), value.strip()
        if key == "variant":
            variants.append({"variant": value})
        elif variants and key == "supported variant descriptors":
            variants[-1]["supported"] = value
        elif variants and key in {"app size", "on demand resources size", "on-demand resources size"}:
            match = re.fullmatch(r"(.+?)\s+compressed,\s*(.+?)\s+uncompressed", value, re.I)
            if match:
                field = "app" if key == "app size" else "on_demand"
                variants[-1][field] = dict(zip(["compressed", "uncompressed"], match.groups()))
    if not variants or any("app" not in item for item in variants):
        raise ValueError("Unsupported or incomplete Xcode App Thinning Size Report")
    return variants


def check_scenes(display):
    atlas = RESOURCES / "SpectorAtlas"
    source = (atlas / "atlas.json").read_bytes()
    spec = json.loads(display.read_bytes())
    if hashlib.sha256(source).hexdigest() != spec["base_atlas_sha256"]:
        raise ValueError("Atlas catalog does not match display.json")
    regions = {region["id"]: region for region in json.loads(source)["regions"]}
    checked = set()
    samples = []
    for scene in spec["scenes"]:
        region = regions[scene["region"]]
        db = atlas / region["id"] / "map.mbtiles"
        if db not in checked:
            digest = hashlib.sha256()
            with db.open("rb") as stream:
                for block in iter(lambda: stream.read(1 << 20), b""):
                    digest.update(block)
            if digest.hexdigest() != region["mbtiles_sha256"]:
                raise ValueError(f"Map digest mismatch: {db.name} in {region['id']}")
            checked.add(db)
        lon, lat = scene["center"]
        z = min(region["maxzoom"], math.floor(scene["zoom"]))
        size = 1 << z
        x = int((lon + 180) / 360 * size)
        y = int((1 - math.asinh(math.tan(math.radians(lat))) / math.pi) * size / 2)
        with closing(sqlite3.connect(db.as_uri() + "?mode=ro&immutable=1", uri=True)) as connection:
            row = connection.execute("SELECT tile_data FROM tiles WHERE zoom_level=? "
                                     "AND tile_column=? AND tile_row=?", (z, x, size - 1 - y)).fetchone()
            vector = gzip.decompress(row[0]) if row else b""
            if not vector.startswith(b"\x1a"):
                raise ValueError(f"Missing vector data for {scene['id']}")
            sample = dict(scene, xyz=[z, x, y], gzip_bytes=len(row[0]), pbf_bytes=len(vector),
                          pbf_sha256=hashlib.sha256(vector).hexdigest())
            if scene["id"] == "house":
                card = connection.execute("SELECT id, number, lon, lat FROM cards "
                                          "WHERE id='relation:13068899'").fetchone()
                door = connection.execute("SELECT id, lon, lat FROM doors WHERE site_id='relation:13068899' "
                                          "AND linked=1 AND id='node:8990335511'").fetchone()
                if not card or card[1:] != ("29", lon, lat) or not door:
                    raise ValueError("Fidoiylar 29 or linked entrance missing")
                sample.update(card=card, linked_entrance=door)
            samples.append(sample)
    return samples


def check_site(site):
    """Compare every online XYZ file to its original TMS row, including the Y flip."""
    published = json.loads((site / "catalog.json").read_bytes())
    atlas = RESOURCES / "SpectorAtlas"
    counts = {}
    for row in json.loads((atlas / "atlas.json").read_bytes())["regions"]:
        key = row["id"]
        entry = next(r for r in published["regions"] if r["id"] == key)
        folder = entry["online"]["root"]
        if not re.fullmatch("releases/[0-9a-f]{64}/", folder) or entry["archive_sha256"] != row["archive_sha256"]:
            raise ValueError(f"Invalid revision for {key}")
        tiles = site / folder / "XYZ"
        count = 0
        db = atlas / key / "map.mbtiles"
        with closing(sqlite3.connect(db.as_uri() + "?mode=ro&immutable=1", uri=True)) as connection:
            for z, x, tms, packed in connection.execute("SELECT zoom_level,tile_column,tile_row,tile_data FROM tiles"):
                pbf = tiles / str(z) / str(x) / f"{(1<<z)-1-tms}.pbf"
                if pbf.read_bytes() != gzip.decompress(packed):
                    raise ValueError(f"XYZ mismatch {pbf}")
                count += 1
        if count != row["counts"]["tiles"] or count != sum(1 for _ in tiles.rglob("*.pbf")):
            raise ValueError(f"Tile count mismatch {key}")
        counts[key] = count
    return counts


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--deflate", action="store_true", help="Also compress each source file for comparison only")
    parser.add_argument("--thinning", type=Path, help="Xcode App Thinning Size Report.txt")
    parser.add_argument("--site", type=Path, help="Local directory from vision01_stage.py for byte comparison")
    parser.add_argument("--display", type=Path, help="vision-01/display.json for local XYZ and address checks")
    parser.add_argument("--optional", type=Path, help="Directory of downloaded regions from a device container")
    parser.add_argument("--cache", type=Path, help="Cache directory from a device container")
    args = parser.parse_args()
    report = {"source_only_not_app_size": inventory(RESOURCES, args.deflate),
              "xcode_estimates_by_variant": thinning(args.thinning) if args.thinning else None,
              "device_optional_bytes": None, "device_cache_bytes": None}
    for name in ("optional", "cache"):
        path = getattr(args, name)
        if path is not None:
            report[f"device_{name}_bytes"] = sum(f.stat().st_size for f in files(path))
    if args.display:
        report["local_data_only_not_rendered"] = check_scenes(args.display)
    if args.site:
        report["identical_xyz"] = check_site(args.site)
    print(json.dumps(report, indent=2, ensure_ascii=False))


if __name__ == "__main__":
    main()
