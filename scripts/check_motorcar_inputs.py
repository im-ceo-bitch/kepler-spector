#!/usr/bin/env python3
"""Read-only audit of the two OSM inputs of Spector-Maps-01-06.zip.

Usage: python3 -B scripts/check_motorcar_inputs.py /path/to/Spector-Maps-01-06.zip
Add --edge-review (requires Python zstandard) to cross-check directed indices
and report inclusive zero-based BRT review ranges for these exact .sgr files.

This is an input inventory, not a routing policy implementation. It cannot
establish identity with a rebuilt motorcar graph, legal access or safe travel.
A BRT label flags an object for review; a missing label is not clearance.
No extraction, network request, or change to the app's graphs.
"""
import argparse
from collections import Counter
import hashlib
import io
import json
from pathlib import Path
import re
import struct
import zipfile
import zlib


PINS = {
    "sa-riyadh-ruh": {
        "osm": "a6da77ec90ae645bf52b0c7a49029d62f4a657a2ab763367823c741dfb03fe46",
        "graph": "9e7c55676475012071cdd92da392983c876e1e5ed336f8d32106b7e6ce06613b",
        "sgr": "4fa398c2747bc84e69be82aadad6a7b9bdb7e63fc489e563c7e9b0d76485d8cb",
        "counts": (1076322, 234990, 873, 344),
    },
    "uz-tashkent": {
        "osm": "ee9d9c3f2ff20d2eeba9e13af18578542103a15594b4215c88a2e49934b95e64",
        "graph": "d91930bf1e0262b9b1ccb2939059d1696c53781546e6227e5be049fbd04fb962",
        "sgr": "745d151ad403dc086928b5f21450c3897ab5b84ec617bd6ff8b6b7933c9b9433",
        "counts": (2496923, 497201, 5107, 438),
    },
}
ROOT = Path(__file__).resolve().parents[1]


def checked(archive, region, relative, key):
    info = archive.getinfo(f"data/cities/{region}/{relative}")
    if info.file_size > 32 * 1024 * 1024:
        raise ValueError(f"oversized {relative}")
    data = archive.read(info)
    if hashlib.sha256(data).hexdigest() != PINS[region][key]:
        raise ValueError(f"unexpected source version for {region}/{relative}")
    return data


# Only the pinned, zlib-compressed OSM PBF inputs are accepted above. Decode
# protobuf integer and byte fields without converting the map to OSM XML.
def integer(data, offset):
    value = 0
    for shift in range(0, 70, 7):
        byte = data[offset]
        value |= (byte & 127) << shift
        offset += 1
        if byte < 128:
            return value, offset
    raise ValueError("invalid varint")


def fields(data):
    pos = 0
    while pos < len(data):
        tag, pos = integer(data, pos)
        kind = tag & 7
        if kind == 0:
            value, pos = integer(data, pos)
        elif kind == 2:
            size, pos = integer(data, pos)
            value = data[pos:pos + size]
            pos += size
        else:
            raise ValueError("unsupported protobuf field")
        yield tag >> 3, value


def packed(data):
    pos = 0
    while pos < len(data):
        value, pos = integer(data, pos)
        yield value


def blocks(stream):
    while header := stream.read(4):
        meta = dict(fields(stream.read(int.from_bytes(header, "big"))))
        blob = dict(fields(stream.read(meta[3])))
        if meta[1] == b"OSMHeader":
            continue
        if meta[1] != b"OSMData":
            raise ValueError("unsupported block")
        yield blob[1] if 1 in blob else zlib.decompress(blob[3])


