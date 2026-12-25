#!/usr/bin/env python3
"""Optional stage 08 read-only network acceptance. No booking/mutation or secret output."""
import argparse
import getpass
import json
import re
import sys
import time
from urllib.error import HTTPError, URLError
from urllib.parse import urlsplit
from urllib.request import build_opener, HTTPRedirectHandler, Request

class NoRedirect(HTTPRedirectHandler):
    def redirect_request(self, req, fp, code, msg, headers, newurl):
        return None

def origin_from(value):
    p = urlsplit(value.strip())
    if p.scheme.lower() != "https" or not p.hostname or p.username is not None or p.password is not None or p.query or p.fragment or p.path not in ("", "/"):
        raise ValueError("Use a dedicated HTTPS origin without a path, credentials, query or fragment.")
    host = p.hostname.lower()
    if ":" in host:
        host = f"[{host}]"
    return "https://" + host + (f":{p.port}" if p.port is not None else "")

def require(condition, message):
    if not condition:
        raise ValueError(message)

def fingerprint(value):
    return isinstance(value, str) and re.fullmatch("[0-9a-f]{64}", value) is not None

def checked_json(opener, origin, path, token=None):
    headers = {"Accept": "application/json", "Cache-Control": "no-cache"}
    if token is not None:
        require(path.startswith("/v1/mobile/"), "Private token attempted outside mobile path.")
        headers["Authorization"] = "Bearer " + token
    with opener.open(Request(origin + path, headers=headers, method="GET"), timeout=15) as result:
        require(result.status == 200, f"{path}: expected HTTP 200")
        data = result.read(262145)
        require(len(data) <= 262144, f"{path}: response exceeded size limit")
        return json.loads(data)

def verify_document(origin, release, styles, tile):
    require(fingerprint(release.get("version")), "Invalid release version")
    version = release["version"]
    prefix = origin + "/maps/" + version
    manifest = release["manifest"]
    require(manifest["schema_version"] == 1 and fingerprint(manifest["graph_sha256"]) and fingerprint(manifest["gazetteer_sha256"]), "Invalid manifest or graph/gazetteer identifiers")
    b = manifest["bounds"]
    require(len(b) == 4 and -180 <= b[0] <= b[2] <= 180 and -85 <= b[1] <= b[3] <= 85, "Invalid map bounds")
    require(0 <= manifest["min_zoom"] <= manifest["max_zoom"] <= 22 and bool(manifest["source"]["attribution"].strip()), "Invalid zoom or missing attribution")
    require(release["tilejson"] == prefix + "/tilejson.json", "TileJSON origin/version mismatch")
    for lang, style in styles.items():
        require(release[f"style_{lang}"] == prefix + f"/style-{lang}.json", "Style origin/version mismatch")
        require(style.get("version") == 8 and style.get("sources") == {"spector": {"type": "vector", "url": release["tilejson"]}} and "sprite" not in style, "Unexpected style source or sprite")
        glyphs = style.get("glyphs")
        if glyphs is not None:
            require(glyphs.startswith("https://") and "{fontstack}" in glyphs and "{range}" in glyphs, "Invalid glyph template")
    require(tile.get("tiles") == [prefix + "/tiles/{z}/{x}/{y}.pbf"], "Unexpected tile template")
    require(tile.get("scheme") == "xyz" and tile.get("bounds") == b, "Tile bounds or scheme mismatch")
    return version, manifest

def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("origin", help="Dedicated HTTPS passenger origin, never include a private code")
    parser.add_argument("--paired", action="store_true", help="Prompt for private code to validate GET session/active")
    args = parser.parse_args()
    try:
        origin = origin_from(args.origin)
        opener = build_opener(NoRedirect())
        for path in ("/health/live", "/health/ready"):
            with opener.open(Request(origin + path, method="GET"), timeout=10) as result:
                require(200 <= result.status <= 299, f"{path} not healthy")
        print("PASS: direct health endpoints")
        release = checked_json(opener, origin, "/maps/current.json")
        version = release.get("version")
        require(fingerprint(version), "Invalid map version")
        styles = {lang: checked_json(opener, origin, f"/maps/{version}/style-{lang}.json") for lang in ("en", "ar")}
        tile = checked_json(opener, origin, f"/maps/{version}/tilejson.json")
        version, manifest = verify_document(origin, release, styles, tile)
        print("PASS: public versioned Spector Maps manifest, EN/AR styles, pinned tile template")
        print("Map labels declared:", bool(release.get("labels_available")))
        if args.paired:
            if not sys.stdin.isatty():
                raise ValueError("Run --paired interactively; no credentials in command arguments.")
            token = getpass.getpass("Private sandbox passenger code (not echoed): ").strip()
            require(fingerprint(token), "Invalid passenger code format")
            session = checked_json(opener, origin, "/v1/mobile/session", token)
            require(session.get("mode") == "sandbox" and session.get("api_version") == 1, "Wrong session mode or API version")
            require(session.get("expires_at_ms", 0) > time.time() * 1000, "Pairing expired")
            require(bool(set(session.get("service_classes", [])) & {"economy", "comfort", "business", "xl"}), "No supported passenger classes")
            pin = session.get("map") or {}
            require(pin.get("version") == version and pin.get("graph_sha256") == manifest["graph_sha256"] and pin.get("gazetteer_sha256") == manifest["gazetteer_sha256"], "Session map/graph/gazetteer mismatch")
            active = checked_json(opener, origin, "/v1/mobile/bookings/active", token)
            require(active is None or isinstance(active, dict), "Unexpected active-order response")
            print("PASS: authenticated sandbox session and active-order read; active order present:", active is not None)
        print("LIMITATION: public metadata only; tile rendering, glyph rendering, booking, cancellation and device acceptance are not tested by this script.")
        return 0
    except HTTPError as e:
        print(f"FAIL: HTTP {e.code}; redirects are not followed.", file=sys.stderr)
    except (URLError, TimeoutError, ValueError, KeyError, TypeError, AttributeError, OverflowError) as e:
        # Never emit raw responses, request URLs, headers, or private codes.
        print("FAIL: passenger origin or contract validation failed (" + type(e).__name__ + ").", file=sys.stderr)
    return 1

if __name__ == "__main__":
    raise SystemExit(main())
