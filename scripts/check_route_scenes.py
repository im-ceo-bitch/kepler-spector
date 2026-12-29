#!/usr/bin/env python3
"""Cross-check Swift city routes against the two bundled, directed SPCTRT01 graphs.

Invoked by test_city_routes.sh. The reference reader uses all eligible edges
for endpoint projection, no spatial grid, and Dijkstra without a heuristic.
A second pass walks every returned vertex through legal turn states, allowing
equally good alternatives. It also checks partial-edge distance and time.
"""
from array import array
from contextlib import closing
from hashlib import sha256
from heapq import heapify, heappop, heappush
import json
from math import ceil, cos, dist, inf, radians
import os
from pathlib import Path
import sqlite3
import sys

from check_address_scenes import SA, UZ, KSA, inspect_index, CASES, ENTRANCE, compare_backend, require


POINTS = {k: v[:2] for k, v in CASES.items()}
POINTS["entrance"] = UZ, ENTRANCE
SETTLEMENTS = {"riyadh-city": "315358390", "diriyah": "1236703790"}
POINTS["riyadh-city"] = SA, [46.7160104, 24.638916]
POINTS["diriyah"] = SA, [46.5717678, 24.7483029]
PAIRS = [("riyadh", "ruh"), ("riyadh-city", "diriyah"), ("tashkent", "house"), ("tashkent", "entrance")]


def xy(p):
    return p["longitude"], p["latitude"]