def inventory(data, region):
    counts, modes = Counter(), Counter()
    ways, brt, bans, designated = set(), set(), set(), set()
    examples = {}
    exceptions = []
    for block in blocks(io.BytesIO(data)):
        for key, value in fields(block):
            if key == 1:
                strings = [s.decode("utf-8") for _, s in fields(value)]
                specific = {i for i, s in enumerate(strings) if {"taxi", "psv"}.intersection(s.split(":"))}
                continue
            if key != 2:
                continue
            for kind, obj in fields(value):
                row = dict(fields(obj))
                if kind == 2:  # DenseNodes, keys_vals uses a zero delimiter per node.
                    n = sum(byte < 128 for byte in row[1])
                    counts["nodes"] += n
                    if specific and row.get(10):
                        tags = iter(packed(row[10]))
                        for _ in range(n):
                            while (k := next(tags)) != 0:
                                v = next(tags)
                                if k in specific:
                                    modes[f"node {strings[k]}={strings[v]}"] += 1
                        if next(tags, None) is not None:
                            raise ValueError("mismatched dense node tags")
                    continue
                label = {1: "node", 3: "way", 4: "relation"}[kind]
                counts[label + "s"] += 1
                pairs = zip(packed(row.get(2, b"")), packed(row.get(3, b"")))
                tags = {strings[k]: strings[v] for k, v in pairs}
                for name, content in tags.items():
                    if {"taxi", "psv"}.intersection(name.split(":")):
                        modes[f"{label} {name}={content}"] += 1
                if kind == 4 and tags.get("type", "").split(":")[0] == "restriction":
                    counts["restrictions"] += 1
                    exempt = {part.strip() for part in tags.get("except", "").split(";")}
                    if exempt.intersection({"taxi", "psv"}):
                        exceptions.append({"relation": row[1], "except": tags["except"]})
                if kind != 3:
                    continue
                way = row[1]
                if "highway" in tags:
                    counts["highways"] += 1
                    if any("BRT" in tags.get(name, "") for name in ("name", "name:ar", "name:en")):
                        brt.add(way)
                if not any({"taxi", "psv"}.intersection(name.split(":")) for name in tags):
                    continue
                ways.add(way)
                if tags.get("psv") == "designated":
                    designated.add(way)
                if tags.get("access") in ("no", "private") or tags.get("motorcar") == "no":
                    bans.add(way)
                if tags.get("taxi") or tags.get("psv") == "no":
                    examples[way] = {k: v for k, v in tags.items()
                                     if k in ("motor_vehicle:lanes", "access", "motorcar", "taxi", "psv")}
    if tuple(counts[k] for k in ("nodes", "ways", "relations", "restrictions")) != PINS[region]["counts"]:
        raise ValueError(f"{region} incomplete input scan: {counts}")
    groups = {"taxi_or_psv": ways, "tagged_with_access_no_private_or_motorcar_no": bans,
              "psv_designated": designated, "brt_name": brt, "brt_name_and_psv_or_taxi": brt & ways}
    return {"counts": counts, "mode_tags": modes, "mode_examples": examples,
            "exceptions": exceptions, "raw_way_counts": {k: len(v) for k, v in groups.items()}}, groups


def ranges(ids):
    result = []
    for edge in ids:
        if result and result[-1][1] + 1 == edge:
            result[-1][1] = edge
        else:
            result.append([edge, edge])
    return result


def projection(archive, region, groups):
    # Match only the fixed field prefix in this pinned graph serialization.
    # Compare both endpoints at every index before reporting any review IDs.
    import zstandard
    source = checked(archive, region, "objects/graph.zst", "graph")
    sgr = (ROOT / "Spector/Resources/SpectorRouting" / (region + ".sgr")).read_bytes()
    if hashlib.sha256(sgr).hexdigest() != PINS[region]["sgr"]:
        raise ValueError(f"{region} unknown projection")
    n, total = struct.unpack_from("<II", sgr, 88)
    edge_prefix = re.compile(rb'\{"from":(\d+),"to":(\d+),"osm_way":(\d+),"segment":\d+,"direction":"(?:forward|reverse)"')
    selected = {key: set() for key in groups}
    ids = {key: [] for key in groups}
    target = set.union(*groups.values())
    count, pending = 0, b""
    with zstandard.ZstdDecompressor().stream_reader(io.BytesIO(source)) as reader:
        while chunk := reader.read(1024 * 1024):
            block = pending + chunk
            if not pending and count == 0 and not block.startswith(b'{"sha256":"' + sgr[8:40].hex().encode() + b'"'):
                raise ValueError("source graph mismatch")
            end = 0
            for match in edge_prefix.finditer(block):
                start, finish, way = map(int, match.groups())
                if struct.unpack_from("<II", sgr, 144 + 8*n + 16*count) != (start, finish):
                    raise ValueError(f"{region} edge index mismatch: {count}")
                if way in target:
                    for key, ways in groups.items():
                        if way in ways:
                            selected[key].add(way)
                            ids[key].append(count)
                count += 1
                end = match.end()
            pending = block[max(end, len(block) - 256):]
    if count != total:
        raise ValueError(f"{region} edge count mismatch: {count}/{total}")
    return {"directed_edges": total, "sgr_sha256": PINS[region]["sgr"],
            "represented_ways": {k: len(v) for k, v in selected.items()},
            "represented_edges": {k: len(v) for k, v in ids.items()},
            "brt_review_ranges": ranges(ids["brt_name"])}


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("archive", type=Path)
    parser.add_argument("--edge-review", action="store_true")
    args = parser.parse_args()
    report = {"scope": "Source tags only. No assertion of safety, legal access, or motorcar graph equivalence."}
    with zipfile.ZipFile(args.archive) as archive:
        for region in PINS:
            data = checked(archive, region, f"inputs/{region}.osm.pbf", "osm")
            result, groups = inventory(data, region)
            if args.edge_review:
                result["projection"] = projection(archive, region, groups)
            report[region] = result
    print(json.dumps(report, indent=2, sort_keys=True))


if __name__ == "__main__":
    main()
