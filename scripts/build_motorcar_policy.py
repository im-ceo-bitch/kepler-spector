#!/usr/bin/env python3
"""Build and audit a private-car subset of the two pinned Spector road graphs.

Default mode verifies every flag and junction against the bundled .sgr files.
Pass --source /path/to/Spector-Maps-01-06.zip (requires Python zstandard) to
also reproduce from OSM inputs and the original graphs. --write writes only
the two verified flag tables. Map data © OpenStreetMap contributors, ODbL 1.0.
"""
import argparse
from array import array
import base64
from collections import Counter
from hashlib import sha256
import io
import json
import math
from pathlib import Path
import re
import struct
import sys
from zipfile import ZipFile

from build_road_labels import GraphReader
from check_motorcar_inputs import PINS, ROOT, blocks, checked, fields, packed
from export_atlas_routing import HEADER, require


RESOURCES = ROOT / "Spector/Resources"
OUT = RESOURCES / "SpectorVision/motorcar"
FINGERPRINTS = {
    "sa-riyadh-ruh": "b7a20c90e5263c74be83149efca1cd7b056e286da0d8bfc1c2cfc1fcf7a65bb4",
    "uz-tashkent": "d1ee3daf7dc28d8049ebf6d13ebd8960e7580cad3781572a7a5f4da535d17583",
}
DENY, ROUNDABOUT, LINK, MOTORWAY, JUNCTION, MINI, TOLL = 1, 2, 4, 8, 16, 32, 64
MODES = ("motorcar", "motor_vehicle", "vehicle", "access")
PHYSICAL = ("maxheight", "maxwidth", "maxlength", "maxweight", "maxaxleload", "maxweightrating")
ROADS = {"residential", "unclassified", "living_street", "service", "motorway",
         "primary", "trunk", "secondary", "tertiary"}
NO = {"no", "false", "0"}


def physical_ok(head, parts, value):
    # Ordinary non-commercial car only. Never infer an exemption for
    # tall vehicles, trailers or loads. Unknown units fail closed.
    if parts:
        return parts == ["signed"]  # Presence of signage, not a limit.
    if head not in ("maxheight", "maxweight"):
        return False
    suffix = "m" if head == "maxheight" else "t"
    number = re.fullmatch(r"([0-9]+(?:[.,][0-9]+)?) *(?:" + suffix + ")?", value.strip())
    if not number:
        return False
    return float(number.group(1).replace(",", ".")) >= (3.0 if head == "maxheight" else 3.5)


def unsupported(tags, node=False):
    # Intentionally stricter than an access hierarchy. Do not assume that
    # an ambiguous override, gate or reserved lane is safe for this car.
    for key, value in tags.items():
        head, *parts = key.split(":")
        if head in MODES + ("oneway", "maxspeed") and {"conditional", "lanes"}.intersection(parts):
            return "conditional_or_lane"
        if head in PHYSICAL and (not parts or not {"hgv", "bus", "psv"}.intersection(parts)):
            if not physical_ok(head, parts, value):
                return "vehicle_dimensions"
        if (node and key == "bus" and value == "yes"
                and tags.get("public_transport") == "stop_position"):
            # A vehicle stopping here does not reserve the whole carriageway.
            continue
        if head in ("psv", "taxi", "bus") and value not in NO:
            return "public_transport"
        if head == "lanes" and {"psv", "bus", "taxi"}.intersection(parts):
            return "reserved_lanes"
        if head == "busway" and value not in NO:
            return "reserved_lanes"
        if head in ("oneway", "maxspeed", "toll") and {"psv", "taxi"}.intersection(parts):
            return "mode_override"
    # A gate next to a public highway is not itself proof of a public route.
    # Require independent explicit motor access, no lock and no opening hours.
    open_gate = (node and tags.get("barrier") == "gate" and tags.get("locked") == "no"
                 and "opening_hours" not in tags and any(tags.get(k) == "yes" for k in MODES[:2]))
    if not open_gate and tags.get("barrier", "no") not in ("no", "entrance", "cattle_grid", "toll_booth"):
        return "barrier"
    if any(tags.get(k, "no") not in NO for k in ("ford", "construction", "proposed", "impassable")):
        return "closed_or_ford"
    if tags.get("smoothness") in ("very_bad", "horrible", "very_horrible", "impassable"):
        return "surface"
    return None


def access(tags, forward):
    direction = "forward" if forward else "backward"
    for mode in MODES:
        for name in (mode, mode + ":" + direction):
            if name in tags and tags[name] not in ("yes", "permissive", "designated"):
                return "restricted"
    return None