class Graph:
    def __init__(self, root, city, car=False):
        path = root / (city["id"] + ".sgr")
        data = path.read_bytes()
        require(data[:8] == b"SPCTRT01" and data[8:40].hex() == city["graph_sha256"]
                and data[40:72].hex() == city["archive_sha256"]
                and data[72:88].rstrip(b"\0").decode() == city["id"], "Wrong city graph")
        require(sha256(data).hexdigest() + "  " + path.name in
                (root / "SHA256SUMS").read_text().splitlines(), "Graph pin mismatch")
        words = array("I", data)
        require(words.itemsize == 4, "32-bit words required")
        if sys.byteorder == "big":
            words.byteswap()
        n, self.edges, self.states, arcs = words[22:26]
        base = 36 + n * 2
        extra = base + 4 * self.edges
        index = extra + self.states - self.edges
        table = index + self.states + 1
        self.nodes = words[36:base]
        self.roads = words[base:extra]
        self.extra = words[extra:index]
        self.offsets = words[index:table]
        self.arcs = words[table:table+arcs]
        self.bounds = words[30:34]
        self.blocked = set()
        if car:
            import base64
            policy = json.loads((root.parent / "SpectorVision/motorcar" / (city["id"] + ".json")).read_bytes())
            require(policy["graph_sha256"] == city["graph_sha256"] and policy["edges"] == self.edges, "Wrong policy")
            position = 0
            for item in base64.b64decode(policy["packed"], validate=True):
                if item < 128 and item & 1:
                    self.blocked.add(position)
                position += 1 if item < 128 else 1 + (item & 63)
            require(position == self.edges and self.blocked, "Missing access exclusions")
            print(city["id"], len(self.blocked), "car exclusions")
        self.points = {name: self.snap(point) for name, (key, point) in POINTS.items() if key == city["id"]}

    def snap(self, point):
        lon, lat = point
        sx, sy = 0.0111195 * cos(radians(lat)), 0.0111195
        x, y = round(lon * 1e7), round(lat * 1e7)
        w, s, e, n = self.bounds
        nodes, roads = self.nodes, self.roads
        candidates = []
        for pos in range(0, len(roads), 4):
            a, b = 2 * roads[pos], 2 * roads[pos + 1]
            ax, bx = nodes[a], nodes[b]
            # Reject by a conservative axis-aligned box, never the app's grid.
            if not (min(ax, bx) - 80/sx <= x <= max(ax, bx) + 80/sx):
                continue
            ay, by = nodes[a+1], nodes[b+1]
            if not (min(ay, by) - 80/sy <= y <= max(ay, by) + 80/sy):
                continue
            if not (w <= ax <= e and w <= bx <= e and s <= ay <= n and s <= by <= n):
                continue
            dx, dy = (bx - ax) * sx, (by - ay) * sy
            if not dx and not dy:
                continue
            t = ((x - ax) * sx * dx + (y - ay) * sy * dy) / (dx*dx + dy*dy)
            t = 0 if t <= 1e-9 else 1 if t >= 1 - 1e-9 else t
            qx, qy = ax + t * (bx - ax), ay + t * (by - ay)
            gap = dist(((x - qx) * sx, (y - qy) * sy), (0, 0))
            if gap <= 80 and pos // 4 not in self.blocked:
                candidates.append((gap, pos // 4, t, (qx / 1e7, qy / 1e7)))
        candidates.sort()

        def select(start):
            allowed = [c for c in candidates if (c[2] < 1 if start else c[2] > 0)]
            require(allowed, f"No legal projection for {point}")
            return {edge: (gap, t, q) for gap, edge, t, q in allowed[:16] if gap <= allowed[0][0] + 5}

        return select(True), select(False)

    def optimum(self, origins, targets, timed):
        # Distinct road segments for these long fixtures. Start and finish
        # costs use only the part of each road that is actually traversed.
        require(origins.keys().isdisjoint(targets), "Expected separate terminal roads")
        weight = self.roads[3 if timed else 2::4]
        terminal = {e: weight[e] * t + (ceil(gap * 720) if timed else 0)
                    for e, (gap, t, _) in targets.items()}
        queue = [(weight[e] * (1-t) + (ceil(gap*720) if timed else 0), e)
                 for e, (gap, t, _) in origins.items()]
        heapify(queue)
        seen = bytearray(self.states)
        best = inf
        while queue:
            cost, state = heappop(queue)
            if cost >= best:
                break
            if seen[state]:
                continue
            seen[state] = 1
            for child in self.arcs[self.offsets[state]:self.offsets[state+1]]:
                edge = child if child < self.edges else self.extra[child-self.edges]
                if edge in self.blocked:
                    continue
                if edge in terminal:
                    best = min(best, cost + terminal[edge])
                if not seen[child]:
                    heappush(queue, (cost + weight[edge], child))
        require(best < inf, "Missing route in independent search")
        return best

    def follows_path(self, route, path, origins, targets):
        """Match the path by edge identities including active via-way turn rules."""
        def at(node, point):
            expected = (self.nodes[node*2] / 1e7, self.nodes[node*2+1] / 1e7)
            return dist(expected, point) < 1e-10

        active = set()
        for edge, (gap, t, point) in origins.items():
            _, node, mm, ms = self.roads[4*edge:4*edge+4]
            if (abs(route["startOffset"] - gap) < 1e-5 and dist(path[0], point) < 1e-10
                    and at(node, path[1])):
                active.add((edge, node, mm * (1-t), ms * (1-t)))
        for i in range(2, len(path)):
            advanced = set()
            for state, node, length, duration in active:
                for child in self.arcs[self.offsets[state]:self.offsets[state+1]]:
                    edge = child if child < self.edges else self.extra[child-self.edges]
                    src, dst, mm, ms = self.roads[4*edge:4*edge+4]
                    if edge in self.blocked or src != node:
                        continue
                    if i < len(path) - 1:
                        if at(dst, path[i]):
                            advanced.add((child, dst, length + mm, duration + ms))
                    elif edge in targets:
                        gap, t, point = targets[edge]
                        if (abs(route["endOffset"] - gap) < 1e-5 and dist(path[i], point) < 1e-10
                                and abs(length + mm * t - route["metres"] * 1000) < 0.01
                                and abs(duration + ms * t - route["seconds"] * 1000) < 0.01):
                            return True
            active = advanced
            if not active:
                break
        return False

    def check(self, route):
        start, end, mode = (route[name] for name in ("origin", "destination", "mode"))
        label = f"{start} → {end} ({mode})"
        require(POINTS[start] == (route["region"], list(xy(route["from"])))
                and POINTS[end] == (route["region"], list(xy(route["to"]))), "Wrong pins for " + label)
        origins, targets = self.points[start][0], self.points[end][1]
        path = list(map(xy, route["path"]))
        require(self.follows_path(route, path, origins, targets), "Disconnected geometry or cost mismatch " + label)
        i = len(path) // 2
        require(not self.follows_path(route, path[:i] + path[i+1:], origins, targets), "Accepted missing vertex")
        optimum = self.optimum(origins, targets, mode == "time")
        score = (route["seconds"] * 1000 + ceil(route["startOffset"] * 720) + ceil(route["endOffset"] * 720)
                 if mode == "time" else route["metres"] * 1000)
        require(abs(score - optimum) < 0.01, f"Nonoptimal {label}: {score} vs {optimum}")
        print(f"{label}  {route['metres']:.3f} m  {route['seconds']:.3f} s  "
              f"{len(path)} points  offsets {route['startOffset']:.3f}/{route['endOffset']:.3f} m")


def main(paths, atlas, routing, profile=None):
    routes = json.loads(paths.read_bytes())
    regions = {r["id"]: r for r in json.loads((atlas / "atlas.json").read_bytes())["regions"]}
    for key in (KSA, SA, UZ):
        url = (atlas / key / "map.mbtiles").resolve().as_uri() + "?mode=ro&immutable=1"
        with closing(sqlite3.connect(url, uri=True)) as db:
            inspect_index(db, regions[key])
            if key in (KSA, SA):
                for name, node in SETTLEMENTS.items():
                    identity = ("n" if key == KSA else "node:") + node
                    row = db.execute("SELECT lon,lat FROM cards WHERE id=?", (identity,)).fetchone()
                    require(row == tuple(POINTS[name][1]), f"Moved {name} in {key}")
    if os.environ.get("BACKEND_ROOT"):
        print(compare_backend(Path(os.environ["BACKEND_ROOT"]), {k: r["archive_sha256"] for k, r in regions.items()}))
    expected = {(a, b, mode) for p in PAIRS for a, b in [p, p[::-1]] for mode in ("time", "distance")}
    require(len(routes) == len(expected) and {(r["origin"], r["destination"], r["mode"]) for r in routes}
            == expected, "Wrong scenario matrix")
    for key in (SA, UZ):
        graph = Graph(routing, regions[key], profile == Path("car"))
        for route in routes:
            require(route["region"] in (SA, UZ), "Wrong region")
            if route["region"] == key:
                graph.check(route)
    print("PASS: 16 road paths including Riyadh–Diriyah and both Fidoiylar anchors, directed edges, turns, gaps, costs and optima")


if __name__ == "__main__":
    main(*(Path(arg) for arg in sys.argv[1:]))
