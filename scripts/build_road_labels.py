#!/usr/bin/env python3
"""Product 05. Verify the bundled road labels without a network or source archive.

To reproduce them, pass --source /path/to/Spector-Maps-01-06.zip (zstd CLI).
With --write, regenerate only the two JSON files after verifying the graphs.
Labels are OSM-derived data (© OpenStreetMap contributors, ODbL-1.0).
They describe roads, not a private-car permission or a verified stopping point.
"""
import argparse
from functools import lru_cache
from hashlib import sha256
import json
import math
from pathlib import Path
import struct
import subprocess
import tempfile
import unicodedata
from zipfile import ZipFile

from export_atlas_routing import HEADER, PILOTS, ROOT, require

OUT = ROOT / "SpectorVision/road-labels"
ROAD = ROOT / "SpectorRouting"
PINS = {
    "sa-riyadh-ruh": "00a053385c1bcf1c941b088597889748e220c8e6a50335b9eb07972af69eb78f",
    "uz-tashkent": "089c4cbb9b613ade76e68bd229629afe6b09d1e7d09e8e2fe8f73528b86c4b2f",
}
FIELDS = ("name", "name_ar", "name_en", "road_ref")


@lru_cache(maxsize=4096)
def clean(value):
    if value is None:
        return ""
    require(isinstance(value, str), "Unexpected road label type")
    text = unicodedata.normalize("NFC", " ".join(value.split()))
    # Reject formatting controls (including bidi overrides), private-use
    # characters and oversized fields. Never infer names from nearby roads.
    return text if text.isprintable() and len(text.encode()) <= 256 else ""


class GraphReader:
    """Strict reader for the compact, pinned Rust envelope used by the exporter."""
    def __init__(self, stream, digest):
        prefix = ('{"sha256":"' + digest + '","graph":').encode()
        require(stream.read(len(prefix)) == prefix, "Wrong graph envelope")
        self.stream = stream
        self.hash = sha256()
        self.buffer = b""
        self.cursor = self.size = 0
        self.last = b""

    def next_chunk(self):
        data = self.stream.read(512 * 1024)
        if not data:
            return False
        self.size += len(data)
        require(self.size <= 512 * 1024**2, "Graph exceeds source limit")
        # Only the inner graph is fingerprinted, not the envelope's final brace.
        self.hash.update(self.last + data[:-1])
        self.last = data[-1:]
        self.buffer = self.buffer[self.cursor:] + data
        self.cursor = 0
        return True

    def take(self, separator):
        while True:
            end = self.buffer.find(separator, self.cursor)
            if end >= 0:
                row = self.buffer[self.cursor:end]
                self.cursor = end + len(separator)
                return row
            require(len(self.buffer) - self.cursor < 65536 and self.next_chunk(), "Broken graph records")

    def rows(self, count, field, end):
        # A literal unescaped JSON key cannot occur in a JSON string.
        for i in range(count):
            part = self.take(b"," + field if i + 1 < count else end)
            yield json.loads((field + part if i else part).decode())

    def finish(self, digest):
        while self.next_chunk():
            self.cursor = len(self.buffer)
        require(self.last == b"}" and self.hash.hexdigest() == digest, "Wrong graph hash")


def build(stream, city, region, sgr, nodes, edges):
    pin = region["graph_sha256"]
    graph = GraphReader(stream, pin)
    header = json.loads(graph.take(b',"nodes":[') + b"}")
    source = header["source"]
    require(header["schema_version"] == 2 and header["profile"] == city["pin"]["graph_profile"]
            and header["profile"] == "regional-taxi-mapped-v2" and source["license"] == "ODbL-1.0"
            and source["region"] == region["id"] and source["map_release"] == city["pin"]["map_release"]
            and source["manifest_sha256"] == city["source_manifest_sha256"]
            and (header["stats"]["nodes"], header["stats"]["directed_edges"]) == (nodes, edges),
            "Source graph release mismatch")
    offset = HEADER.size
    for row in graph.rows(nodes, b'{"osm_id":', b'],"edges":['):
        point = row["coordinate"]
        require(struct.unpack_from("<ii", sgr, offset) == (round(point["lon"]*1e7), round(point["lat"]*1e7)),
                "Node sequence mismatch")
        offset += 8
    names, runs = {}, []
    for i, edge in enumerate(graph.rows(edges, b'{"from":', b'],"forbidden_turns":[')):
        mm = max(1, round(edge["length_m"] * 1000))
        ms = math.ceil(edge["length_m"] * 3600 / edge["baseline_speed_kmh"])
        require(struct.unpack_from("<4I", sgr, offset) == (edge["from"], edge["to"], mm, ms),
                f"Directed edge {i} does not match the SGR")
        offset += 16
        key = tuple(clean(edge[f]) for f in FIELDS)
        if not any(key):
            continue
        index = names.setdefault(key, len(names))
        if runs and runs[-1][2] == index and runs[-1][0] + runs[-1][1] == i:
            runs[-1][1] += 1
        else:
            runs.append([i, 1, index])
    graph.finish(pin)
    data = {"schema": 1, "graph_sha256": pin, "edges": edges, "names": list(names), "runs": runs}
    return (json.dumps(data, ensure_ascii=False, separators=(",", ":")) + "\n").encode()


