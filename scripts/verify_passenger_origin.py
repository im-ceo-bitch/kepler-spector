#!/usr/bin/env python3
"""Verify the Spector passenger origin against its actual versioned contract."""

import argparse
import json
import math
import pathlib
import re
import urllib.error
import urllib.parse
import urllib.request
import uuid


class NoRedirect(urllib.request.HTTPRedirectHandler):
    def redirect_request(self, req, fp, code, msg, headers, newurl):
        return None


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("origin", help="HTTPS passenger origin")
    parser.add_argument("--code-file", required=True, type=pathlib.Path)
    parser.add_argument("--pickup", nargs=2, type=float, required=True, metavar=("LAT", "LON"))
    parser.add_argument("--dropoff", nargs=2, type=float, required=True, metavar=("LAT", "LON"))
    parser.add_argument("--query", required=True, help="Mapped search term near the test journey")
    parser.add_argument("--book-and-cancel", action="store_true", help="Use a dedicated sandbox QA session")
    parser.add_argument("--local-loopback", action="store_true", help="Allow HTTP on local port 8081 for Mac QA")
    args = parser.parse_args()
    origin = urllib.parse.urlsplit(args.origin)
    local = args.local_loopback and origin.scheme == "http" and origin.hostname == "127.0.0.1" and origin.port == 8081
    if not (
        (local or (origin.scheme == "https" and origin.port in (None, 443)))
        and origin.hostname and origin.path in ("", "/")
        and not any((origin.username, origin.password, origin.query, origin.fragment))
    ):
        parser.error("Use the configured HTTPS origin, or the explicit Mac loopback test mode.")
    root = args.origin.rstrip("/")
    code_file = args.code_file.resolve(strict=True)
    if code_file.stat().st_mode & 0o077:
        parser.error("The passenger code file must be private.")
    code = code_file.read_text().strip()
    if not re.fullmatch(r"[0-9a-f]{64}", code):
        parser.error("The passenger code does not match the Spector pairing format.")
    opener = urllib.request.build_opener(urllib.request.ProxyHandler({}), NoRedirect())

    def call(path, body=None, *, auth=False, expected=200, binary=False):
        headers = {"Accept": "application/x-protobuf" if binary else "application/json"}
        if auth:
            headers["Authorization"] = f"Bearer {code}"
        if body is not None:
            headers["Content-Type"] = "application/json"
        request = urllib.request.Request(root + path, headers=headers,
                                         data=None if body is None else json.dumps(body).encode())
        try:
            response = opener.open(request, timeout=20)
        except urllib.error.HTTPError as error:
            response = error
        with response:
            assert response.status == expected, f"{path}: expected HTTP {expected}, got {response.status}"
            if not local:
                assert response.headers.get("CF-Ray"), f"{path}: Cloudflare response header absent"
            if path.startswith("/v1/mobile/") or path.startswith("/health/"):
                assert response.headers.get("CF-Cache-Status", "").upper() not in {
                    "HIT", "STALE", "UPDATING", "REVALIDATED",
                }, f"{path}: a private or health response was cached"
            if path.startswith("/v1/mobile/"):
                assert "no-store" in response.headers.get("Cache-Control", "").lower(), path
            if expected >= 400:
                return None
            data = response.read(4 * 1024 * 1024 + 1)
            assert len(data) <= 4 * 1024 * 1024, path
            if binary:
                return data
            return json.loads(data)

    assert call("/health/ready")["ready"] is True
    for path in ("/v1/trips", "/v1/fleet/registry", "/v1/sandbox/runs", "/metrics"):
        call(path, expected=404)
    call("/v1/mobile/session", expected=401)
    session = call("/v1/mobile/session", auth=True)
    assert session["mode"] == "sandbox" and session["api_version"] == 1
    release = session["map"]
    version, graph, gazetteer = (release[key] for key in ("version", "graph_sha256", "gazetteer_sha256"))
    assert all(re.fullmatch(r"[0-9a-f]{64}", token) for token in (version, graph, gazetteer))
    maps = "/maps/" + version
    current = call("/maps/current.json")
    assert current["version"] == version
    assert all(current["manifest"][key] == release[key] for key in ("graph_sha256", "gazetteer_sha256", "bounds"))
    for language in ("en", "ar"):
        style = call(f"{maps}/style-{language}.json")
        assert style["version"] == 8
        assert style["sources"] == {"spector": {"type": "vector", "url": root + maps + "/tilejson.json"}}
    tilejson = call(f"{maps}/tilejson.json")
    assert tilejson["tiles"] == [root + maps + "/tiles/{z}/{x}/{y}.pbf"]
    assert tilejson["bounds"] == release["bounds"]
    lat, lon = args.pickup
    zoom = tilejson["maxzoom"]
    scale = 2 ** zoom
    x = int((lon + 180) / 360 * scale)
    y = int((1 - math.asinh(math.tan(math.radians(lat))) / math.pi) / 2 * scale)
    assert call(f"{maps}/tiles/{zoom}/{x}/{y}.pbf", binary=True), "Empty map tile at pickup"
    pickup = dict(zip(("lat", "lon"), args.pickup))
    dropoff = dict(zip(("lat", "lon"), args.dropoff))
    journey = {"pickup": pickup, "dropoff": dropoff}
    mobile = "/v1/mobile/"
    search = call(mobile + "search", {"query": args.query, "near": pickup, "language": "en"}, auth=True)
    assert search["graph_sha256"] == graph and search["hits"], "No mapped search result"
    reverse = call(mobile + "reverse", {"coordinate": pickup, "language": "ar"}, auth=True)
    assert reverse["graph_sha256"] == graph and reverse["address_verified"] is False
    candidates = call(mobile + "pickup", {"coordinate": pickup}, auth=True)
    assert candidates["graph_sha256"] == graph and candidates["candidates"]
    assert all(row["requires_local_confirmation"] for row in candidates["candidates"])
    route = call(mobile + "route", journey, auth=True)
    assert route["graph_sha256"] == graph and len(route["geometry"]) > 1
    assert route["distance_m"] > 0 and route["driving_seconds"] > 0
    quotes = call(mobile + "quotes", journey, auth=True)
    assert quotes and all(quote["currency"] == "SAR" and quote["total_halalas"] > 0 for quote in quotes)
    print(f"PASS: session isolation, maps {version}, graph {graph}, gazetteer {gazetteer}, search, pickup, route, ETA and quotes")
    if args.book_and_cancel:
        active = mobile + "bookings/active"
        assert call(active, auth=True) is None, "Use a sandbox QA session with no active ride."
        request = {"booking_id": str(uuid.uuid4()), "quote_id": quotes[0]["id"],
                   "expected_total_halalas": quotes[0]["total_halalas"]}
        booking = call(mobile + "bookings", request, auth=True)
        path = mobile + "bookings/" + booking["id"]
        try:
            assert call(mobile + "bookings", request, auth=True)["id"] == booking["id"]
            assert call(active, auth=True)["id"] == booking["id"]
            assert call(path, auth=True)["revision"] >= booking["revision"]
        finally:
            cancelled = call(path + "/cancel", {}, auth=True)
        assert cancelled["state"] == "cancelled" and cancelled["revision"] > booking["revision"]
        assert call(active, auth=True) is None
        print("PASS: idempotent booking, active recovery, status and cancellation")


if __name__ == "__main__":
    main()
