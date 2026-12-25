#!/usr/bin/env python3
"""Static contract audit against the owner-supplied Rust backend. Not runtime integration."""
from pathlib import Path
import re, sys, json, plistlib

root = Path(__file__).resolve().parents[1]
backend = Path(sys.argv[1]).resolve() if len(sys.argv) == 2 else None
read = lambda rel: (root / rel).read_text()
client = read("Spector/Core/PassengerClient.swift")
service = read("Spector/Core/MobileRideService.swift")
maps = read("Spector/Core/MobileMapService.swift")
manifest = read("Spector/Core/SpectorMapRelease.swift")
store = read("Spector/Core/TripStore.swift")
home = read("Spector/Features/RideHomeView.swift")
address = read("Spector/Features/AddressSearchView.swift")
app = read("Spector/App/SpectorApp.swift")
source = client + service + maps
endpoints = ["session", "route", "quotes", "bookings", "bookings/active", "search", "reverse", "pickup"]
for path in endpoints:
    assert '"/v1/mobile/' + path + '"' in source, path
for path in ('/cancel', '/advance'):
    assert path in service, path
assert 'code, forHTTPHeaderField: "Authorization"' in client
assert 'kSecAttrAccessibleWhenUnlockedThisDeviceOnly' in client and 'kSecItemNotFound' not in client
assert 'errSecItemNotFound' in client and 'UserDefaults' not in client.replace('No UserDefaults', '')
assert 'completionHandler(nil)' in manifest
assert 'config.urlCache = nil' in client and 'config.httpShouldSetCookies = false' in client
assert 'try journal.save(request)' in service and 'booking_id: request.idempotencyKey' in service
assert 'expected_total_halalas: request.quote.total.minorUnits' in service
assert 'pickupMinutes: 0' in service and 'Premium is not Electric' in client
assert 'case "assigned", "accepted": phase = .assigned' in service
assert 'PassengerKeychain.read()' in app and 'trip = nil' in app
assert 'self.service = MobileRideService' in store and 'mapService = MobileMapService' in store
assert 'if let connection = store.connection' in home and 'ConnectedPassengerMap(' in home
assert 'SpectorPinPicker(' in address and 'guard !store.isConnected else' in address
assert 'if nearbyAirports && !store.isConnected' in address
assert 'ready = false; recoveryFailed = true' in store
assert 'map.sha' not in service and 'release.manifest.graph_sha256' in maps
assert 'NSPrivacyCollectedDataTypePreciseLocation' in read("Spector/Resources/PrivacyInfo.xcprivacy")
if backend:
    rust_api = (backend / "crates/spector-api/src/mobile.rs").read_text()
    rust_geo = (backend / "crates/spector-api/src/mobile/intelligence.rs").read_text()
    rust_model = (backend / "crates/spector-mobile/src/lib.rs").read_text()
    rust_maps = (backend / "crates/spector-maps-delivery/src/service.rs").read_text()
    routes = rust_api + rust_geo
    for path in endpoints:
        assert '"/v1/mobile/' + path + '"' in routes, path
    for suffix in ('cancel', 'advance'):
        assert '"/v1/mobile/bookings/{id}/' + suffix + '"' in routes
    for field in ('id', 'booking_id', 'pickup', 'dropoff', 'state', 'revision', 'created_at_ms', 'updated_at_ms', 'quote', 'telemetry', 'total_halalas', 'expires_at_ms', 'service_class', 'currency', 'driving_seconds', 'distance_m'):
        assert re.search(r'pub\s+'+field+r':', rust_model), field
        assert re.search(r'\b'+field+r'\b', service), field
    for field in ('mode', 'api_version', 'session_id', 'expires_at_ms', 'service_classes', 'map', 'driver_simulation_enabled'):
        assert '"'+field+'"' in rust_api and field in client
    for key in ('graph_sha256', 'geometry', 'distance_m', 'driving_seconds'):
        assert '"'+key+'"' in rust_api and key in maps
    for key in ('hits', 'label', 'coordinate', 'address_verified', 'candidates', 'requires_local_confirmation'):
        assert '"'+key+'"' in rust_geo and key in maps
    for key in ('current.json', 'style-en.json', 'style-ar.json', 'tilejson.json', 'labels_available'):
        assert key in rust_maps and key in manifest
    print("PASS: passenger request/response fields and route paths match supplied Rust sources.")
else:
    print("Backend source comparison skipped: pass backend repository root as argument.")
print("PASS: static mode isolation, secure session, request identity, server amount, graph pinning and privacy declarations.")
print("LIMITATION: no Swift compile, network requests, server, tiles or device execution performed.")