def way_policy(tags):
    road = tags["highway"]
    if road.removesuffix("_link") not in ROADS:
        return "unsupported_road", "unsupported_road"
    if any("BRT" in value.upper() for key, value in tags.items()
           if key.split(":")[0] in ("name", "alt_name", "ref", "official_name")):
        return "brt", "brt"
    if tags.get("area") == "yes" or tags.get("service") in (
            "driveway", "emergency_access", "drive-through", "parking_aisle"):
        return "access_type", "access_type"
    reason = unsupported(tags)
    if reason:
        return reason, reason
    if tags.get("junction") not in (None, "roundabout", "circular"):
        return "unknown_junction", "unknown_junction"
    default = "yes" if tags.get("junction") == "roundabout" or road in ("motorway", "motorway_link") else "no"
    rules = [tags[k] for k in ("oneway:motorcar", "oneway:motor_vehicle", "oneway:vehicle", "oneway")
             if k in tags] or [default]
    forward = all(rule in NO or rule in ("yes", "1", "true") for rule in rules)
    reverse = all(rule in NO or rule == "-1" for rule in rules)
    return (access(tags, True) if forward else "direction",
            access(tags, False) if reverse else "direction")


def deltas(data):
    value = 0
    for n in packed(data):
        value += (n >> 1) ^ -(n & 1)
        yield value


def turn_agrees(tags):
    # Existing SGR states carry all generic and via-way turn restrictions.
    # Never reuse them if the taxi profile is exempt but a car is not.
    if any(k.split(":")[0] == "restriction" and {"taxi", "psv"}.intersection(k.split(":"))
           for k in tags):
        return False
    exceptions = set(map(str.strip, tags.get("except", "").split(";")))
    return not exceptions.intersection(("taxi", "psv")) or bool(exceptions.intersection(MODES[:3]))


def osm_inventory(data, region):
    ways, blocked, mini, booths = {}, {}, set(), set()
    counts = Counter()

    def node(identity, tags):
        if not tags:
            return
        reason = unsupported(tags, node=True) or access(tags, True) or access(tags, False)
        if reason:
            blocked[identity] = "node_" + reason
        if tags.get("highway") == "mini_roundabout":
            mini.add(identity)
        if tags.get("barrier") == "toll_booth" or tags.get("toll", "no") not in NO:
            booths.add(identity)

    for block in blocks(io.BytesIO(data)):
        for key, value in fields(block):
            if key == 1:
                strings = [s.decode() for _, s in fields(value)]
            if key != 2:
                continue
            for kind, raw in fields(value):
                row = dict(fields(raw))
                if kind == 2:
                    tags = iter(packed(row.get(10, b"")))
                    for identity in deltas(row[1]):
                        counts["nodes"] += 1
                        if not row.get(10):
                            continue
                        fields_by_name = {}
                        while (k := next(tags)) != 0:
                            fields_by_name[strings[k]] = strings[next(tags)]
                        node(identity, fields_by_name)
                    require(next(tags, None) is None, "Dense node tag mismatch")
                    continue
                tags = {strings[k]: strings[v] for k, v in zip(
                    packed(row.get(2, b"")), packed(row.get(3, b"")), strict=True)}
                if kind == 1:
                    counts["nodes"] += 1
                    node((row[1] >> 1) ^ -(row[1] & 1), tags)
                elif kind == 3:
                    counts["ways"] += 1
                    if "highway" in tags:
                        ways[row[1]] = (tuple(deltas(row[8])), way_policy(tags))
                elif kind == 4:
                    counts["relations"] += 1
                    if tags.get("type", "").split(":")[0] == "restriction":
                        counts["restrictions"] += 1
                        require(turn_agrees(tags), f"Rebuild car turns first, relation {row[1]}")
                else:
                    raise ValueError("Unexpected primitive group")
    require(tuple(counts[k] for k in ("nodes", "ways", "relations", "restrictions")) ==
            PINS[region]["counts"], "Incomplete PBF")
    return ways, blocked, mini, booths


