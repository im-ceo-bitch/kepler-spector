#!/usr/bin/env python3
"""Build two deterministic, directed offline preview graphs from the checked city kit.

Run from the iOS repository with Python 3.10+ and the zstd CLI. The addresses,
ETA model, price and eligibility of a passenger order are outside this format.
"""
import argparse
from array import array
from hashlib import sha256
import json
import math
from pathlib import Path
import struct
import subprocess
import sys
import tempfile

ROOT = Path(__file__).resolve().parents[1] / "Spector/Resources"
PILOTS = ("uz-tashkent", "sa-riyadh-ruh")
STEP = 25000  # E7 degrees. One cell > 200 m across in both pilots.
HEADER = struct.Struct("<8s32s32s16s8I4i2I")


def require(ok, reason):
    if not ok:
        raise ValueError(reason)


def objects(blob, start, stop, separator):
    # The envelope is byte-pinned to compact serde_json. A literal unescaped
    # object key cannot occur in a JSON string. Avoid a million live dicts.
    while start < stop:
        end = blob.find(separator, start, stop)
        if end == -1:
            end = stop
        yield json.loads(blob[start:end])
        start = end + 1


def read_graph(directory, region):
    city = json.loads((directory / "city.json").read_bytes())
    obj = city["objects"]["graph"]
    source = directory / "objects/graph.zst"
    pin = region["graph_sha256"]
    require(not source.is_symlink() and obj["path"] == source.name
            and source.stat().st_size == obj["bytes"] < 64 * 1024**2
            and sha256(source.read_bytes()).hexdigest() == obj["sha256"]
            and city["pin"]["region_id"] == region["id"]
            and city["pin"]["graph_sha256"] == pin and city["bounds"] == region["bounds"]
            and city["objects"]["tiles"]["sha256"] == region["archive_sha256"], "snapshot mismatch")
    with tempfile.TemporaryFile() as f:
        subprocess.run(["zstd", "-qdc", "--", str(source)], stdout=f, check=True)
        require(f.tell() <= 512 * 1024**2, "oversized graph")
        f.seek(0)
        blob = f.read()
    prefix = ('{"sha256":"' + pin + '","graph":').encode()
    require(blob.startswith(prefix) and blob.endswith(b"}}")
            and sha256(memoryview(blob)[len(prefix):-1]).hexdigest() == pin, "invalid graph fingerprint")
    n = blob.index(b',"nodes":[')
    e = blob.index(b'],"edges":[', n)
    t = blob.index(b'],"forbidden_turns":[', e)
    header = json.loads(blob[len(prefix):n] + b'}')
    tail = json.loads(b'{' + blob[t+2:-1])
    require(header["schema_version"] == 2 and header["profile"] == "regional-taxi-mapped-v2"
            and header["source"]["license"] == "ODbL-1.0" and header["source"]["region"] == region["id"]
            and header["source"]["map_release"] == city["pin"]["map_release"]
            and tail["region_policy"]["region_id"] == region["id"], "graph scope mismatch")
    return (header["stats"], objects(blob, n+len(b',"nodes":['), e, b',{"osm_id":'),
            objects(blob, e+len(b'],"edges":['), t, b',{"from":'), tail)


class ViaRules:
    """Carry every active prefix, including overlapping only/no via paths."""
    def __init__(self, rules):
        self.rules = rules
        self.first = {}
        for index, rule in enumerate(rules):
            self.first.setdefault(rule["edges"][0], []).append((index, 1))
        self.first = {k: tuple(v) for k, v in self.first.items()}

    def step(self, active, edge):
        starts = self.first.get(edge, ())
        if not active:
            return starts
        next_state = list(starts)
        for index, cursor in active:
            rule = self.rules[index]
            path = rule["edges"]
            if path[cursor] != edge:
                if rule["only"]:
                    return None
            elif cursor + 1 < len(path):
                next_state.append((index, cursor + 1))
            elif not rule["only"]:
                return None
        return tuple(sorted(next_state))


def compile_turns(edges, outgoing, active, turns, rules):
    """Base state i means edge i was entered without an earlier approach."""
    machine = ViaRules(rules)
    forbidden = {(x["incoming"], x["outgoing"]) for x in turns}
    for a, b in forbidden:
        require(edges[a][1] == edges[b][0], "discontinuous turn")
    for rule in rules:
        ids = rule["edges"]
        require(3 <= len(ids) <= 256 and all(edges[a][1] == edges[b][0] for a, b in zip(ids, ids[1:])),
                "invalid via restriction")
    extra, extra_id = [], {}
    offsets, successors = array("I", [0]), array("I")
    state = 0
    while state < len(edges) + len(extra):
        if state < len(edges):
            current, context = state, machine.first.get(state, ())
        else:
            current, context = extra[state-len(edges)]
        src, dst, way, segment = edges[current]
        if active[current]:
            for other in outgoing[dst]:
                if (current, other) in forbidden:
                    continue
                _, target, next_way, next_segment = edges[other]
                if target == src and way == next_way and segment == next_segment:
                    continue  # exact reversal of the same OSM segment
                advanced = machine.step(context, other)
                if advanced is None:
                    continue
                if advanced == machine.first.get(other, ()):
                    successors.append(other)
                else:
                    key = (other, advanced)
                    if key not in extra_id:
                        require(len(extra) < 100_000, "via-state budget")
                        extra_id[key] = len(edges) + len(extra)
                        extra.append(key)
                    successors.append(extra_id[key])
        offsets.append(len(successors))
        state += 1
    return array("I", (x[0] for x in extra)), offsets, successors


