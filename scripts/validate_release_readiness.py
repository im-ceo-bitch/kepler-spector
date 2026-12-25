#!/usr/bin/env python3
"""Stage 07 offline source invariants and Python probe fixtures, not Swift tests."""
import ast
import copy
import importlib.util
import pathlib
import subprocess
import sys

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
          "attempt == rendererAttempt", "arabic == rendererLanguage", "mapMoving = moving",
          "if moving { clearInspection() }", "inspection == id, point == center", "accessibilityHidden(loaded != true)")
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
    version = "a" * 64
    prefix = origin + "/maps/" + version
    release = {"version": version, "manifest": {"schema_version": 1, "graph_sha256": "b" * 64,
               "gazetteer_sha256": "c" * 64, "bounds": [38, 20, 50, 30],
               "min_zoom": 0, "max_zoom": 16, "source": {"attribution": "Fixture"}},
               "tilejson": prefix + "/tilejson.json",
               "style_en": prefix + "/style-en.json", "style_ar": prefix + "/style-ar.json"}
    styles = {lang: {"version": 8, "sources": {"spector": {"type": "vector", "url": release["tilejson"]}}}
              for lang in ("en", "ar")}
    tile = {"tiles": [prefix + "/tiles/{z}/{x}/{y}.pbf"], "scheme": "xyz", "bounds": [38,20,50,30]}
    assert probe.origin_from(origin + "/") == origin
    assert probe.verify_document(origin, release, styles, tile)[0] == version

    def rejects(test):
        try:
            test()
        except ValueError:
            return
        raise AssertionError("Invalid fixture accepted")

    for invalid in ("http://passenger.example.invalid", origin + "/path", origin + "?token=x",
                    "https://user:secret@passenger.example.invalid", origin + "#fragment"):
        rejects(lambda: probe.origin_from(invalid))
    for field, value in (("tilejson", "https://other.example.invalid/tilejson.json"), ("style_ar", prefix + "/style-en.json")):
        edited = copy.deepcopy(release); edited[field] = value
        rejects(lambda: probe.verify_document(origin, edited, styles, tile))
    edited = copy.deepcopy(release); edited["manifest"]["graph_sha256"] = "invalid"
    rejects(lambda: probe.verify_document(origin, edited, styles, tile))
    edited = copy.deepcopy(styles); edited["ar"]["sprite"] = "https://other.example.invalid/sprite"
    rejects(lambda: probe.verify_document(origin, release, edited, tile))
    edited = copy.deepcopy(tile); edited["tiles"] = ["https://other.example.invalid/{z}/{x}/{y}"]
    rejects(lambda: probe.verify_document(origin, release, styles, edited))
    edited = copy.deepcopy(tile); edited["bounds"] = [0,0,1,1]
    rejects(lambda: probe.verify_document(origin, release, styles, edited))
    print("PASS: Python read-only probe fixtures (valid manifest and 11 invalid cases).")
    print("LIMITATION: source checks and synthetic Python fixtures only; no Swift compilation, SDK validation, device, backend or network execution.")

if __name__ == "__main__":
    main()