def classify(archive, region, sgr):
    import zstandard
    key = region["id"]
    osm = checked(archive, key, f"inputs/{key}.osm.pbf", "osm")
    ways, blocked, mini, booths = osm_inventory(osm, key)
    _, _, _, _, n, count, *_ = HEADER.unpack_from(sgr)
    source = checked(archive, key, "objects/graph.zst", "graph")
    with zstandard.ZstdDecompressor().stream_reader(io.BytesIO(source)) as stream:
        graph = GraphReader(stream, region["graph_sha256"])
        header = json.loads(graph.take(b',"nodes":[') + b"}")
        stats = header["stats"]
        require(header["schema_version"] == 2 and header["profile"] == "regional-taxi-mapped-v2"
                and header["source"]["region"] == key and stats["nodes"] == n
                and stats["directed_edges"] == count and stats["unresolved_restrictions"] == 0
                and stats["restriction_relations"] == PINS[key]["counts"][3],
                "Unknown turn scope or release")
        ids = []
        offset = HEADER.size
        for row in graph.rows(n, b'{"osm_id":', b'],"edges":['):
            pt = row["coordinate"]
            require(struct.unpack_from("<ii", sgr, offset) == (round(pt["lon"]*1e7), round(pt["lat"]*1e7)),
                    "Node sequence mismatch")
            ids.append(row["osm_id"])
            offset += 8
        result = bytearray(count)
        reasons = Counter()
        for i, edge in enumerate(graph.rows(count, b'{"from":', b'],"forbidden_turns":[')):
            u, v = edge["from"], edge["to"]
            mm = max(1, round(edge["length_m"] * 1000))
            ms = math.ceil(edge["length_m"] * 3600 / edge["baseline_speed_kmh"])
            require(struct.unpack_from("<4I", sgr, offset) == (u, v, mm, ms), f"SGR edge mismatch {i}")
            offset += 16
            a, b = ids[u], ids[v]
            refs, directions = ways[edge["osm_way"]]
            reverse = ("forward", "reverse").index(edge["direction"])
            j = edge["segment"]
            require((a, b) == (refs[j + reverse], refs[j + 1 - reverse]), "Wrong way segment")
            reason = directions[reverse] or blocked.get(a) or blocked.get(b)
            if reason:
                reasons[reason] += 1
                result[i] = DENY
                continue
            result[i] = (ROUNDABOUT * edge["roundabout"] + LINK * edge["link"]
                         + MOTORWAY * (edge["class"] == "motorway") + MINI * (b in mini)
                         + TOLL * (edge["toll"] or b in booths))
        graph.finish(region["graph_sha256"])
        print(key, "excluded by first reason", dict(sorted(reasons.items())), flush=True)
    return result


def choices(sgr, flags, validate):
    # A choice at the end of the incoming base state, after car exclusions.
    # Extra via-way states can remove further options. This bit is for cues
    # only and is never used to decide whether a turn is legal.
    _, _, _, _, nodes, edges, states, *_ = HEADER.unpack_from(sgr)
    require(len(flags) == edges and edges <= states <= 1_000_000, "Edge inventory mismatch")
    words = array("I", sgr)
    if sys.byteorder != "little":
        words.byteswap()
    require(words.itemsize == 4, "32 bit words needed")
    roads = HEADER.size // 4 + 2 * nodes
    extras = roads + 4 * edges
    offsets = extras + states - edges
    arcs = offsets + states + 1
    for edge, value in enumerate(flags):
        if value & DENY:
            require(value == DENY, "Restricted edge with mixed attributes")
            continue
        first, last = words[offsets + edge], words[offsets + edge + 1]
        targets = set()
        if last - first >= 2:
            start = words[roads + edge * 4]
            for i in range(first, last):
                state = words[arcs + i]
                turn = state if state < edges else words[extras + state - edges]
                end = words[roads + 4 * turn + 1]
                if end != start and not flags[turn] & DENY:
                    targets.add(end)
        if validate:
            require(bool(value & JUNCTION) == (len(targets) > 1), f"Bad junction bit at {edge}")
        elif len(targets) > 1:
            flags[edge] |= JUNCTION


def encode(flags):
    # Most edges are ordinary segments or junctions. A high bit denotes
    # a run of 1–64 such edges, other bytes literally store all seven flags.
    encoded = bytearray()
    i = 0
    while i < len(flags):
        start = i
        first = flags[i]
        i += 1
        if first not in (0, JUNCTION):
            encoded.append(first)
            continue
        while i < min(start + 64, len(flags)) and flags[i] == first:
            i += 1
        encoded.append((128 if not first else 192) + i - start - 1)
    return bytes(encoded)


def decode(encoded, count):
    flags = bytearray()
    for byte in encoded:
        if byte < 128:
            flags.append(byte)
        else:
            flags.extend(bytes([0 if byte < 192 else JUNCTION]) * ((byte & 63) + 1))
        require(len(flags) <= count, "Run overrun")
    require(len(flags) == count, "Missing edges")
    return flags


def build(archive, region, sgr):
    flags = classify(archive, region, sgr)
    choices(sgr, flags, False)
    record = {"schema": 1, "region": region["id"], "graph_sha256": region["graph_sha256"],
              "archive_sha256": region["archive_sha256"], "edges": len(flags),
              "packed": base64.b64encode(encode(flags)).decode()}
    return (json.dumps(record, separators=(",", ":")) + "\n").encode()


