#!/usr/bin/env python3
"""Product 10. Audit the bundled atlas, search data and private-car coverage, offline.

Run python3 -B scripts/check_coverage10.py [--site /path/to/staged/vision01].
All coordinates in JSON are longitude, latitude. Sparse vector tile bounds include
empty land and water. The count of populated tiles is not a coverage percentage.
The directed graph test is a structural reachability test, not a ride quote,
proof of legal access, an approved stopping point or a physical driving test.
"""
import argparse
from array import array
import base64
from collections import Counter, deque
from contextlib import closing
from hashlib import sha256
import json
import math
from pathlib import Path
import sqlite3
import struct
import sys
import zlib

from build_motorcar_policy import DENY, FINGERPRINTS, decode
from build_offline_fixtures import RELEASES
from check_address_scenes import CASES, DISPLAY_SHA, ENTRANCE, KSA, SA, UZ
from check_motorcar_inputs import PINS
from export_atlas_routing import HEADER, require
from verify_map_language import ATLAS, RES, VISION

ROUTING = RES / "SpectorRouting"


def checked(path, pin):
    require(path.is_file() and not path.is_symlink() and path.resolve() == path,
            f"Missing or linked input {path}")
    digest = sha256()
    with path.open("rb") as stream:
        for block in iter(lambda: stream.read(1 << 20), b""):
            digest.update(block)
    require(digest.hexdigest() == pin, f"Wrong release or corrupt file {path}")


def site_roots(site, regions):
    catalog, online = site / "catalog.json", json.loads((site / "online.json").read_bytes())
    require(online["schema"] == "spector.online.v1", "Unexpected online schema")
    checked(catalog, online["catalog_sha256"])
    data = json.loads(catalog.read_bytes())
    entries = {v["id"]: v for v in data["regions"]}
    require(data["schema"] == "spector.regions.v1" and len(data["regions"]) == len(regions)
            and entries.keys() == regions.keys() == online["regions"].keys(), "Staged region list differs")
    result = {}
    for key, region in regions.items():
        item = entries[key]
        require(all(item[name] == value for name, value in region.items()), f"{key}: staged release mismatch")
        pin, size, expanded = RELEASES[key]
        folder = "releases/" + pin + "/"
        require(item["offline"] == {"path": folder + "offline.zip", "sha256": pin, "bytes": size,
                                     "installed_bytes": expanded}, f"{key}: staged archive descriptor mismatch")
        row = item["online"]
        require(row["root"] == folder and row["scheme"] == "xyz" and row["encoding"] == "identity"
                and row["tiles"] == folder + "XYZ/{z}/{x}/{y}.pbf", f"{key}: wrong XYZ location")
        source = site / folder / "offline.zip"
        checked(source, pin)
        require(source.stat().st_size == size, f"{key}: staged ZIP size mismatch")
        result[key] = site / folder / "XYZ"
    return result


def xy(z, lon, lat):
    n = 1 << z
    return int((lon + 180) / 360 * n), int((1 - math.asinh(math.tan(math.radians(lat))) / math.pi) * n / 2)


def varint(raw, i):
    value = 0
    for shift in range(0, 70, 7):
        if i >= len(raw):
            raise ValueError("Truncated vector field")
        b = raw[i]
        i += 1
        value |= (b & 127) << shift
        if b < 128:
            require(value < 1 << 64, "Vector integer overflow")
            return value, i
    raise ValueError("Overlong vector integer")


def records(raw):
    # Vision 01 uses only varints and length-delimited fields in Tile and
    # Layer. Leave feature geometry to the renderer and the scene checks.
    pos = 0
    while pos < len(raw):
        tag, pos = varint(raw, pos)
        if tag & 7 == 0:
            value, pos = varint(raw, pos)
        else:
            require(tag & 7 == 2, "Unexpected vector envelope field")
            length, pos = varint(raw, pos)
            require(pos + length <= len(raw), "Truncated vector record")
            value = raw[pos:pos + length]
            pos += length
        yield tag, value


