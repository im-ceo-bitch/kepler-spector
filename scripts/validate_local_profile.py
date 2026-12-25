#!/usr/bin/env python3
"""Static stage 06 audit. Does not run Swift, simulator or backend."""
from pathlib import Path
import sys
root = Path(__file__).resolve().parents[1]
read = lambda path: (root / path).read_text()
archive = read("Spector/Core/PassengerLocalArchive.swift")
store = read("Spector/Core/TripStore.swift")
service = read("Spector/Core/MobileRideService.swift")
client = read("Spector/Core/PassengerClient.swift")
bootstrap = read("Spector/App/SpectorApp.swift")
profile = read("Spector/Features/ProfileView.swift")
options = read("Spector/Features/BookingOptions.swift")
project = read("Spector.xcodeproj/project.pbxproj")
for path in ("PassengerLocalArchive.swift", "SettingsComponents.swift", "PassengerLocalArchiveTests.swift"):
    assert path in project, path
assert ".completeFileProtection" in archive and ".atomic" in archive and "isExcludedFromBackup = true" in archive
assert "historyLimit = 50" in archive and "placeLimit = 40" in archive
assert "copy.telemetry = nil" in archive and "copy.assignment = nil" in archive
assert "ride.phase.isTerminal" in archive and "ride.serverRevision" in archive
assert "previous.accepts(record)" in archive
assert "origin.url.absoluteString" in client and "sessionID.uuidString" in client and "SHA256.hash" in client
assert "connection.localScope" in bootstrap and "connection.localScope" in service
assert 'appending(path: "demo"' in bootstrap
assert 'if let prior = try journal.record(), let id = prior.rideID' in service
assert "observed.booking_id == prior.request.idempotencyKey" in service
assert "recordTerminal(restored)" in store and "recordTerminal(value)" in store
assert "guard canEditLocalData" in store and "localDataReadFailed" in store
assert "pickupConfirmed = !isConnected" in store and "guard canRepeat(previous)" in store
assert "store.repeatTrip(ride)" in profile and "if store.repeatTrip(ride) { onRepeat() }" in profile
assert "store.savedPlaces.remove" not in profile
assert "store.clearLocalHistory()" in profile and "history.connectedLocal" in profile
assert "SettingsCanvas" in profile and "SettingsGroup" in profile and "Form {" not in profile and "List {" not in profile
assert "settings.spectorMapOnly" in profile and "settings.pushUnavailable" in profile
assert "model.request()" not in profile
assert "store.canEditTripOptions" in options
assert "history" not in "\n".join(line for line in service.splitlines() if "http.get(" in line)
if len(sys.argv) == 2:
    rust = Path(sys.argv[1]) / "crates/spector-api/src/mobile.rs"
    routes = rust.read_text()
    assert '.route("/v1/mobile/bookings/{id}", get(status))' in routes
    assert '"/v1/mobile/history"' not in routes and '"/v1/mobile/profile"' not in routes
print("PASS: static scoped local records, protected writes, terminal recovery, repeat-route guard, honest unavailable features, settings surfaces and test target references.")
print("LIMITATION: no Swift compile, device, permission, history persistence or network execution.")