def verify(blob, region, sgr):
    table = json.loads(blob)
    count = HEADER.unpack_from(sgr)[5]
    require(table["schema"] == 1 and table["region"] == region["id"]
            and table["graph_sha256"] == region["graph_sha256"]
            and table["archive_sha256"] == region["archive_sha256"] and table["edges"] == count,
            "Wrong car policy region")
    raw = base64.b64decode(table["packed"], validate=True)
    flags = decode(raw, count)
    require(encode(flags) == raw, "Non-canonical flag encoding")
    choices(sgr, flags, True)
    key = region["id"]
    digest = sha256(blob).hexdigest()
    print(key, digest, len(blob), "bytes", count, "edges",
          dict(zip(("deny", "roundabout", "link", "motorway", "junction", "mini", "toll"),
                   (sum(bool(v & bit) for v in flags) for bit in (1, 2, 4, 8, 16, 32, 64)))), flush=True)
    require(digest == FINGERPRINTS[key], "Policy pin mismatch")


def tests():
    normal = {"highway": "primary"}
    for tags in ({"access": "private", "taxi": "yes"}, {"psv": "yes"}, {"name": "BRT12"},
                 {"barrier": "gate", "access": "yes"}, {"oneway": "alternating"}, {"motorcar": "no"},
                 {"vehicle:conditional": "yes"}, {"maxheight": "2.1"}, {"motor_vehicle:lanes": "yes|no"}):
        require(all(way_policy(normal | tags)), "Unclear access accepted")
    gate = {"barrier": "gate", "locked": "no", "motor_vehicle": "yes"}
    require(not unsupported(gate, node=True), "Explicitly unlocked motor access")
    for extra in ({"locked": "yes"}, {"opening_hours": "24/7"}, {"motor_vehicle": "private"},
                  {"motor_vehicle": "yes", "motorcar": "no"}, {"access:conditional": "no @ (Su)"}):
        tags = gate | extra
        require(unsupported(tags, node=True) or access(tags, True), "Unverified gate")
    require(not unsupported({"bus": "yes", "public_transport": "stop_position"}, node=True), "Stop position")
    require(not unsupported({"maxweight": "3.5 t", "maxheight": "4.5"}), "Car clearance")
    require(unsupported({"maxheight": "unknown"}) and unsupported({"maxweight": "1"}), "Limit")
    require(way_policy(normal) == (None, None), "Known road rejected")
    require(way_policy(normal | {"oneway": "-1"}) == ("direction", None), "Reversed way")
    require(way_policy(normal | {"motorcar:backward": "no"}) == (None, "restricted"), "Back access")
    require(way_policy(normal | {"junction": "roundabout"}) == (None, "direction"), "Roundabout")
    require(not turn_agrees({"except": "taxi"}) and turn_agrees({"except": "motorcar;psv"}), "Turn profile")
    sample = bytes(128) + bytes(range(128)) + bytes([16]) * 65
    require(decode(encode(sample), len(sample)) == sample, "Broken run encoding")


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--source", type=Path)
    parser.add_argument("--write", action="store_true")
    args = parser.parse_args()
    if args.write and not args.source:
        parser.error("--write requires --source")
    tests()
    regions = json.loads((RESOURCES / "SpectorAtlas/atlas.json").read_bytes())["regions"]
    pending = {}
    for region in regions:
        key = region["id"]
        if key not in PINS:
            continue
        sgr = (RESOURCES / f"SpectorRouting/{key}.sgr").read_bytes()
        magic, graph, tiles, city, *_ = HEADER.unpack_from(sgr)
        require(magic == b"SPCTRT01" and city.rstrip(b"\0").decode() == key
                and graph.hex() == region["graph_sha256"] and tiles.hex() == region["archive_sha256"]
                and sha256(sgr).hexdigest() == PINS[key]["sgr"], "Unknown SGR version")
        path = OUT / (key + ".json")
        if args.source:
            with ZipFile(args.source) as archive:
                blob = build(archive, region, sgr)
            if not args.write:
                require(path.read_bytes() == blob, "Policy differs from source")
        else:
            blob = path.read_bytes()
        verify(blob, region, sgr)
        pending[path] = blob
    require(len(pending) == len(PINS), "Missing region")
    if args.write:
        OUT.mkdir(exist_ok=True)
        for path, blob in pending.items():
            path.write_bytes(blob)


if __name__ == "__main__":
    main()