def encode(directory, region, output):
    stats, node_rows, edge_rows, tail = read_graph(directory, region)
    bounds = tuple(round(v*1e7) for v in region["bounds"])
    west, south, east, north = bounds
    cols, rows = (east-west)//STEP+1, (north-south)//STEP+1
    cells = [[] for _ in range(cols*rows)]
    nodes = []
    coordinates = array("i")
    for n in node_rows:
        c = n["coordinate"]
        xy = (round(c["lon"]*1e7), round(c["lat"]*1e7))
        nodes.append(xy)
        coordinates.extend(xy)
    require(len(nodes) == stats["nodes"] and stats["unresolved_restrictions"] == 0, "bad graph inventory")
    inside = [west <= x <= east and south <= y <= north for x, y in nodes]
    roads = array("I")
    active = bytearray()
    outgoing = [[] for _ in nodes]
    edges = []
    # Pick an admissible A* scale from actual rounded endpoints and times.
    max_units_per_ms = 1.0
    for i, e in enumerate(edge_rows):
        a, b = e["from"], e["to"]
        xy, uv = nodes[a], nodes[b]
        require(0 < e["baseline_speed_kmh"] <= 200 and e["length_m"] > 0 and a != b, "invalid edge")
        length = max(1, round(e["length_m"] * 1000))
        duration = math.ceil(e["length_m"] * 3600 / e["baseline_speed_kmh"])
        roads.extend((a, b, length, duration))
        edges.append((a, b, e["osm_way"], e["segment"]))
        active.append(inside[a] and inside[b] and xy != uv)
        if not active[-1]:
            continue
        max_units_per_ms = max(max_units_per_ms, math.dist(xy, uv) / duration)
        outgoing[a].append(i)
        x0, x1 = sorted(((xy[0]-west)//STEP, (uv[0]-west)//STEP))
        y0, y1 = sorted(((xy[1]-south)//STEP, (uv[1]-south)//STEP))
        for y in range(y0, y1+1):
            for x in range(x0, x1+1):
                cells[y*cols+x].append(i)
    turns = tail["forbidden_turns"]
    rules = tail.get("path_restrictions", [])
    require(len(edges) == stats["directed_edges"] and len(turns) == stats["forbidden_turns"]
            and len(rules) == stats["path_restrictions"], "rule inventory mismatch")
    extra, offsets, arcs = compile_turns(edges, outgoing, active, turns, rules)
    cell_index, refs = array("I", [0]), array("I")
    for cell in cells:
        refs.extend(cell)
        cell_index.append(len(refs))
    header = HEADER.pack(b"SPCTRT01", bytes.fromhex(region["graph_sha256"]), bytes.fromhex(region["archive_sha256"]),
                         region["id"].encode(), len(nodes), len(edges), len(edges)+len(extra), len(arcs),
                         cols, rows, len(refs), math.ceil(max_units_per_ms*1000), *bounds, STEP, 0)
    with output.open("xb") as file:
        file.write(header)
        for table in (coordinates, roads, extra, offsets, arcs, cell_index, refs):
            require(table.itemsize == 4, "requires 32-bit array elements")
            if sys.byteorder != 'little':
                table.byteswap()
            table.tofile(file)
    require(output.stat().st_size < 90 * 1024**2, "split required")
    print(region["id"], f"{sum(active)}/{len(edges)} edges inside", len(turns), "turns", len(rules),
          "via rules", len(extra), "extra states", len(arcs), "arcs", "max cell", max(map(len, cells)),
          "bytes", output.stat().st_size, flush=True)
    return sha256(output.read_bytes()).hexdigest()


def self_test():
    # 0→1→2→3 and 1→2→4. State for 1→2 when entered through edge 0
    # cannot be shared with an unconstrained start at edge 1.
    edges = [(0, 1, 1, 0), (1, 2, 2, 1), (2, 3, 3, 0), (2, 4, 4, 0),
             (1, 0, 1, 0), (1, 4, 5, 0), (4, 2, 6, 0)]
    outgoing = [[0], [1, 4, 5], [2, 3], [], [6]]
    extra, index, arcs = compile_turns(edges, outgoing, [True]*7, [dict(incoming=6, outgoing=2)],
                                       [dict(only=False, edges=[0, 1, 2])])

    def children(s):
        return list(arcs[index[s]:index[s+1]])

    require(list(extra) == [1] and children(0) == [7, 5] and children(7) == [3]
            and children(1) == [2, 3] and children(6) == [3], "forbidden turn, reversal or context failure")
    machine = ViaRules([dict(only=False, edges=[0, 1, 2, 3]), dict(only=True, edges=[1, 2, 4])])
    ab = machine.step(machine.step((), 0), 1)
    abc = machine.step(ab, 2)
    require(machine.step(ab, 9) is None and machine.step(abc, 3) is None
            and machine.step(abc, 4) == () and machine.step((), 3) == (), "overlap failure")


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--cities", type=Path, required=True)
    parser.add_argument("--atlas", type=Path, default=ROOT / "SpectorAtlas")
    parser.add_argument("--output", type=Path, required=True, help="new directory")
    args = parser.parse_args()
    self_test()
    regions = json.loads((args.atlas / "atlas.json").read_bytes())["regions"]
    args.output.parent.mkdir(exist_ok=True, parents=True)
    require(not args.output.exists(), "use a fresh directory")
    with tempfile.TemporaryDirectory(dir=args.output.parent) as temp:
        sums = []
        for key in PILOTS:
            region, = (r for r in regions if r["id"] == key)
            dst = Path(temp) / (key + ".sgr")
            sums.append(encode(args.cities / key, region, dst) + "  " + dst.name + "\n")
        (Path(temp) / "SHA256SUMS").write_bytes("".join(sorted(sums, key=lambda x: x.split()[1])).encode())
        Path(temp).chmod(0o755)
        Path(temp).rename(args.output)
