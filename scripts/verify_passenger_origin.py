#!/usr/bin/env python3
"""Optional stage 08 read-only network acceptance. No booking/mutation or secret output."""
import argparse
import getpass
import hashlib
from http.client import HTTPException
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

def passenger_opener():
    opener = build_opener(NoRedirect())
    # Identify the diagnostic client consistently on all endpoints, including health.
    opener.addheaders = [("User-Agent", "SpectorPassengerCheck/1.0")]
    return opener

def http_failure(error):
    # Never echo request URLs, identifiers, server payloads or private codes.
    messages = {
        530: (1033, "Cloudflare 1033: passenger tunnel unavailable"),
        403: (1010, "Cloudflare 1010: client signature rejected"),
    }
    if error.code in messages:
        code, message = messages[error.code]
        try:
            body = error.read(8192)
        except (OSError, HTTPException):
            body = b""
        if re.search(rb"(?i)\berror(?:\s+code)?[\s:]*" + str(code).encode() + rb"\b", body):
            return f"HTTP {error.code} ({message})"
    return f"HTTP {error.code}. Redirects are not followed."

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

def checked_bytes(opener, origin, path, token=None):
    headers = {"Accept": "application/json", "Cache-Control": "no-cache"}
    if token is not None:
        require(path.startswith("/v1/mobile/"), "Private token attempted outside mobile path.")
        headers["Authorization"] = "Bearer " + token
    with opener.open(Request(origin + path, headers=headers, method="GET"), timeout=15) as result:
        require(result.status == 200, f"{path}: expected HTTP 200")
        data = result.read(262145)
        require(len(data) <= 262144, f"{path}: response exceeded size limit")
        return data

def checked_json(opener, origin, path, token=None):
    return json.loads(checked_bytes(opener, origin, path, token))

def check_health(opener, origin):
    for key in ("live", "ready"):
        data = checked_json(opener, origin, "/health/" + key)
        require(isinstance(data, dict) and data.get(key) is True, f"Unexpected health/{key} response")

def style_paths(origin, release):
    require(fingerprint(release.get("version")), "Invalid release version")
    manifest = release["manifest"]
    base = "/maps/" + release["version"]
    schema = manifest.get("schema_version")
    policy = manifest.get("region_policy")
    if schema == 2:
        require(isinstance(policy, dict) and manifest.get("profile") == "regional-vector-basemap-v2"
                and policy.get("region_id") == manifest["source"].get("region") and policy.get("region_id"), "Regional policy mismatch")
        locales = policy["locales"]
        require(1 <= len(locales) <= 16 and len(set(locales)) == len(locales)
                and all(re.fullmatch("[a-zA-Z0-9-]{2,35}", l) for l in locales), "Invalid locale list")
        table = release["styles"]
        require(set(table) == set(locales), "Missing regional style")
    else:
        require(schema == 1 and policy is None and release.get("styles") is None
                and manifest.get("profile") in (None, "saudi-vector-basemap-v1"), "Unexpected schema")
        locales = ["en", "ar"]
        require(bool(release.get("style_en_dark")) == bool(release.get("style_ar_dark")), "Incomplete dark styles")
        table = {l: {"day":release["style_"+l], "night":release.get("style_"+l+"_dark")} for l in locales}
    pinned = release.get("pinned_styles")
    if "pinned_styles" in release or "style_revision" in release:
        require(isinstance(pinned, dict) and set(pinned) == set(locales), "Incomplete pinned styles")
        require(isinstance(release.get("style_revision"), str) and release["style_revision"], "Missing style revision")
    paths = {}
    for lang in locales:
        for theme, suffix in [("day",""), ("night","-dark")]:
            if theme == "night" and schema == 1 and pinned is None and table[lang][theme] is None:
                continue
            name = f"/style-{lang}{suffix}.json"
            path = base + name
            require(table[lang][theme] == origin + path, "Style origin/version mismatch")
            if pinned is not None:
                url = pinned[lang][theme]
                digest = url.split("/")[-2] if "/" in url else ""
                path = base + "/styles/" + digest + name
                require(fingerprint(digest) and url == origin + path, "Invalid pinned style")
            require(lang + suffix not in paths, "Ambiguous style name")
            paths[lang + suffix] = path
    return paths

