#!/usr/bin/env python3
"""Offline source invariants and Python probe fixtures, not Swift tests."""
import ast
import copy
import hashlib
import importlib.util
import io
import json
import pathlib
import subprocess
import sys
from unittest.mock import Mock

ROOT = pathlib.Path(__file__).resolve().parents[1]
sys.dont_write_bytecode = True

def check(path, *needles):
    source = (ROOT / path).read_text()
    for needle in needles:
        if needle not in source:
            raise AssertionError(f"{path}: missing expected invariant: {needle}")

def main():
    if len(sys.argv) != 2 or not (pathlib.Path(sys.argv[1]) / "crates/spector-api").is_dir():
        raise SystemExit("Usage: python3 scripts/validate_release_readiness.py /path/to/spector-backend-main")
    check("Spector/Design/DesignSystem.swift", "#if compiler(>=6.2)", "#available(iOS 26.0, *)")
    check("Spector/Features/SpectorNativeMap.swift", "coordinator.active = false", "uiView.delegate = nil",
          "attempt == rendererAttempt", "styleURL == rendererStyle", 'release.passengerStyle(language: language, dark: dark, driving: appearance.driving)', ".onChange(of: styleKey)", "mapMoving = moving",
          "if fittingPreview == nil || fittingPreview != selection.preview?.id { clear() }",
          "if center?.represents(point) != true { clear(); center = point }",
          "selection.invalidate()", "guard usable, let center else { return }",
          "selection.settle(at: center", ".task(id: work?.id)", "monitor.isSettled(at: $0)",
          "LocationProvider.isFresh(fix", "&& !expiredFix", "initialFix?.timestamp",
          "accessibilityHidden(loaded != true)")
    check("Spector/Features/SpectorNativeMap.swift", "guard coordinator.active else", "coordinator.stopVehicle(uiView)",
          "CADisplayLink(target:", "motion.frame(now:", "marker.kind != .vehicle", "vehicle: store.visibleVehicle()",
          "accessibilityReduceMotion", "view.bounds.height > 0", "insets != view.contentInset")
    check("Spector/Core/TripStore.swift", "func visibleVehicle(", "connection.release.contains(sample.point)",
          "JourneyEstimate.connects(summary.coordinates", "guard !viewport.nativeMoved", "func focusOnVehicle()")
    check("Spector/Core/VehicleMotion.swift", "sample.phase == .inProgress", "previous.epoch == sample.epoch",
          "previous.revision == sample.revision", "latest.isFresh(at: now)", "a.unique, b.unique")
    check("Spector/Core/PinSelection.swift", "request == work", "request.id == requestID",
          "request.language == language", "isSettled(request.point)", "options?.policy.permitsSelection",
          "previewID == preview?.id", "service.pickupOptions(item.place.point",
          "service.reverse(work.point", "service.pickupOptions(work.point", "Task.isCancelled")
    if "backend.inspectPin" in (ROOT / "Spector/Features/SpectorNativeMap.swift").read_text():
        raise AssertionError("Manual pin lookup restored")
    check("Spector/Core/TripStore.swift", "mobileService.leg(for: current", "activeLeg.matches(ride)",
          "activeLeg.frame.arrival(at: now)", "monitorTelemetry(until", "activeLeg = nil")
    check("Spector/Core/VehicleMotion.swift", "prior.positionID == current.previousPositionID",
          "current.frame.playback", "current.planID", "chain.start_before_ms")
    check("Spector/Core/PinSelection.swift", "stop.confirmable", "endpoints.directedOptions(stop.request)",
          "guard !directed, preview == nil")
    check("Spector/Features/SpectorNativeMap.swift", "route: store.visibleRoute", "pin.directedConfirm")
    check("Spector/Core/LocationAndRouting.swift", "maximumFixAge: TimeInterval = 60", "Self.isFresh", "seconds(25)")
    check("Spector/Features/AddressSearchView.swift", "LocationProvider.isFresh", "location.confirmFix")
    check("Spector/Core/PassengerClient.swift", "guard expires.map", "PassengerNoRedirect()", "httpShouldSetCookies = false")
    check("Spector/Core/TripStore.swift", "monitorPairingExpiry()", "generation = UUID()", "pendingTerminalAcknowledgement",
          "try localArchive.save", "acknowledgeStoredTerminal()", "!hasExpiredPairing")
    check("Spector/Core/MobileRideService.swift", "clearIfMatches(rideID:", "acknowledgeTerminal")
    check("Spector/Features/RideHomeView.swift", "backend.openConnection", "sheet = .connection", "remoteUncertain:")
    check("Spector/Core/RideActivityPolicy.swift", "!snapshot.statusUncertain", "statusUncertain: uncertain ? true : nil")
    check("SpectorRideWidget/SpectorRideWidget.swift", "state.statusUncertain == true")
    for script in sorted((ROOT / "scripts").glob("*.sh")):
        subprocess.run(["bash", "-n", str(script)], check=True)
    for script in sorted((ROOT / "scripts").glob("*.py")):
        ast.parse(script.read_text(), filename=script.name)
    print("PASS: static renderer lifecycle, fresh GPS, expiration gates, durable terminal journal, stale activity, compiler guards and script syntax.")

    spec = importlib.util.spec_from_file_location("probe", ROOT / "scripts/verify_passenger_origin.py")
    probe = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(probe)
    origin = "https://passenger.example.invalid"
    opener = probe.passenger_opener()
    assert dict(opener.addheaders)["User-Agent"] == "SpectorPassengerCheck/1.0"
    assert any(isinstance(h, probe.NoRedirect) for h in opener.handlers)
    for status, raw, expected in (
        (530, b"error code: 1033", "Cloudflare 1033"),
        (403, b"error code: 1010", "Cloudflare 1010"),
        (403, b"Access denied", None),
        (530, b"error code: 1016", None),
        (401, b"error code: 1010", None),
    ):
        with probe.HTTPError(origin + "/private", status, "private", {}, io.BytesIO(raw + b" private")) as err:
            reason = probe.http_failure(err)
        assert str(status) in reason and "private" not in reason
        assert (expected in reason if expected else "Cloudflare" not in reason)

    def health(live, ready):
        transport = Mock()
        def respond(req, timeout):
            assert req.get_method() == "GET" and not req.has_header("Authorization")
            body = {origin + "/health/live": live, origin + "/health/ready": ready}[req.full_url]
            response = io.BytesIO(body)
            response.status = 200
            return response
        transport.open.side_effect = respond
        probe.check_health(transport, origin)
        assert transport.open.call_count == 2

    health(b'{"live":true}', b'{"ready":true}')
    for bad in (b'{"ready":false}', b'{"ready":1}', b'{}', b'null', b'<html>'):
        try:
            health(b'{"live":true}', bad)
        except ValueError:
            continue
        raise AssertionError("Invalid HTTP 200 health response accepted")
    print("PASS: diagnostic client identity, health JSON, safe Cloudflare error reporting.")
    version = "a" * 64
    prefix = origin + "/maps/" + version
    release = {"version": version, "manifest": {"schema_version": 1, "graph_sha256": "b" * 64,
               "gazetteer_sha256": "c" * 64, "bounds": [38, 20, 50, 30],
               "min_zoom": 0, "max_zoom": 16, "source": {"attribution": "Fixture"},
               "fusion": {"attribution": "Second source"}},
               "tilejson": prefix + "/tilejson.json",
               "labels_available": False, "style_revision": "fixture", "pinned_styles": {"en": {}, "ar": {}}}
    styles = {}
    def pin(descriptor, bodies, language, dark, **overrides):
        key = language + ("-dark" if dark else "")
        name = "/style-" + key + ".json"
        style = {"version": 8, "name": key, "metadata": {"spector:style_revision": "fixture"},
                 "layers": [{"id": "background", "type": "background"}],
                 "sources": {"spector": {"type": "vector", "url": descriptor["tilejson"]}}, **overrides}
        bodies[key] = json.dumps(style).encode()
        digest = hashlib.sha256(bodies[key]).hexdigest()
        descriptor["style_" + key.replace("-", "_")] = prefix + name
        descriptor["pinned_styles"][language]["night" if dark else "day"] = prefix + "/styles/" + digest + name
    for language in ("en", "ar"):
        for dark in (False, True):
            pin(release, styles, language, dark)
    tile = {"tilejson": "3.0.0", "tiles": [prefix + "/tiles/{z}/{x}/{y}.pbf"], "scheme": "xyz",
            "bounds": [38,20,50,30], "minzoom": 0, "maxzoom": 16, "attribution": "Fixture; Second source"}
    assert probe.origin_from(origin + "/") == origin
    assert probe.verify_document(origin, release, styles, tile)[0] == version
    legacy = {k: v for k, v in release.items() if k not in ("pinned_styles", "style_revision", "style_ar_dark", "style_en_dark")}
    assert probe.verify_document(origin, legacy, {k: styles[k] for k in ("ar", "en")}, tile)[0] == version

    def rejects(test):
        try:
            test()
        except ValueError:
            return
        raise AssertionError("Invalid fixture accepted")

    for invalid in ("http://passenger.example.invalid", origin + "/path", origin + "?token=x",
                    "https://user:secret@passenger.example.invalid", origin + "#fragment"):
        rejects(lambda: probe.origin_from(invalid))
    for key in ("pinned_styles", "style_revision"):
        edited = release.copy()
        del edited[key]
        rejects(lambda: probe.verify_document(origin, edited, styles, tile))
        edited[key] = None
        rejects(lambda: probe.verify_document(origin, edited, styles, tile))
    for field, value in (("tilejson", "https://other.example.invalid/tilejson.json"), ("style_ar", prefix + "/style-en.json")):
        edited = copy.deepcopy(release); edited[field] = value
        rejects(lambda: probe.verify_document(origin, edited, styles, tile))
    edited = copy.deepcopy(release); edited["manifest"]["graph_sha256"] = "invalid"
    rejects(lambda: probe.verify_document(origin, edited, styles, tile))
    for overrides in ({"sprite": "https://other.example.invalid/sprite"}, {"layers": []},
                      {"metadata": {"spector:style_revision": "old"}}, {"imports": []}):
        edited, modified = copy.deepcopy(release), styles.copy()
        pin(edited, modified, "ar", False, **overrides)
        rejects(lambda: probe.verify_document(origin, edited, modified, tile))
    for key in styles:
        modified = styles.copy()
        modified[key] += b"\n"  # Equivalent JSON, different bytes.
        rejects(lambda: probe.verify_document(origin, release, modified, tile))
    for field, value in (("tiles", ["https://other.example.invalid/{z}/{x}/{y}"]), ("bounds", [0,0,1,1]),
                         ("scheme", "tms"), ("tilejson", "2.0.0"), ("minzoom", 1), ("maxzoom", 17),
                         ("attribution", "Fixture")):
        edited = {**tile, field: value}
        rejects(lambda: probe.verify_document(origin, release, styles, edited))
        del edited[field]
        rejects(lambda: probe.verify_document(origin, release, styles, edited))
    print("PASS: Python read-only probe fixtures including all day/night style hashes and TileJSON consistency.")
    print("LIMITATION: source checks and synthetic Python fixtures only; no Swift compilation, SDK validation, device, backend or network execution.")

if __name__ == "__main__":
    main()
