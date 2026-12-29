#!/usr/bin/env python3
"""Cross-check both offline networks against the original, pinned city graphs.

python3 scripts/verify_atlas_network.py --cities /path/to/data/cities
Requires Python 3.10+, zstd and temporary space for one decompressed graph.
No calls to the exporter. No network access. Prints one JSON report per city.
"""
import argparse
from array import array
import codecs
import hashlib
import json
from itertools import chain
import math
import mmap
from pathlib import Path
import struct
import subprocess
import sys
import tempfile

RESOURCES = Path(__file__).resolve().parents[1] / "Spector/Resources"
PILOTS = ("uz-tashkent", "sa-riyadh-ruh")


def check(test, message):
    if not test:
        raise ValueError(message)


def records(blob, start, stop):
    """Iterate the compact JSON array without retaining every road's metadata."""
    text = ""
    decode = codecs.getincrementaldecoder("utf-8")().decode
    parse = json.JSONDecoder().raw_decode
    while start < stop:
        end = min(stop, start + 1024 * 1024)
        text += decode(blob[start:end], final=end == stop)
        pos = 0
        while pos < len(text):
            if text[pos] == ",":
                pos += 1
                continue
            try:
                row, pos = parse(text, pos)
            except json.JSONDecodeError:
                if end == stop:
                    raise
                break   # object crosses a chunk boundary
            yield row
        text = text[pos:]
        start = end


def graph_sections(blob, region):
    pin = region["graph_sha256"]

    def locate(marker, start=0):
        position = blob.find(marker, start)
        check(position >= 0, f"missing graph marker {marker}")
        return position

    first = locate(b'"graph":') + len(b'"graph":')
    check(hashlib.sha256(memoryview(blob)[first:-1]).hexdigest() == pin, "raw graph fingerprint")
    a = locate(b'"nodes":[') + len(b'"nodes":[')
    b = locate(b'],"edges":[', a)
    c = b + len(b'],"edges":[')
    d = locate(b'],"forbidden_turns":[', c)
    header = json.loads(blob[:a] + blob[b:c] + blob[d:])
    graph = header["graph"]
    check(header["sha256"] == pin and graph["schema_version"] == 2
          and graph["profile"] == "regional-taxi-mapped-v2"
          and graph["source"]["region"] == graph["region_policy"]["region_id"] == region["id"],
          "graph identity")
    # This verifier supports only rectangular pilots. Never silently treat a
    # polygon, hole or secondary service area as its rectangular envelope.
    w, s, e, n = region["bounds"]
    ring = [{"lon": x, "lat": y} for x, y in [(w, s), (e, s), (e, n), (w, n), (w, s)]]
    check(graph["region_policy"]["coverage"] == [[ring]], "unexpected coverage policy")
    return graph, records(blob, a, b), records(blob, c, d)


