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
endpoints = ["session", "route", "quotes", "bookings", "bookings/active", "search", "reverse", "pickup", "context", "sandbox/runs"]
for path in endpoints:
    assert '"/v1/mobile/' + path + '"' in source, path
for path in ('/cancel', '/advance', '/eta'):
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
assert 'PassengerKeychain.read()' in app and 'state = .secureUnavailable' in app
assert 'state = .unpaired' in app and 'PassengerWelcome(bootstrap: bootstrap, location: location)' in app
guest = read("Spector/Features/PassengerWelcome.swift")
panel = read("Spector/Features/PassengerBookingPanel.swift")
assert 'SpectorAtlasBrowser(launch: true)' not in app + guest
assert 'NativeRidePresentation(' in guest and 'HomePanel(' in guest and 'PassengerBookingPanel(' in guest
assert 'HomeArtwork()' in guest and 'FareCard(' in panel
assert 'PassengerMapSwitch(provider:' in home and 'PassengerMapSwitch(provider:' in guest
assert 'PassengerConnectSheet' not in app + guest and 'PassengerAccessForm(' in panel
assert 'guard let intent = draft.intent' in panel
assert 'try bootstrap.connect(connection, taxi: taxi)' in app
assert not any(key in panel + guest for key in ['DemoRideService(', 'FareQuote(', 'BookingRequest(', 'MobileRideService('])
assert 'try PassengerKeychain.save(connection)' in app
# The App Store / TestFlight root must never construct a demo trip.
def release_only(source):
    stack = [True]
    lines = []
    for line in source.splitlines():
        token = line.strip()
        if token == "#if DEBUG":
            stack.append(False)
        elif token == "#else":
            assert len(stack) == 2, token
            stack[-1] = not stack[-1]
        elif token == "#endif":
            assert len(stack) == 2, token
            stack.pop()
        elif all(stack):
            lines.append(line)
    assert len(stack) == 1
    return "\n".join(lines)