def verify_document(origin, release, styles, tile):
    require(fingerprint(release.get("version")), "Invalid release version")
    version = release["version"]
    prefix = origin + "/maps/" + version
    manifest = release["manifest"]
    require(manifest["schema_version"] in (1, 2) and fingerprint(manifest["graph_sha256"]) and fingerprint(manifest["gazetteer_sha256"]), "Invalid manifest or graph/gazetteer identifiers")
    b = manifest["bounds"]
    require(isinstance(b, list) and len(b) == 4 and all(type(v) in (int, float) for v in b)
            and -180 <= b[0] <= b[2] <= 180 and -85 <= b[1] <= b[3] <= 85, "Invalid map bounds")
    require(type(manifest["min_zoom"]) is int and type(manifest["max_zoom"]) is int
            and 0 <= manifest["min_zoom"] <= manifest["max_zoom"] <= 22, "Invalid zoom")
    attribution = manifest["source"]["attribution"]
    require(attribution.strip(), "Missing attribution")
    if manifest.get("fusion") is not None:
        extra = manifest["fusion"]["attribution"]
        require(extra.strip(), "Missing fusion attribution")
        attribution += "; " + extra
    require(release["tilejson"] == prefix + "/tilejson.json", "TileJSON origin/version mismatch")
    require(type(release.get("labels_available")) is bool, "Missing labels declaration")
    paths = style_paths(origin, release)
    require(set(styles) == set(paths), "Incomplete styles")
    assets = release.get("assets_sha256")
    for key, body in styles.items():
        # Hash the exact bytes served by the endpoint, before JSON decoding.
        require(isinstance(body, bytes) and len(body) <= 262144, "Invalid style bytes")
        if "pinned_styles" in release:
            require(hashlib.sha256(body).hexdigest() == paths[key].split("/")[-2], "Style digest mismatch")
        style = json.loads(body)
        if "style_revision" in release:
            require(style.get("metadata", {}).get("spector:style_revision") == release["style_revision"], "Style revision mismatch")
        require("imports" not in style and isinstance(style.get("layers"), list)
                and style["layers"] and all(isinstance(layer, dict) for layer in style["layers"]), "Unexpected style revision or layers")
        require(style.get("version") == 8 and style.get("sources") == {"spector": {"type": "vector", "url": release["tilejson"]}}, "Unexpected style source")
        if assets is not None:
            require(fingerprint(assets) and release.get("labels_available") is True, "Invalid assets")
            root = origin + "/maps/assets/" + assets
            require(style.get("sprite") == root + "/sprite" and style.get("glyphs") == root + "/{fontstack}/{range}.pbf", "Asset origin mismatch")
        else:
            require("sprite" not in style, "Unexpected sprite")
        require(("glyphs" in style) == release["labels_available"], "Incorrect labels declaration")
        if "glyphs" in style:
            glyphs = style["glyphs"]
            parts = urlsplit(glyphs.replace("{fontstack}", "fonts").replace("{range}", "0-255"))
            require(parts.scheme == "https" and parts.hostname and parts.username is None and parts.password is None
                    and "?" not in glyphs and "#" not in glyphs and glyphs.count("{fontstack}") == 1
                    and glyphs.count("{range}") == 1, "Invalid glyph template")
    require(tile.get("tiles") == [prefix + "/tiles/{z}/{x}/{y}.pbf"], "Unexpected tile template")
    require(tile.get("tilejson") == "3.0.0" and tile.get("scheme") == "xyz" and tile.get("bounds") == b
            and all(type(v) in (int, float) for v in tile["bounds"]), "TileJSON version, bounds or scheme mismatch")
    require(type(tile.get("minzoom")) is int and type(tile.get("maxzoom")) is int
            and tile["minzoom"] == manifest["min_zoom"] and tile["maxzoom"] == manifest["max_zoom"]
            and tile.get("attribution") == attribution, "Tile zoom or attribution mismatch")
    return version, manifest

def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("origin", help="Dedicated HTTPS passenger origin, never include a private code")
    parser.add_argument("--paired", action="store_true", help="Prompt for private code to validate GET session/active")
    args = parser.parse_args()
    try:
        origin = origin_from(args.origin)
        opener = passenger_opener()
        check_health(opener, origin)
        print("PASS: direct health endpoints")
        release = checked_json(opener, origin, "/maps/current.json")
        version = release.get("version")
        require(fingerprint(version), "Invalid map version")
        styles = {key: checked_bytes(opener, origin, path) for key, path in style_paths(origin, release).items()}
        tile = checked_json(opener, origin, f"/maps/{version}/tilejson.json")
        version, manifest = verify_document(origin, release, styles, tile)
        if "pinned_styles" in release:
            print("PASS: public Spector Maps manifest, SHA-256 of all pinned styles and matching TileJSON")
        else:
            print("PASS: legacy styles and TileJSON matched. No style hashes were published.")
        print("Map labels declared:", bool(release.get("labels_available")))
        if args.paired:
            if not sys.stdin.isatty():
                raise ValueError("Run --paired interactively; no credentials in command arguments.")
            token = getpass.getpass("Private sandbox passenger code (not echoed): ").strip()
            require(fingerprint(token), "Invalid passenger code format")
            session = checked_json(opener, origin, "/v1/mobile/session", token)
            require(session.get("mode") == "sandbox" and session.get("api_version") == 1, "Wrong session mode or API version")
            require(session.get("expires_at_ms", 0) > time.time() * 1000, "Pairing expired")
            classes = session.get("service_classes")
            require(isinstance(classes, list) and 1 <= len(classes) <= 4 and len(set(classes)) == len(classes)
                    and set(classes) <= {"economy", "comfort", "business", "xl"}, "Invalid passenger classes")
            pin = session.get("map") or {}
            require(pin.get("version") == version and pin.get("graph_sha256") == manifest["graph_sha256"] and pin.get("gazetteer_sha256") == manifest["gazetteer_sha256"], "Session map/graph/gazetteer mismatch")
            active = checked_json(opener, origin, "/v1/mobile/bookings/active", token)
            require(active is None or isinstance(active, dict), "Unexpected active-order response")
            print("PASS: authenticated sandbox session and active-order read; active order present:", active is not None)
        print("LIMITATION: public metadata only; tile rendering, glyph rendering, booking, cancellation and device acceptance are not tested by this script.")
        return 0
    except HTTPError as e:
        with e:
            print("FAIL: " + http_failure(e), file=sys.stderr)
    except (URLError, OSError, HTTPException, ValueError, KeyError, TypeError, AttributeError, OverflowError) as e:
        # Never emit raw responses, request URLs, headers, or private codes.
        print("FAIL: passenger origin or contract validation failed (" + type(e).__name__ + ").", file=sys.stderr)
    return 1

if __name__ == "__main__":
    raise SystemExit(main())