def vector(packed, layers, z):
    decoder = zlib.decompressobj(wbits=31)
    payload = decoder.decompress(packed, 8 << 20)
    require(decoder.eof and not decoder.unused_data and not decoder.unconsumed_tail,
            "Incomplete, oversized or concatenated gzip member")
    result = {}
    for kind, layer in records(memoryview(payload)):
        require(kind == 26, "Invalid vector tile")
        header, features = {}, 0
        for tag, value in records(layer):
            if tag in (10, 40, 120):
                require(tag not in header, "Duplicate layer field")
                header[tag] = value
            elif tag == 18:
                require(len(value) > 0, "Empty vector feature")
                features += 1
            else:
                require(tag in (26, 34), "Unexpected layer field")
        require(10 in header and header.get(40) == 4096 and header.get(120) == 2 and features,
                "Wrong layer header or no features")
        name = bytes(header[10]).decode()
        require(name in layers and name not in result and layers[name][0] <= z <= layers[name][1],
                f"Unexpected vector layer {name} at z{z}")
        result[name] = features
    require(result, "Empty vector tile")
    return payload, result


def database(db, region):
    db.execute("PRAGMA query_only=ON")
    db.execute("PRAGMA trusted_schema=OFF")
    require(db.execute("PRAGMA integrity_check").fetchall() == [("ok",)], "SQLite integrity failure")
    require(db.execute("PRAGMA foreign_key_check").fetchone() is None, "Unresolved search reference")
    row = dict(db.execute("SELECT name,value FROM metadata"))
    require(row["region"] == region["id"] and row["scheme"] == "tms" and row["format"] == "pbf"
            and row["schema"] == "1" and row["archive_sha256"] == region["archive_sha256"]
            and (row["graph_sha256"] or None) == region["graph_sha256"]
            and list(map(float, row["bounds"].split(","))) == region["bounds"]
            and all(int(row[k]) == region[k] for k in ("minzoom", "maxzoom")), "Regional metadata drift")
    for table in ("cards", "doors", "terms", "tiles"):
        require(db.execute(f"SELECT count(*) FROM {table}").fetchone()[0] == region["counts"][table],
                f"{table} count mismatch")
    for table, cols, unique in (("tiles", ["zoom_level", "tile_column", "tile_row"], True),
                                ("cards", ["lat", "lon"], False), ("cards", ["id"], True),
                                ("terms", ["term", "card"], True), ("doors", ["site_id", "id"], True)):
        found = any((not unique or index[2]) and not index[4] and
                    [r[2] for r in db.execute("SELECT * FROM pragma_index_info(?)", (index[1],))] == cols
                    for index in db.execute(f"PRAGMA index_list({table})"))
        require(found, f"Missing {table} index on {cols}")
    return {v["id"]: (v["minzoom"], v["maxzoom"]) for v in json.loads(row["json"])["vector_layers"]}