release_app, release_home = release_only(app), release_only(home)
assert 'DemoRideService(' not in release_app
assert 'PassengerWelcome(bootstrap: bootstrap, location: location)' in release_app
assert 'private struct PassengerMap:' not in release_home
assert 'PassengerMap(store:' not in release_home.replace('ConnectedPassengerMap(store:', '')
assert 'MapCompass(scope:' not in release_home
assert 'MapStyle' not in release_home
assert 'state = .unpaired' in release_app
assert 'guard try PassengerKeychain.read() == nil else' in release_app
assert 'https://spector.iumrah.app' in release_app
assert 'self.service = MobileRideService' in store and 'mapService = MobileMapService' in store
assert 'if let connection = store.connection' in home and 'ConnectedPassengerMap(' in home
assert 'SpectorPinPicker(' in address and 'else if let connection = store.connection' in address
assert 'store.mapService.search(query, nearby: startPoint, language: language, airport: nearbyAirports)' in address
assert 'DemoAtlasPicker(' not in release_only(address) and 'DemoAtlasCanvas(' not in release_home
assert 'LocalAtlasService()' in store and 'AppleMapService' not in store
assert 'ready = false; recoveryFailed = true' in store
assert 'map.sha' not in service and 'release.manifest.graph_sha256' in maps
assert 'NSPrivacyCollectedDataTypePreciseLocation' in read("Spector/Resources/PrivacyInfo.xcprivacy")
if backend:
    rust_api = (backend / "crates/spector-api/src/mobile.rs").read_text()
    rust_geo = (backend / "crates/spector-api/src/mobile/intelligence.rs").read_text()
    rust_model = (backend / "crates/spector-mobile/src/lib.rs").read_text()
    rust_maps = (backend / "maps/spector-maps-delivery/src/service.rs").read_text()
    routes = rust_api + rust_geo
    # Audit the complete V1 passenger HTTP surface, including each method on a
    # shared path. A newly published route must be reviewed before reporting
    # complete coverage. Core/Maps/Lab library methods are outside HTTP.
    wire = set()
    for path, handlers in re.findall(r'\.route\(\s*"(/v1/mobile/[^"]+)"\s*,\s*((?:get|post)\(\w+\)(?:\.(?:get|post)\(\w+\))*)\s*\)', routes):
        wire.update((verb.upper(), path) for verb in re.findall(r'(get|post)\(', handlers))
    mobile_calls = set()
    for verb, expression in re.findall(
            r'\b(?:http|client)\.(get|post)\(("[^"\n]+"(?:\s*\+\s*(?:[\w.]+(?:\(\))?|"[^"\n]+"))*)', source):
        if expression.startswith('"/v1/mobile/'):
            path = re.sub(r'(?:ride\.)?id\.uuidString\.lowercased\(\)', "{id}", expression)
            path = re.sub(r'["\s+]', "", path)
            mobile_calls.add((verb.upper(), path))
    extensions = {("POST", "/v1/mobile/endpoints"), ("POST", "/v1/mobile/bookings/{id}/frame")}
    assert extensions <= mobile_calls
    missing = extensions - wire
    assert not missing or missing == extensions, "Incomplete directed passenger API"
    assert wire == mobile_calls - missing, f"Passenger route drift. Server only: {sorted(wire-mobile_calls)}; iOS only: {sorted(mobile_calls-wire)}"
    assert len(wire) >= 17, "Expected complete V1 surface"
    if not missing:
        modules = backend / "crates/spector-api/src/mobile"
        directed = (modules / "directed.rs").read_text()
        frame = (modules / "frame.rs").read_text()
        matrix = (modules / "matrix.rs").read_text()
        assert '"directed-passenger-v1"' in rust_api and '"directed-passenger-v1"' in client
        assert all(k in rust_api and k in client for k in ("pickup_stop", "dropoff_stop"))
        assert all(k in directed for k in ("resolve_endpoint_with_policy", "validate_stops", "directed_route"))
        assert all(k in matrix for k in ("prepare_window", "checked_rows", "spector_dispatch::rank", "dispatch_commit"))
        for key in ("trip_revision", "plan_id", "position_id", "known_position_id", "previous_position_id", "graph_sha256", "geometry"):
            assert key in frame and key in service, key
        assert "passenger_frame(" in frame and "update_eta(" in frame and "plan_id" in rust_model
        assert "mapService = MobileMapService(connection: refreshed)" in store
        assert "directed: connection.maps06Enabled" in service and "connection.maps06Enabled" in maps
        print("PASS: directed API source fields, assignment and tracking call sites.")
    for field in ("status", "ambiguous", "shortlist_truncated"):
        assert f'"{field}"' in rust_geo and field in maps, field
    for status in ("Ok", "OfficialShortAddressUnavailable"):
        assert status in (backend / "maps/spector-geocoding/src/model.rs").read_text()
    assert "official_short_address_unavailable" in maps and "results.noticeKeys" in address
    print(f"PASS: {len(wire)} distinct mobile HTTP method/path pairs checked.")
    print("Server supports legacy only, directed calls must stay gated." if missing else "Directed pair and frame routes present in source.")
    for path in endpoints:
        assert '"/v1/mobile/' + path + '"' in routes, path
    for suffix in ('cancel', 'advance', 'eta'):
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
    pricing = (backend / "core/spector-pricing/src/lib.rs").read_text()
    eta_engine = (backend / "maps/spector-eta/src/lib.rs").read_text()
    estimate = read("Spector/Core/JourneyEstimate.swift")
    assert "m.ceil() as u64" in pricing and "distanceMeters.rounded(.up)" in estimate
    assert "driving_seconds: eta.leg.driving_seconds" in pricing and "route.durationSeconds == reference.serverDrivingSeconds" in estimate
    assert "snap_radius_m: 50." in eta_engine and "ServiceClass::Premium" in rust_api
    assert "MAX_METERS: u64 = 2_000_000" in pricing and "MAX_SECONDS: u64 = 172_800" in pricing
    assert 'body["code"] == "fare_expired"' in client and '"fare_expired"' in (backend / "crates/spector-api/src/pricing.rs").read_text()
    assert "JourneyEstimate.fetch(" in store and "estimateID: currentEstimate?.id" in store
    assert "store.monitorOffers(until:" in home and "store.monitorTelemetry(until:" in home
    eta = (backend / "crates/spector-api/src/eta_decisions.rs").read_text()
    models = read("Spector/Core/Models.swift")
    for field in ("live_leg", "live_status", "trip_revision", "live_arrival_at_ms", "pickup_band_latest_ms", "live_basis", "live_evaluated_at_ms"):
        assert field in eta and field in models, field
    for field in ("evaluated_at_ms", "nearby_available", "count_capped", "facilities", "current_requests", "comparable_slots"):
        assert field in rust_geo and field in models, field
    for field in ("walking", "confidence", "linked_site_ids", "entry_kind", "policy_status", "curb_side_verified",
                  "site_status", "candidate_search_truncated", "fallback_required", "pedestrian_access_verified",
                  "stopping_permission_verified", "passenger_offset_m"):
        assert field in rust_geo and field in maps, field
    assert 'sandbox_enabled' in rust_api and 'session.sandbox_enabled == true' in service
    assert 'context_enabled' in rust_api and 'session.context_enabled == true' in service
    assert 'sandbox/runs/{id}/cancel' in routes and 'sandbox/runs/{id}' in routes
    assert 'func startRun(' in service and 'func cancelRun(' in service and 'func readRun(' in service
    assert 'pinned_styles' in manifest and 'pinned_styles' in rust_maps
    assert 'FRESH_MS: i64 = 30_000' in (backend / "maps/spector-telemetry/src/lib.rs").read_text()
    assert 'maximumAge: TimeInterval = 30' in read("Spector/Core/ActiveRide.swift")
    demand = (backend / "core/spector-demand/src/lib.rs").read_text()
    assert "pub expected_requests_milli: Option<u32>" in demand and "let expected_requests_milli: Int?" in models
    assert "MAX_REQUESTS_PER_SLOT: usize = 20_000" in demand and "comparable_requests: [Option<u32>; 4]" in demand
    assert "sandbox_staging_not_passenger_pickup" in rust_geo and "sandbox_staging_not_passenger_pickup" in read("Spector/Core/PinSelection.swift")
    submission = service.split("func book(_ request:", 1)[1].split("func status(id:", 1)[0]
    assert submission.index("try await checkPickup(") < submission.index("try journal.save(") < submission.index("try await http.post(")
    print("PASS: passenger request/response fields and route paths match supplied Rust sources.")
else:
    print("Backend source comparison skipped: pass backend repository root as argument.")
print("PASS: static mode isolation, secure session, request identity, server amount, graph pinning and privacy declarations.")
print("LIMITATION: no Swift compile, network requests, server, tiles or device execution performed.")