class Network:
    """Decode SPCTRT01 with explicit byte offsets and little-endian values."""
    def __init__(self, blob, region):
        check(blob[:8] == b"SPCTRT01" and blob[8:40].hex() == region["graph_sha256"]
              and blob[40:72].hex() == region["archive_sha256"]
              and blob[72:88] == region["id"].encode().ljust(16, b"\0"), "network identity")
        nodes, edges, states, arcs, cols, rows, refs, self.speed = struct.unpack_from("<8I", blob, 88)
        self.bounds = struct.unpack_from("<4i", blob, 120)
        check(self.bounds == tuple(round(v * 1e7) for v in region["bounds"]), "network bounds")
        self.step, reserved = struct.unpack_from("<II", blob, 136)
        w, s, e, n = self.bounds
        check(states >= edges > 0 and self.step == 25000 and reserved == 0
              and (cols, rows) == (1 + (e-w)//self.step, 1 + (n-s)//self.step), "network layout")
        self.cols = cols
        pos = 144

        def take(count, width=1, code="I"):
            nonlocal pos
            end = pos + count * width * 4
            check(end <= len(blob), "truncated network")
            data = memoryview(blob)[pos:end]
            pos = end
            if width > 1:
                return list(struct.iter_unpack("<" + code * width, data))
            values = array(code)
            check(values.itemsize == 4, "requires 32-bit array elements")
            values.frombytes(data)
            if sys.byteorder != "little":
                values.byteswap()
            return values

        self.xy = take(nodes, 2, "i")
        self.road = take(edges, 4)
        self.extra = take(states - edges)
        self.turn = take(states + 1)
        self.arcs = take(arcs)
        self.cell = take(cols * rows + 1)
        self.refs = take(refs)
        check(pos == len(blob), "trailing bytes")
        for index, size in [(self.cell, refs), (self.turn, arcs)]:
            check(index[0] == 0 and index[-1] == size
                  and all(a <= b for a, b in zip(index, index[1:])), "invalid offsets")
        check(max(self.extra, default=0) < edges and max(self.arcs, default=0) < states,
              "invalid state reference")


def check_roads(net, nodes, edges):
    count = 0
    for count, node in enumerate(nodes, 1):
        coord = node["coordinate"]
        x, y = net.xy[count - 1]
        check(abs(x - coord["lon"] * 1e7) < .5 and abs(y - coord["lat"] * 1e7) < .5,
              f"coordinate {count - 1}")
    check(count == len(net.xy), "node count")
    outgoing = [[] for _ in net.xy]
    active = bytearray(len(net.road))
    segments = []
    west, south, east, north = net.bounds
    cursor = net.cell[:]
    reverse = 0
    for i, edge in enumerate(edges):
        a, b, mm, ms = net.road[i]
        check((a, b) == (edge["from"], edge["to"]) and a != b and mm > 0 and ms > 0
              and edge["direction"] in ("forward", "reverse")
              and mm == max(1, round(edge["length_m"] * 1000))
              and ms == math.ceil(edge["length_m"] * 3600 / edge["baseline_speed_kmh"]),
              f"directed road or cost {i}")
        segments.append((edge["osm_way"], edge["segment"]))
        (x, y), (u, v) = net.xy[a], net.xy[b]
        if (x, y) == (u, v) or not (west <= x <= east and west <= u <= east
                                    and south <= y <= north and south <= v <= north):
            continue
        active[i] = 1
        reverse += edge["direction"] == "reverse"
        outgoing[a].append(i)
        check((net.speed * ms)**2 >= 1000000 * ((x-u)**2 + (y-v)**2), f"unsafe A* bound {i}")
        # Each cell must contain exactly the active roads whose bounding boxes
        # intersect that cell, in ascending source edge order.
        for row in range((min(y, v)-south)//net.step, 1 + (max(y, v)-south)//net.step):
            for col in range((min(x, u)-west)//net.step, 1 + (max(x, u)-west)//net.step):
                cell = row * net.cols + col
                check(cursor[cell] < net.cell[cell+1] and net.refs[cursor[cell]] == i, f"snap cell {cell}, road {i}")
                cursor[cell] += 1
    check(cursor[:-1] == net.cell[1:] and len(segments) == len(net.road), "surplus references or roads")
    return outgoing, active, segments, reverse


def check_turns(net, graph, outgoing, active, segments):
    """Check equality of legal exits, including missing turns and surplus ones.

    Retain the longest suffix of the actual drive that is a proper
    prefix of any via rule. Check all suffixes
    of that history, so overlaps and simultaneous only/no rules are tested.
    """
    banned = {(x["incoming"], x["outgoing"]) for x in graph["forbidden_turns"]}
    rules = graph.get("path_restrictions", [])
    prefixes = {tuple(r["edges"][:k]) for r in rules for k in range(2, len(r["edges"]))}
    starts = {r["edges"][0] for r in rules}
    count = len(net.road)
    history = {}
    pending = []
    check(len(banned) == graph["stats"]["forbidden_turns"]
          and len(rules) == graph["stats"]["path_restrictions"], "restriction counts")
    blocked = set()
    reversals = via = 0
    # Visiting a suffix for the first time appends its state to the queue.
    for state in chain(range(count), pending):
        path = (state,) if state < count else history[state]
        current = path[-1]
        a, b = net.road[current][:2]
        exits = {}
        for target in net.arcs[net.turn[state]:net.turn[state+1]]:
            edge = target if target < count else net.extra[target-count]
            check(edge not in exits, f"duplicate exit at {state}")
            exits[edge] = target
        relevant = []
        if len(path) > 1 or current in starts:
            for rule in rules:
                seq = rule["edges"]
                for k in range(1, min(len(path) + 1, len(seq))):
                    if tuple(seq[:k]) == path[-k:]:
                        if rule["only"] or k == len(seq)-1:
                            relevant.append((seq[k], rule["only"]))
        for other in outgoing[b] if active[current] else ():
            if (current, other) in banned:
                blocked.add((current, other))
                continue
            if net.road[other][1] == a and segments[current] == segments[other]:
                reversals += 1
                continue
            if any((other == required) != only for required, only in relevant):
                via += 1
                continue
            target = exits.pop(other, None)
            check(target is not None, f"missing legal transition {state} -> {other}")
            suffix = None
            if len(path) > 1 or current in starts:
                route = path + (other,)
                suffix = next((route[k:] for k in range(len(path)) if route[k:] in prefixes), None)
            if suffix is None:
                check(target == other, f"unexpected via state from {state} to {target}")
            else:
                check(target >= count, f"lost restriction context from {state} to {target}")
                if target not in history:
                    history[target] = suffix
                    pending.append(target)
                check(history[target] == suffix, f"incompatible histories at {target}")
        if exits:
            raise ValueError(f"illegal exit at {state}: {exits}")
    check(len(history) == len(net.extra), "unreachable via states")
    return dict(forbidden_turns=len(banned), via_rules=len(rules), via_states=len(history),
                blocked_pairs_in_coverage=len(blocked), rejected_reversals=reversals, rejected_via_exits=via)


def verify(cities, routing, region):
    city = cities / region["id"]
    meta = json.loads((city / "city.json").read_bytes())
    source = city / "objects/graph.zst"
    check(meta["pin"]["region_id"] == region["id"] and meta["bounds"] == region["bounds"]
          and meta["pin"]["graph_sha256"] == region["graph_sha256"]
          and meta["objects"]["tiles"]["sha256"] == region["archive_sha256"]
          and hashlib.sha256(source.read_bytes()).hexdigest() == meta["objects"]["graph"]["sha256"],
          "snapshot fingerprint")
    network = routing / (region["id"] + ".sgr")
    raw = network.read_bytes()
    digest = hashlib.sha256(raw).hexdigest()
    check(digest + "  " + network.name in (routing / "SHA256SUMS").read_text().splitlines(), "network digest")
    net = Network(raw, region)
    del raw
    with tempfile.TemporaryFile() as f:
        subprocess.run(["zstd", "-qdc", "--", str(source)], stdout=f, check=True)
        with mmap.mmap(f.fileno(), 0, access=mmap.ACCESS_READ) as blob:
            graph, nodes, edges = graph_sections(blob, region)
            check(graph["source"]["map_release"] == meta["pin"]["map_release"]
                  and graph["stats"]["nodes"] == len(net.xy)
                  and graph["stats"]["directed_edges"] == len(net.road), "release or inventory mismatch")
            outgoing, active, segments, reverse = check_roads(net, nodes, edges)
    turns = check_turns(net, graph, outgoing, active, segments)
    return dict(region=region["id"], sha256=digest, nodes=len(net.xy), directed_edges=len(net.road),
                active_edges=sum(active), active_reverse_edges=reverse, transitions=len(net.arcs),
                snap_refs=len(net.refs), **turns)


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--cities", required=True, type=Path)
    parser.add_argument("--atlas", type=Path, default=RESOURCES / "SpectorAtlas")
    parser.add_argument("--routing", type=Path, default=RESOURCES / "SpectorRouting")
    options = parser.parse_args()
    regions = json.loads((options.atlas / "atlas.json").read_bytes())["regions"]
    for city_id in PILOTS:
        region, = (r for r in regions if r["id"] == city_id)
        print(json.dumps(verify(options.cities, options.routing, region)), flush=True)