def tiles(db, region, layers, site):
    by_zoom = {z: set() for z in range(region["minzoom"], region["maxzoom"] + 1)}
    totals = Counter()
    for z, x, tms, packed in db.execute("SELECT zoom_level,tile_column,tile_row,tile_data FROM tiles"):
        require(z in by_zoom and 0 <= x < 1 << z and 0 <= tms < 1 << z, f"Invalid TMS {z}/{x}/{tms}")
        y = (1 << z) - 1 - tms
        require((x, y) not in by_zoom[z], f"Duplicate tile {z}/{x}/{y}")
        by_zoom[z].add((x, y))
        try:
            raw, names = vector(packed, layers, z)
        except (ValueError, zlib.error) as exc:
            raise ValueError(f"Bad XYZ {z}/{x}/{y}: {exc}") from exc
        totals.update(names)
        if site:
            target = site / str(z) / str(x) / f"{y}.pbf"
            require(target.is_file() and target.resolve() == target and target.stat().st_size == len(raw)
                    and target.read_bytes() == raw, f"Different staged tile {target}")
    if site:
        require(sum(1 for _ in site.rglob("*.pbf")) == region["counts"]["tiles"], "Unexpected staged PBF")
    west, south, east, north = region["bounds"]
    levels = {}
    for z, present in by_zoom.items():
        x0, y0 = xy(z, west, north)
        x1, y1 = xy(z, east, south)
        cells = (x1 - x0 + 1) * (y1 - y0 + 1)
        require(present and all(x0 <= x <= x1 and y0 <= y <= y1 for x, y in present), f"Tile bounds at z{z}")
        gaps = [(x, y) for x in range(x0, x1 + 1) for y in range(y0, y1 + 1) if (x, y) not in present]
        parent = by_zoom.get(z - 1)
        levels[z] = {"present": len(present), "bbox_cells": cells, "absent": len(gaps),
                     "absent_xy_examples": gaps[:3],
                     "without_parent": sum((x // 2, y // 2) not in parent for x, y in present) if parent else None}
    return by_zoom, {"levels": levels, "feature_records_including_repeats": totals}


def local_search(db, region, zooms):
    def count(query):
        return db.execute(query).fetchone()[0]

    west, south, east, north = region["bounds"]
    z = region["maxzoom"]
    for table in ("cards", "doors"):
        for ident, lon, lat in db.execute(f"SELECT id,lon,lat FROM {table}"):
            if not (west <= lon <= east and south <= lat <= north and xy(z, lon, lat) in zooms[z]):
                raise ValueError(f"{table}: {ident} is outside available tiles")
    require(not count("SELECT count(*) FROM cards WHERE trim(title)='' OR trim(id)=''")
            and not count("SELECT count(*) FROM terms WHERE trim(term)=''"), "Empty search key")
    absent = count("SELECT count(*) FROM cards WHERE rid NOT IN (SELECT card FROM terms)")
    unindexed = count("""SELECT count(*) FROM cards WHERE rid NOT IN (SELECT card FROM terms)
                         AND kind='address' AND trim(number)<>'' AND coalesce(trim(street),'')=''""")
    require(absent == unindexed, "Unexpected cards missing from the search index")
    linked, orphaned = db.execute("""
        SELECT count(CASE WHEN d.linked=1 AND c.id IS NOT NULL THEN 1 END),
               count(CASE WHEN c.id IS NULL THEN 1 END)
        FROM doors d LEFT JOIN cards c ON c.id=d.site_id""").fetchone()
    require(linked == count("SELECT count(*) FROM doors WHERE linked=1"), "Linked entrance without its site")
    if region["id"] == UZ:
        door = db.execute("SELECT lon,lat FROM doors WHERE site_id=? AND id=? AND linked=1",
                          (CASES["house"][3], "node:8990335511")).fetchone()
        require(door == tuple(ENTRANCE), "Fidoiylar 29 entrance missing")
    return dict(region["counts"], address_cards_with_street_and_number=count(
        "SELECT count(*) FROM cards WHERE kind='address' AND trim(street)<>'' AND trim(number)<>''"),
        number_only_cards_without_search_terms=unindexed, linked_door_rows=linked,
        unlinked_rows_without_site_card=orphaned, points_checked_at_maxzoom=region["counts"]["cards"] +
        region["counts"]["doors"])


def scenes(db, region, entries, zooms):
    result = {}
    for row in entries:
        key, center = row["id"], row["center"]
        if key in CASES:
            require((row["region"], center) == CASES[key][:2], f"Moved camera {key}")
        full = []
        for z, present in zooms.items():
            x, y = xy(z, *center)
            require((x, y) in present, f"{key}: missing XYZ {z}/{x}/{y}")
            if all((x + a, y + b) in present for a in range(-1, 2) for b in range(-1, 2)):
                full.append(z)
        top = region["maxzoom"]
        if key != "ksa":
            require(set(range(12, top + 1)).issubset(full), f"{key}: missing nearby tiles")
        requested = min(top, int(row["zoom"]))
        result[key] = {"center": center, "camera_zoom": row["zoom"], "xyz": [requested, *xy(requested, *center)],
                       "all_center_zooms_present": True, "complete_3x3_zooms": full}
        if key in ("ruh", "house"):
            site = CASES[key][3]
            result[key]["site_id"] = site
            result[key]["door_rows"] = db.execute("SELECT count(*) FROM doors WHERE site_id=?", (site,)).fetchone()[0]
    return result


def table(words, start, count, total):
    result = words[start:start + count + 1]
    require(result[0] == 0 and result[-1] == total and
            all(a <= b for a, b in zip(result, result[1:])), "Invalid graph offsets")
    return result


def reachable(starts, offsets, arcs, allowed):
    seen = bytearray(len(allowed))
    queue = deque()
    for s in starts:
        if allowed[s] and not seen[s]:
            queue.append(s)
            seen[s] = 1
    while queue:
        current = queue.popleft()
        for i in range(offsets[current], offsets[current + 1]):
            nxt = arcs[i]
            if allowed[nxt] and not seen[nxt]:
                seen[nxt] = 1
                queue.append(nxt)
    return seen


def anchors(points, roads, flags, refs, index, layout, coordinate, start):
    # Match the app's no-traffic, no-heading 80 m snap window and 5 m slack.
    west, south, cols, rows, step = layout
    x, y = [v * 1e7 for v in coordinate]
    col, row = int((x - west) / step), int((y - south) / step)
    scale_x, scale_y = 0.0111195 * math.cos(math.radians(coordinate[1])), 0.0111195
    edges = set()
    for a in range(max(col - 1, 0), min(col + 2, cols)):
        for b in range(max(row - 1, 0), min(row + 2, rows)):
            cell = a + b * cols
            edges.update(refs[index[cell]:index[cell + 1]])
    require(len(edges) <= 16384, "Snap budget exceeded")
    choices = []
    for edge in edges:
        if flags[edge] & DENY:
            continue
        u, v = 2 * roads[edge * 4], 2 * roads[edge * 4 + 1]
        dx = (points[v] - points[u]) * scale_x
        dy = (points[v + 1] - points[u + 1]) * scale_y
        px, py = (x - points[u]) * scale_x, (y - points[u + 1]) * scale_y
        t = (px * dx + py * dy) / (dx * dx + dy * dy)
        t = 0 if t <= 1e-9 else 1 if t >= 1 - 1e-9 else t
        if (start and t == 1) or (not start and t == 0):
            continue
        offset = math.hypot(px - t * dx, py - t * dy)
        if offset <= 80:
            choices.append((offset, edge))
    require(choices, f"Cannot project {coordinate} onto a car road")
    choices.sort()
    distance = choices[0][0]
    return round(distance, 2), [e for d, e in choices[:16] if d <= distance + 5]


def graph(region, tested):
    key = region["id"]
    path = ROUTING / (key + ".sgr")
    if key == KSA:
        require(region["graph_sha256"] is None and not path.exists(), "Unexpected national routing graph")
        return None
    checked(path, PINS[key]["sgr"])
    data = path.read_bytes()
    (magic, pin, archive, name, nodes, edges, states, turns, cols, rows, nref, scale,
     west, south, east, north, step, reserved) = HEADER.unpack_from(data)
    require(magic == b"SPCTRT01" and name.rstrip(b"\0").decode() == key and pin.hex() == region["graph_sha256"]
            and archive.hex() == region["archive_sha256"] and step == 25000 and 0 < edges <= states <= 1_000_000
            and [west, south, east, north] == [round(v * 1e7) for v in region["bounds"]]
            and cols == (east - west) // step + 1 and rows == (north - south) // step + 1
            and not reserved and scale > 0, "Graph header mismatch")
    raw = array("I", data)
    del data
    if sys.byteorder == "big":
        raw.byteswap()
    words = memoryview(raw)
    base = HEADER.size // 4
    extra = base + 2 * nodes + 4 * edges
    off = extra + states - edges
    turn_base = off + states + 1
    index = turn_base + turns
    refs_base = index + cols * rows + 1
    require(words.itemsize == 4 and refs_base + nref == len(words), "Invalid SGR length")
    points = words[base:base + 2 * nodes]
    roads = words[base + 2 * nodes:extra]
    remap = words[extra:off]
    offsets = table(words, off, states, turns)
    arcs = words[turn_base:index]
    cells = table(words, index, cols * rows, nref)
    refs = words[refs_base:]
    require(max(remap, default=0) < edges and max(arcs) < states and max(refs) < edges, "Bad graph index")
    policy_path = VISION / "motorcar" / (key + ".json")
    checked(policy_path, FINGERPRINTS[key])
    policy = json.loads(policy_path.read_bytes())
    require(policy["region"] == key and policy["edges"] == edges and policy["graph_sha256"] == pin.hex(),
            "Mismatched private-car policy")
    flags = decode(base64.b64decode(policy["packed"], validate=True), edges)
    indexed = bytearray(edges)
    for e in refs:
        indexed[e] = 1
    allowed = bytearray(states)
    for e in range(edges):
        a, b, length, duration = roads[4 * e:4 * e + 4]
        if not (a < nodes and b < nodes and a != b and length and duration):
            raise ValueError(f"Malformed road {e}")
        ax, ay = points[2 * a:2 * a + 2]
        bx, by = points[2 * b:2 * b + 2]
        inside = (west <= ax <= east and south <= ay <= north and west <= bx <= east
                  and south <= by <= north and (ax != bx or ay != by))
        if inside != bool(indexed[e]):
            raise ValueError(f"Road {e} availability differs from the snap index")
        allowed[e] = inside and not flags[e] & DENY
    for i, e in enumerate(remap):
        allowed[edges + i] = allowed[e]

    # Each via-way state has its own allowed continuations. Never flatten
    # these to plain node adjacency when checking reachability.
    for state in range(states):
        edge = state if state < edges else remap[state - edges]
        end = roads[4 * edge + 1]
        for j in range(offsets[state], offsets[state + 1]):
            target = arcs[j]
            following = target if target < edges else remap[target - edges]
            if not indexed[edge] or not indexed[following] or end != roads[4 * following]:
                raise ValueError(f"Discontinuous transition {state} → {target}")

    center = "riyadh" if key == SA else "tashkent"
    coordinates = {k: scene["center"] for k, scene in tested.items()}
    if key == UZ:
        coordinates["house_entrance"] = ENTRANCE
    layout = (west, south, cols, rows, step)
    args = (points, roads, flags, refs, cells, layout)
    offset, seeds = anchors(*args, coordinates[center], True)
    forward = reachable(seeds, offsets, arcs, allowed)
    visible = forward[:edges]
    for i, edge in enumerate(remap):
        visible[edge] |= forward[edges + i]
    distances = {}
    for dest, coord in coordinates.items():
        if dest == center:
            continue
        distance, candidates = anchors(*args, coord, False)
        require(any(visible[e] for e in candidates), f"Cannot reach {dest} from {center}")
        distances[dest] = distance
    return {"nodes": nodes, "directed_edges": edges, "turn_transitions": turns,
            "additional_turn_states": states - edges, "inside_snap_index": sum(indexed),
            "inside_allowed_car_edges": sum(allowed[:edges]), "reachable_from": center,
            "reachable_directed_car_edges": sum(visible),
            "origin_min_offset_m": offset, "destination_min_offset_m": distances}


def audit(site=None):
    display = VISION / "display.json"
    checked(display, DISPLAY_SHA)
    spec = json.loads(display.read_bytes())
    atlas = ATLAS / "atlas.json"
    checked(atlas, spec["base_atlas_sha256"])
    data = json.loads(atlas.read_bytes())
    regions = {r["id"]: r for r in data["regions"]}
    require(data["schema"] == 1 and len(data["regions"]) == 3 and set(regions) == {SA, UZ, KSA},
            "Unexpected atlas manifest")
    require({row["id"] for row in spec["scenes"]} == set(CASES) | {"ksa"}, "Missing reference cameras")
    roots = site_roots(site.resolve(), regions) if site else {}
    output = {}
    for key, region in regions.items():
        try:
            path = ATLAS / key / "map.mbtiles"
            checked(path, region["mbtiles_sha256"])
            with closing(sqlite3.connect(path.as_uri() + "?mode=ro&immutable=1", uri=True)) as db:
                layers = database(db, region)
                zooms, report = tiles(db, region, layers, roots.get(key))
                report["search"] = local_search(db, region, zooms)
                cameras = [row for row in spec["scenes"] if row["region"] == key]
                report["scenes"] = scenes(db, region, cameras, zooms)
            report["car_graph"] = graph(region, report["scenes"])
            output[key] = report
        except (ValueError, OSError, sqlite3.Error, IndexError, TypeError, KeyError, struct.error) as exc:
            raise ValueError(f"{key}: {exc}") from exc
    totals = {name: sum(item["search"][name] for item in output.values())
              for name in ("tiles", "cards", "doors", "linked_door_rows", "points_checked_at_maxzoom")}
    return {"schema": 1, "scope": "pinned_local_files_only", "compared_staged_site": bool(site),
            "totals": totals, "regions": output,
            "limits": ["Sparse XYZ cells are not a percentage of places or roads covered.",
                       "Directed reachability uses one start, no heading, no live traffic and no route budget.",
                       "Tile integrity, address records and nearby roads do not establish approved taxi stops.",
                       "No iOS rendering, device, GPS or live server checks."]}


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--site", type=Path, help="Local Vision 01 directory with online.json, catalog.json and releases")
    args = parser.parse_args()
    try:
        print(json.dumps(audit(args.site), ensure_ascii=False, indent=2))
    except (ValueError, OSError, KeyError, TypeError, sqlite3.Error, struct.error) as exc:
        parser.exit(1, f"Coverage audit failed: {exc}\n")


if __name__ == "__main__":
    main()