def regenerate(archive, region, sgr, nodes, edges):
    key = region["id"]
    folder = f"data/cities/{key}/"
    require(archive.getinfo(folder + "city.json").file_size < 65536, "Invalid manifest size")
    city = json.loads(archive.read(folder + "city.json"))
    obj = city["objects"]["graph"]
    objpath = folder + "objects/graph.zst"
    require(city["pin"]["region_id"] == key and city["pin"]["graph_sha256"] == region["graph_sha256"]
            and city["objects"]["tiles"]["sha256"] == region["archive_sha256"]
            and city["bounds"] == region["bounds"] and obj["path"] == "graph.zst"
            and archive.getinfo(objpath).file_size == obj["bytes"] < 64 * 1024**2,
            "Mismatched source archive")
    # Only one compressed graph in scratch. Stream its decoded rows directly.
    with tempfile.TemporaryFile() as compressed, archive.open(objpath) as src:
        digest = sha256()
        while block := src.read(512 * 1024):
            digest.update(block)
            compressed.write(block)
        require(digest.hexdigest() == obj["sha256"], "Damaged compressed graph")
        compressed.seek(0)
        with subprocess.Popen(["zstd", "-qdc"], stdin=compressed, stdout=subprocess.PIPE) as decoder:
            output = build(decoder.stdout, city, region, sgr, nodes, edges)
            require(decoder.wait() == 0, "zstd failed")
    return output


def verify(data, region, edges):
    key = region["id"]
    table = json.loads(data)
    names, runs = table["names"], table["runs"]
    require(table["schema"] == 1 and table["graph_sha256"] == region["graph_sha256"]
            and table["edges"] == edges and 0 < len(names) <= len(runs) <= edges, "Invalid table")
    require(all(len(row) == 4 and any(row) and all(clean(x) == x for x in row) for row in names)
            and len(set(map(tuple, names))) == len(names), "Invalid names")
    end, previous, used, covered = 0, None, set(), [0] * 4
    for first, count, index in runs:
        require(first >= end and count > 0 and first + count <= edges and 0 <= index < len(names)
                and (first != end or previous != index), "Unsorted, overlapping or unmerged runs")
        previous, end = index, first + count
        used.add(index)
        for field, value in enumerate(names[index]):
            if value:
                covered[field] += count
    require(len(used) == len(names), "Orphan road name")
    digest = sha256(data).hexdigest()
    print(key, digest, len(data), "bytes,", len(names), "labels,", len(runs), "runs,",
          sum(r[1] for r in runs), "of", edges, "edges,", dict(zip(FIELDS, covered)))
    require(digest == PINS[key], "Label pin mismatch")


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--source", type=Path)
    parser.add_argument("--write", action="store_true")
    args = parser.parse_args()
    if args.write and not args.source:
        parser.error("--write requires --source")
    regions = json.loads((ROOT / "SpectorAtlas/atlas.json").read_bytes())["regions"]
    pending = {}
    for region in regions:
        key = region["id"]
        if key not in PILOTS:
            continue
        path = OUT / (key + ".json")
        sgr = (ROAD / (key + ".sgr")).read_bytes()
        magic, graph, tiles, city, nodes, edges, *_ = HEADER.unpack_from(sgr)
        require(magic == b"SPCTRT01" and city.rstrip(b"\0").decode() == key
                and graph.hex() == region["graph_sha256"] and tiles.hex() == region["archive_sha256"]
                and sha256(sgr).hexdigest() + "  " + key + ".sgr" in (ROAD / "SHA256SUMS").read_text().splitlines(),
                "SGR release mismatch")
        if args.source:
            with ZipFile(args.source) as archive:
                blob = regenerate(archive, region, sgr, nodes, edges)
        else:
            blob = path.read_bytes()
        verify(blob, region, edges)
        if args.source and not args.write:
            require(path.read_bytes() == blob, "Road labels differ from source")
        pending[path] = blob
    require(len(pending) == len(PILOTS), "Missing graph")
    if args.write:
        OUT.mkdir(exist_ok=True)
        for path, blob in pending.items():
            path.write_bytes(blob)


if __name__ == "__main__":
    main()
