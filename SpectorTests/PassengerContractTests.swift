import XCTest
@testable import Spector

final class PassengerContractTests: XCTestCase {
    private let bookingID = UUID(uuid: (0,0,0,0,0,0,64,0,128,0,0,0,0,0,0,1))
    private let tripID = UUID(uuid: (0,0,0,0,0,0,64,0,128,0,0,0,0,0,0,2))
    private let quoteID = UUID(uuid: (0,0,0,0,0,0,64,0,128,0,0,0,0,0,0,3))
    private func response(state: String, revision: Int, serviceClass: String = "comfort", currency: String = "SAR") throws -> PassengerRideDTO {
        try JSONDecoder().decode(PassengerRideDTO.self, from: payload(state: state, revision: revision,
            serviceClass: serviceClass, currency: currency))
    }

    private func payload(state: String, revision: Int, serviceClass: String = "comfort", currency: String = "SAR") throws -> Data {
        let body: [String: Any] = [
            "id": tripID.uuidString, "booking_id": bookingID.uuidString,
            "pickup": ["lat": 24.7, "lon": 46.6705], "dropoff": ["lat": 24.7, "lon": 46.6718],
            "state": state, "revision": revision, "created_at_ms": 1790000000000 as Int64,
            "updated_at_ms": 1790000001000 as Int64,
            "quote": ["id": quoteID.uuidString, "service_class": serviceClass, "total_halalas": 1805,
                      "currency": currency, "expires_at_ms": 4102444800000 as Int64,
                      "distance_m": 150, "driving_seconds": 20],
            "telemetry": NSNull()
        ]
        return try JSONSerialization.data(withJSONObject: body)
    }

    func testHealthRequiresBothRustFlagsAndHTTP200() {
        let live = Data(#"{"live":true}"#.utf8)
        let ready = Data(#"{"ready":true}"#.utf8)
        let valid = BackendHealthClient.Result(live: (200, live), ready: (200, ready))
        XCTAssertTrue(valid.isReady)
        for status in [202, 204, 302, 403, 503, 530] {
            let failed = BackendHealthClient.Result(live: (200, live), ready: (status, ready))
            XCTAssertFalse(failed.isReady)
            XCTAssertEqual(failed.readyStatus, status)
            XCTAssertFalse(BackendHealthClient.Result(live: (status, live), ready: (200, ready)).isReady)
        }
        for text in [#"<html>"#, #"{"ready":false}"#, #"{"ready":1}"#, #"{"ready":"true"}"#, "null", "{}"] {
            XCTAssertFalse(BackendHealthClient.Result(live: (200, live), ready: (200, Data(text.utf8))).isReady)
        }
        XCTAssertFalse(BackendHealthClient.Result(live: (200, ready), ready: (200, live)).isReady)
        XCTAssertFalse(BackendHealthClient.Result(live: (200, live), ready: (200, ready + Data(repeating: 32, count: 262_145))).isReady)
    }

    @MainActor
    func testGeocoderSearchUsesStatusAndKeepsDistinctMappedObjects() async throws {
        let origin = try PassengerOrigin("https://passenger.invalid")
        let version = String(repeating: "a", count: 64)
        let manifest = SpectorMapRelease.Manifest(schema_version: 1, graph_sha256: version, gazetteer_sha256: version,
            bounds: [46.6, 24.6, 46.8, 24.8], min_zoom: 6, max_zoom: 16, source: .init(attribution: "Synthetic"))
        let release = SpectorMapRelease(version: version, manifest: manifest, tilejson: origin.endpoint("/tilejson"),
            style_ar: origin.endpoint("/ar"), style_en: origin.endpoint("/en"), labels_available: false)

        func hit(_ id: String, lat: Double = 24.7, distance: Double = 0) -> [String: Any] {
            ["id": id, "label": id, "coordinate": ["lat": lat, "lon": 46.67], "address_verified": false, "distance_m": distance]
        }
        func parse(_ hits: [[String: Any]], status: String = "ok", ambiguous: Bool = false,
                   truncated: Bool = false, graph: String? = nil) throws -> PassengerSearchResult {
            let data = try JSONSerialization.data(withJSONObject: ["status": status, "ambiguous": ambiguous,
                "shortlist_truncated": truncated, "graph_sha256": graph ?? version,
                "gazetteer_sha256": version, "hits": hits])
            let payload = try JSONDecoder().decode(MobileMapService.SearchResult.self, from: data)
            return try MobileMapService.checkedSearch(payload, release: release)
        }
        let result = try parse([hit("node:1"), hit("way:2"), hit("node:1"),
                                hit("node:3", lat: 25), hit("node:4", distance: -1), hit("")],
                               ambiguous: true, truncated: true)
        XCTAssertEqual(result.places.compactMap(\.sourceID), ["node:1", "way:2"])
        XCTAssertEqual(result.places.first?.point, result.places.last?.point)
        XCTAssertEqual(result.noticeKeys, ["address.ambiguousMatches", "address.incompleteMatches"])
        XCTAssertTrue(result.places.allSatisfy { $0.addressVerified == false && $0.sourceGazetteer == version })
        let unavailable = try parse([], status: "official_short_address_unavailable")
        XCTAssertEqual(unavailable.noticeKeys, ["address.shortAddressUnavailable"])
        XCTAssertTrue(unavailable.places.isEmpty)
        XCTAssertThrowsError(try parse([hit("node:1")], status: "official_short_address_unavailable"))
        XCTAssertThrowsError(try parse([], status: "unknown_future_status"))
        XCTAssertThrowsError(try parse([hit("node:1")], graph: String(repeating: "b", count: 64)))
        XCTAssertTrue(try parse([]).noticeKeys.isEmpty)
        XCTAssertTrue(PassengerSearchResult(places: [], metadata: nil).noticeKeys.isEmpty)
    }

    @MainActor
    func testExactPassengerFieldsUseRegionalGrammarAndNeverSendEmptyFilters() throws {
        let origin = try PassengerOrigin("https://passenger.invalid")
        let version = String(repeating: "a", count: 64)
        let policy = Data(#"{"region_id":"uz-tashkent","locales":["uz-Latn","ru","en"],"country_iso":"UZ"}"#.utf8)
        var manifest = SpectorMapRelease.Manifest(schema_version: 2, graph_sha256: version, gazetteer_sha256: version,
            bounds: [69.1, 41.1, 69.6, 41.5], min_zoom: 6, max_zoom: 16, source: .init(attribution: "Fixture"))
        manifest.region_policy = try JSONDecoder().decode(SpectorMapRelease.Manifest.Region.self, from: policy)
        let release = SpectorMapRelease(version: version, manifest: manifest, tilejson: origin.endpoint("/tiles"),
            style_ar: origin.endpoint("/ar"), style_en: origin.endpoint("/en"), labels_available: false)
        let body = try MobileMapService.SearchBody.exact(.init(street: "  Tuzel 1 mavzesi ", buildingNumber: "٣٧a"),
                                                         near: release.center, language: "ru", release: release)
        let data = try JSONEncoder().encode(body)
        let json = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
        XCTAssertEqual(json["structured_address"] as? [String: String], ["street": "Tuzel 1 mavzesi", "building_number": "٣٧a"])
        XCTAssertEqual(json["query"] as? String, "")
        XCTAssertEqual(json["language"] as? String, "ru")
        XCTAssertEqual(json["fuzzy"] as? Bool, false)
        XCTAssertThrowsError(try MobileMapService.SearchBody.exact(.init(buildingNumber: "37/1"),
                                                                   near: release.center, language: "ru", release: release))
        XCTAssertThrowsError(try MobileMapService.SearchBody.exact(.init(), near: release.center, language: "en", release: release))
    }

    func testAddressPresentationDoesNotRepeatAnAddressLabelOrHideMissingFields() throws {
        let data = Data(#"{"city":"Tashkent","street":"Fidoiylar","building_number":"29","full":"  "}"#.utf8)
        let address = try JSONDecoder().decode(MobileMapService.SearchResult.Hit.Address.self, from: data)
        XCTAssertTrue(address.detail(label: "29, Fidoiylar, Tashkent", language: "ru").isEmpty)
        let subtitle = address.detail(label: "Cafe", language: "ru")
        XCTAssertTrue(subtitle.hasPrefix("\u{2068}Tashkent\u{2069}"))
        XCTAssertTrue(subtitle.hasSuffix("\u{2068}29\u{2069}"))
        XCTAssertTrue(address.matches(.init(street: "Fidoiylar", buildingNumber: "۲۹")))
        XCTAssertFalse(address.matches(.init(street: "Fidoiylar", buildingNumber: "29A")))
        XCTAssertFalse(address.matches(.init(district: "Missing District", buildingNumber: "29")))
    }

    func testSessionCodeAndClassMapping() {
        XCTAssertTrue(PassengerConnection.validCode(String(repeating: "a", count: 64)))
        XCTAssertFalse(PassengerConnection.validCode(String(repeating: "z", count: 64)))
        XCTAssertFalse(PassengerConnection.validCode("operator-key"))
        XCTAssertEqual(FareClass(serverClass: "economy"), .standard)
        XCTAssertEqual(FareClass(serverClass: "xl"), .xl)
        XCTAssertEqual(FareClass(serverClass: "premium"), .premium)
        XCTAssertNil(FareClass.electric.serverCode)
    }
    func testQuoteAndRecoveryDoNotFabricateDriverOrETA() throws {
        let dto = try response(state: "requested", revision: 1)
        let ride = try dto.ride(request: nil)
        XCTAssertEqual(ride.id, tripID)
        XCTAssertEqual(ride.request.idempotencyKey, bookingID)
        XCTAssertEqual(ride.request.quote.total.minorUnits, 1805)
        XCTAssertEqual(ride.request.quote.pickupMinutes, 0)
        XCTAssertEqual(ride.phase, .searching)
        XCTAssertNil(ride.assignment)
        XCTAssertNil(ride.telemetry)
        XCTAssertNil(ride.estimatedArrival(demo: false, duration: 20))
        XCTAssertThrowsError(try response(state: "requested", revision: 1, serviceClass: "unknown").ride(request: nil))
        XCTAssertThrowsError(try response(state: "requested", revision: 1, currency: "USD").ride(request: nil))
    }
    func testServerRevisionAndIdempotentPayload() throws {
        let assigned = try response(state: "assigned", revision: 2).ride(request: nil)
        let accepted = try response(state: "accepted", revision: 3).ride(request: assigned.request)
        XCTAssertEqual(accepted.request, assigned.request)
        XCTAssertEqual(accepted.phase, .assigned)
        XCTAssertTrue(assigned.accepts(accepted))
        XCTAssertFalse(accepted.accepts(assigned))
        let released = try response(state: "requested", revision: 4).ride(request: accepted.request)
        XCTAssertTrue(accepted.accepts(released))
        let cancelled = try response(state: "cancelled", revision: 5).ride(request: released.request)
        XCTAssertFalse(cancelled.accepts(released))
        XCTAssertThrowsError(try response(state: "unknown", revision: 6).ride(request: nil))
    }
    func testUnknownRemoteRideRecoversCanonicalCoordinates() throws {
        let ride = try response(state: "in_progress", revision: 4).ride(request: nil)
        XCTAssertEqual(ride.request.draft.pickup.point, .init(latitude: 24.7, longitude: 46.6705))
        XCTAssertEqual(ride.request.draft.destination?.point, .init(latitude: 24.7, longitude: 46.6718))
        XCTAssertEqual(ride.request.payment, .cash)
        XCTAssertTrue(ride.request.preferences.isEmpty)
    }
    func testJournalCannotClearANewerBooking() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let journal = PassengerBookingJournal(file: directory.appendingPathComponent("record.json"))
        let ride = try response(state: "completed", revision: 5).ride(request: nil)
        try journal.save(ride.request, rideID: ride.id)
        XCTAssertEqual(try journal.record()?.rideID, ride.id)
        XCTAssertFalse(try journal.clearIfMatches(rideID: UUID(), bookingID: ride.request.idempotencyKey))
        XCTAssertFalse(try journal.clearIfMatches(rideID: ride.id, bookingID: UUID()))
        XCTAssertEqual(try journal.load(), ride.request)
        XCTAssertTrue(try journal.clearIfMatches(rideID: ride.id, bookingID: ride.request.idempotencyKey))
        XCTAssertNil(try journal.record())
    }

    func testZeroRoadLegIsRestorableOnlyForAnAcceptedTrip() throws {
        let response = PassengerQuoteDTO(id: quoteID, service_class: "economy", total_halalas: 1000,
            currency: "SAR", expires_at_ms: 1, distance_m: 0, driving_seconds: 0)
        XCTAssertThrowsError(try response.fare())
        let accepted = try response.fare(accepted: true)
        XCTAssertEqual(accepted.total.minorUnits, 1000)
        XCTAssertNil(accepted.quotedRouteMetrics)
        let invalid = PassengerQuoteDTO(id: quoteID, service_class: "economy", total_halalas: 1000,
            currency: "SAR", expires_at_ms: 1, distance_m: 61, driving_seconds: 0)
        XCTAssertThrowsError(try invalid.fare(accepted: true))
    }

    func testBoundedQuoteAndMixedRevisionReject() throws {
        let bad = PassengerQuoteDTO(id: quoteID, service_class: "comfort", total_halalas: 100, currency: "SAR",
                                    expires_at_ms: 1, distance_m: 150, driving_seconds: 604801)
        XCTAssertThrowsError(try bad.fare())
        let remote = try response(state: "assigned", revision: 2).ride(request: nil)
        var local = remote; local.serverRevision = nil
        XCTAssertFalse(remote.accepts(local))
        XCTAssertFalse(local.accepts(remote))
    }
}

extension PassengerContractTests {
    func testPremiumRecoveryAndSandboxIsolation() throws {
        let ride = try response(state: "assigned", revision: 4, serviceClass: "premium").ride(request: nil)
        XCTAssertEqual(ride.request.quote.fare, .premium)
        XCTAssertFalse(FareClass.demoFares.contains(.premium))
        let job = PassengerRun(run_id: UUID(), runtime_mode: "sandbox", scenario_sha256: "test",
            scenario_name: "Example", status: "running", total_requests: 1000, processed_requests: 10,
            cancellation_requested: false, report: nil, error_code: nil)
        XCTAssertNoThrow(try job.checked(id: job.id))
        XCTAssertThrowsError(try job.checked(id: UUID()))
    }
}

extension PassengerContractTests {
    /// Exercise the real service and file journal. No socket, credential,
    /// dispatch command or shared application storage is used.
    private struct TestTransport: PassengerRideTransport {
        let receive: @Sendable (String, String) async throws -> Data
        func get<T: Decodable>(_ path: String) async throws -> T {
            try JSONDecoder().decode(T.self, from: try await receive("GET", path))
        }
        func post<T: Decodable, B: Encodable>(_ path: String, _ value: B) async throws -> T {
            try JSONDecoder().decode(T.self, from: try await receive("POST", path))
        }
    }

    private func isolatedJournal() -> PassengerBookingJournal {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        addTeardownBlock { try? FileManager.default.removeItem(at: folder) }
        return PassengerBookingJournal(file: folder.appendingPathComponent("record.json"))
    }

    private func service(_ journal: PassengerBookingJournal, active: Data,
                         policy: String? = "no_applicable_operator_zone", differentGraph: Bool = false,
                         directed: Bool = false,
                         handle: @escaping @Sendable (String, String) async throws -> Data = { method, path in
                             XCTFail("Unexpected request \(method) \(path)")
                             throw RideError.serviceUnavailable
                         }) throws -> MobileRideService {
        let origin = try PassengerOrigin("https://passenger.invalid")
        let version = String(repeating: "a", count: 64)
        let manifest = SpectorMapRelease.Manifest(schema_version: 1, graph_sha256: version, gazetteer_sha256: version,
            bounds: [46.6, 24.6, 46.8, 24.8], min_zoom: 6, max_zoom: 16, source: .init(attribution: "Synthetic"))
        let release = SpectorMapRelease(version: version, manifest: manifest, tilejson: origin.endpoint("/tilejson"),
            style_ar: origin.endpoint("/ar"), style_en: origin.endpoint("/en"), labels_available: true)
        let id = UUID()
        let connection = PassengerConnection(origin: origin, code: version, sessionID: id, expires: Date().addingTimeInterval(600),
            fares: [.comfort], driverSimulationEnabled: false, release: release)
        let session = try JSONSerialization.data(withJSONObject: [
            "mode": "sandbox", "api_version": 1, "session_id": id.uuidString,
            "maps06": directed ? PassengerConnection.directedVersion as Any : NSNull(),
            "expires_at_ms": Int64(connection.expires.timeIntervalSince1970 * 1000),
            "service_classes": ["comfort"], "driver_simulation_enabled": false,
            "map": ["version": version, "graph_sha256": version, "gazetteer_sha256": version]
        ] as [String: Any])
        let client = TestTransport { method, path in
            switch (method, path) {
            case ("GET", "/v1/mobile/session"): return session
            case ("GET", "/v1/mobile/bookings/active"): return active
            case ("POST", "/v1/mobile/pickup"):
                guard let policy else { throw RideError.serviceUnavailable }
                return try JSONSerialization.data(withJSONObject: [
                    "graph_sha256": differentGraph ? "other" : version,
                    "gazetteer_sha256": version, "policy_status": policy
                ])
            default: return try await handle(method, path)
            }
        }
        return MobileRideService(connection: connection, transport: client, journal: journal)
    }

    func testEmptyActiveAfterLostBookingPreservesJournalWithoutReplay() async throws {
        let journal = isolatedJournal()
        let request = try response(state: "requested", revision: 1).ride(request: nil).request
        let first = try service(journal, active: Data("null".utf8)) { method, path in
            XCTAssertEqual(method, "POST")
            XCTAssertEqual(path, "/v1/mobile/bookings")
            throw RideError.serviceUnavailable
        }
        do { _ = try await first.book(request); XCTFail("Lost response accepted") }
        catch RideError.serviceUnavailable {}
        let restarted = try service(journal, active: Data("null".utf8))
        let active = try await restarted.recoverActiveRide()
        let pending = try await restarted.hasPendingSubmission()
        XCTAssertNil(active)
        XCTAssertTrue(pending)
        XCTAssertEqual(try journal.load(), request)
        XCTAssertNil(try journal.record()?.rideID)
    }

    func testLegacyRecordUpgradesAndRejectsEarlierRevisionAfterRelaunch() async throws {
        let journal = isolatedJournal()
        let assigned = try response(state: "assigned", revision: 2).ride(request: nil)
        try journal.save(assigned.request, rideID: assigned.id)
        XCTAssertNil(try journal.record()?.checkpoint)
        let current = try service(journal, active: payload(state: "arrived", revision: 4))
        let observed = try await current.recoverActiveRide()
        XCTAssertEqual(observed?.phase, .arrived)
        XCTAssertEqual(try journal.record()?.checkpoint?.revision, 4)
        let restarted = try service(journal, active: payload(state: "assigned", revision: 2))
        do { _ = try await restarted.recoverActiveRide(); XCTFail("Revision went backwards") }
        catch RideError.invalidTransition {}
        XCTAssertEqual(try journal.record()?.checkpoint?.phase, .arrived)
    }

    func testKnownOrderSurvivesMissingStatusUntilTerminalAck() async throws {
        let journal = isolatedJournal()
        let assigned = try response(state: "assigned", revision: 2).ride(request: nil)
        try journal.save(assigned.request, rideID: assigned.id, checkpoint: RideCheckpoint(assigned))
        let expectedPath = "/v1/mobile/bookings/" + assigned.id.uuidString.lowercased()
        let unavailable = try service(journal, active: Data("null".utf8)) { method, path in
            XCTAssertEqual(method, "GET")
            XCTAssertEqual(path, expectedPath)
            throw RideError.noRide
        }
        do { _ = try await unavailable.recoverActiveRide(); XCTFail("404 cleared a known booking") }
        catch RideError.noRide {}
        XCTAssertEqual(try journal.record()?.rideID, assigned.id)
        let closed = try payload(state: "completed", revision: 6)
        let restarted = try service(journal, active: Data("null".utf8)) { method, path in
            XCTAssertEqual(method, "GET")
            XCTAssertEqual(path, expectedPath)
            return closed
        }
        let terminal = try await restarted.recoverActiveRide()
        XCTAssertEqual(terminal?.phase, .completed)
        XCTAssertEqual(try journal.record()?.checkpoint?.phase, .completed)
        try await restarted.acknowledgeTerminal(id: assigned.id, bookingID: assigned.request.idempotencyKey)
        XCTAssertNil(try journal.record())
    }

    func testEarlierGETCannotCommitAfterLostCancellationReply() async throws {
        let journal = isolatedJournal()
        let assigned = try payload(state: "assigned", revision: 2)
        let arrived = try payload(state: "arrived", revision: 4)
        let started = expectation(description: "Status request suspended")
        let gate = AsyncStream<Void>.makeStream()
        let expected = "/v1/mobile/bookings/" + tripID.uuidString.lowercased()
        let client = try service(journal, active: assigned) { method, path in
            if method == "POST" {
                XCTAssertEqual(path, expected + "/cancel")
                throw RideError.serviceUnavailable
            }
            XCTAssertEqual(path, expected)
            started.fulfill()
            for await _ in gate.stream { break }
            return arrived
        }
        let value = try await client.recoverActiveRide()
        let id = try XCTUnwrap(value?.id)
        let late = Task { try await client.status(id: id) }
        defer { gate.continuation.finish() }
        await fulfillment(of: [started], timeout: 3)
        do { _ = try await client.cancel(id: id, expectedRevision: 2); XCTFail("No cancellation acknowledgement") }
        catch RideError.serviceUnavailable {}
        gate.continuation.yield(())
        do { _ = try await late.value; XCTFail("Old GET committed") }
        catch is CancellationError {}
        XCTAssertEqual(try journal.record()?.checkpoint?.revision, 2)
    }

    func testStaleCancellationAndAcknowledgedReplayIssueNoPOST() async throws {
        let journal = isolatedJournal()
        let client = try service(journal, active: payload(state: "assigned", revision: 5))
        let state = try await client.recoverActiveRide()
        let ride = try XCTUnwrap(state)
        do { _ = try await client.cancel(id: ride.id, expectedRevision: 2); XCTFail("Stale intent accepted") }
        catch RideError.conflict {}
        let existing = try await client.book(ride.request)
        XCTAssertEqual(existing, ride)
    }
}

extension PassengerContractTests {
    func testV1PairingRejectsFilteredOrDuplicateClasses() throws {
        let digest = String(repeating: "a", count: 64)
        let manifest = SpectorMapRelease.Manifest(schema_version: 1, graph_sha256: digest, gazetteer_sha256: digest,
            bounds: [46,24,47,25], min_zoom: 0, max_zoom: 16, source: .init(attribution: "Fixture"))
        let origin = try PassengerOrigin("https://passenger.invalid")
        let release = SpectorMapRelease(version: digest, manifest: manifest, tilejson: origin.endpoint("/tilejson"),
            style_ar: origin.endpoint("/ar"), style_en: origin.endpoint("/en"), labels_available: false)
        func validate(_ classes: [String], id: UUID = UUID(), simulation: Bool = true, runs: Bool = true,
                      expiration: Int64 = 4102444800000) throws {
            let session = PassengerSession(mode: "sandbox", api_version: 1, session_id: id,
                expires_at_ms: expiration, service_classes: classes, driver_simulation_enabled: simulation,
                context_enabled: true, sandbox_enabled: runs,
                map: .init(version: digest, graph_sha256: digest, gazetteer_sha256: digest))
            try session.validate(release: release)
        }
        try validate(["comfort", "economy", "business", "xl"])
        try validate(["comfort"], simulation: false, runs: false)
        for classes in [[], ["comfort","comfort"], ["economy","other"], ["premium"], ["xl","premium"],
                        ["economy","comfort","business","xl","premium"]] {
            XCTAssertThrowsError(try validate(classes))
        }
        XCTAssertThrowsError(try validate(["xl"], simulation: false))
        let invalid = try XCTUnwrap(UUID(uuidString: "00000000-0000-0000-0000-000000000000"))
        XCTAssertThrowsError(try validate(["economy"], id: invalid))
        XCTAssertThrowsError(try validate(["economy"], expiration: 1)) {
            XCTAssertEqual($0 as? RideError, .unauthorized)
        }
    }

    func testPassengerHTTPDistinguishesAuthenticationPolicyAndMissingRoutes() {
        let booking = "/v1/mobile/bookings"
        let order = booking + "/" + tripID.uuidString.lowercased()
        func expect(_ code: Int, _ path: String, _ expected: RideError, _ body: String = "") {
            XCTAssertThrowsError(try PassengerHTTP.validateResponse(status: code, path: path, data: Data(body.utf8))) {
                XCTAssertEqual($0 as? RideError, expected)
            }
        }
        expect(401, "/v1/mobile/session", .unauthorized)
        expect(403, "/v1/mobile/session", .serviceUnavailable, #"{"code":"tariff_approval_required"}"#)
        expect(403, order + "/advance", .serviceUnavailable, #"{"code":"forbidden"}"#)
        expect(403, "/v1/mobile/quotes", .serviceUnavailable, "<html>Access denied</html>")
        expect(404, booking + "/active", .serviceUnavailable)
        expect(404, order, .noRide)
        expect(404, "/v1/mobile/session", .serviceUnavailable)
        expect(404, "/v1/mobile/sandbox/runs/" + tripID.uuidString, .serviceUnavailable)
        expect(409, booking, .expiredQuote, #"{"code":"fare_expired"}"#)
        expect(409, order + "/cancel", .conflict, #"{"code":"fare_expired"}"#)
        expect(530, "/v1/mobile/session", .serviceUnavailable)
        expect(302, "/v1/mobile/session", .serviceUnavailable)
    }

    func testTerminalInActiveResponseCannotClearOrReplaceJournal() async throws {
        let journal = isolatedJournal()
        let assigned = try response(state: "assigned", revision: 2).ride(request: nil)
        try journal.save(assigned.request, rideID: assigned.id, checkpoint: RideCheckpoint(assigned))
        let client = try service(journal, active: payload(state: "completed", revision: 6))
        do {
            _ = try await client.recoverActiveRide()
            XCTFail("Terminal state in active response")
        } catch RideError.invalidTransition {}
        XCTAssertEqual(try journal.record()?.checkpoint?.revision, 2)
        XCTAssertEqual(try journal.record()?.rideID, assigned.id)
    }

    func testDigestOfEmptyDataAndStablePairingScope() throws {
        XCTAssertEqual(PassengerDigest.hex(Data()), "e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855")
        let origin = try PassengerOrigin("https://passenger.invalid")
        let version = String(repeating: "a", count: 64)
        let manifest = SpectorMapRelease.Manifest(schema_version: 1, graph_sha256: version, gazetteer_sha256: version,
            bounds: [46,24,47,25], min_zoom: 0, max_zoom: 16, source: .init(attribution: "Fixture"))
        let release = SpectorMapRelease(version: version, manifest: manifest, tilejson: origin.endpoint("/tilejson"),
            style_ar: origin.endpoint("/ar"), style_en: origin.endpoint("/en"), labels_available: false)
        func scope(_ site: PassengerOrigin, _ id: UUID, _ secret: String) -> String {
            PassengerConnection(origin: site, code: secret, sessionID: id, expires: .distantFuture,
                fares: [.comfort], driverSimulationEnabled: false, release: release).localScope
        }
        let original = scope(origin, tripID, version)
        XCTAssertEqual(original, scope(origin, tripID, String(repeating: "b", count: 64)))
        XCTAssertNotEqual(original, scope(origin, quoteID, version))
        XCTAssertNotEqual(original, scope(try PassengerOrigin("https://other.invalid"), tripID, version))
        XCTAssertEqual(original, PassengerDigest.hex(Data(("https://passenger.invalid|" + tripID.uuidString).utf8)))
    }
}

extension PassengerContractTests {
    func testUnavailableDemandForecastPreservesLiveSupplyAndAirportQueue() throws {
        let stamp: Int64 = 1790000000000
        let now = Date(timeIntervalSince1970: Double(stamp) / 1000)
        func response(_ forecast: Any, slots: Int, count: Int = 2) throws -> PassengerContext {
            let body: [String: Any] = [
                "evaluated_at_ms": stamp, "nearby_available": 1, "count_capped": false, "radius_m": 3000,
                "demand": ["current_requests": count, "expected_requests_milli": forecast, "comparable_slots": slots],
                "facilities": [["kind": "airport_queue", "label": "Synthetic", "waiting": 1]]
            ]
            return try JSONDecoder().decode(PassengerContext.self, from: JSONSerialization.data(withJSONObject: body))
        }
        let fresh = try response(NSNull(), slots: 0)
        XCTAssertTrue(fresh.current(at: now))
        XCTAssertEqual(fresh.nearby_available, 1)
        XCTAssertEqual(fresh.facilities.first?.waiting, 1)
        XCTAssertEqual(fresh.demand?.current_requests, 2)
        XCTAssertNil(fresh.demand?.expected_requests_milli)
        XCTAssertFalse(fresh.current(at: now.addingTimeInterval(30)))
        let zero = try response(0, slots: 4)
        XCTAssertTrue(zero.current(at: now))
        XCTAssertEqual(zero.demand?.expected_requests_milli, 0)
        XCTAssertTrue(try response(20_000_000, slots: 3, count: 20_000).current(at: now))
        XCTAssertFalse(try response(20_000_001, slots: 3).current(at: now))
        XCTAssertFalse(try response(-1, slots: 4).current(at: now))
        XCTAssertFalse(try response(NSNull(), slots: -1).current(at: now))
        XCTAssertFalse(try response(0, slots: 5).current(at: now))
        XCTAssertFalse(try response(0, slots: 4, count: -1).current(at: now))
        XCTAssertThrowsError(try response("0", slots: 4))
    }
}

extension PassengerContractTests {
    func testPickupRecheckedBeforeBookingOrJournalWrite() async throws {
        let request = try response(state: "requested", revision: 1).ride(request: nil).request
        let cases: [(String?, Bool, PickupSubmissionFailure)] = [
            ("sandbox_staging_not_passenger_pickup", false, .staging),
            ("ambiguous_sandbox_airport_policy", false, .restricted),
            ("unknown_zone", false, .restricted),
            ("no_applicable_operator_zone", true, .unavailable),
            (nil, false, .unavailable)
        ]
        for (policy, other, expected) in cases {
            let journal = isolatedJournal()
            let client = try service(journal, active: Data("null".utf8), policy: policy, differentGraph: other)
            do { _ = try await client.book(request); XCTFail("Invalid pickup accepted") }
            catch let error as PickupSubmissionFailure { XCTAssertEqual(error, expected) }
            XCTAssertNil(try journal.record())
        }
    }

    func testNewStagingRestrictionDoesNotEraseEarlierUnconfirmedSubmission() async throws {
        let journal = isolatedJournal()
        let request = try response(state: "requested", revision: 1).ride(request: nil).request
        try journal.save(request)
        let client = try service(journal, active: Data("null".utf8), policy: "sandbox_staging_not_passenger_pickup")
        do { _ = try await client.book(request); XCTFail("Unexpected booking") }
        catch RideError.conflict {}
        XCTAssertEqual(try journal.load(), request)
        let pending = try await client.hasPendingSubmission()
        XCTAssertTrue(pending)
    }
}

extension PassengerContractTests {
    func testDirectedFrameBindsOrderRevisionLegGraphPlanAndExpiry() throws {
        let graph = String(repeating: "a", count: 64)
        let plan = String(repeating: "b", count: 64)
        let origin = try PassengerOrigin("https://passenger.invalid")
        let release = SpectorMapRelease(version: graph, manifest: .init(schema_version: 1, graph_sha256: graph,
            gazetteer_sha256: graph, bounds: [46,24,47,25], min_zoom: 0, max_zoom: 16,
            source: .init(attribution: "Fixture")), tilejson: origin.endpoint("/tilejson"), style_ar: origin.endpoint("/ar"),
            style_en: origin.endpoint("/en"), labels_available: false)
        var dto = try XCTUnwrap(JSONSerialization.jsonObject(with: payload(state: "assigned", revision: 2)) as? [String: Any])
        var q = try XCTUnwrap(dto["quote"] as? [String: Any])
        q["plan_id"] = plan
        dto["quote"] = q
        let ride = try JSONDecoder().decode(PassengerRideDTO.self, from: JSONSerialization.data(withJSONObject: dto)).ride(request: nil)
        let mark = PassengerFrame.Coordinate(lat: 24.7, lon: 46.6703)
        let stamp: Int64 = 1790000003000
        let now = Date(timeIntervalSince1970: Double(stamp) / 1000 + 1)
        let frame = PassengerFrame(observed: .init(coordinate: mark, accuracy_m: 3, recorded_at_ms: stamp,
            valid_until_ms: stamp + 30_000), matching: "acquired",
            arrival: .init(estimated_arrival_at_ms: stamp + 40_000, valid_until_ms: stamp + 10_000), playback: nil)
        func check(id: UUID? = nil, revision: Int = 2, leg: String = "pickup", sha: String? = nil, route: String? = nil,
                   previous: String? = nil, wrongEnd: Bool = false, at: Date? = nil) throws {
            let end = wrongEnd ? try XCTUnwrap(ride.request.draft.destination).point : ride.request.draft.pickup.point
            let view = PassengerLeg(trip_id: id ?? tripID, trip_revision: revision, plan_id: route ?? plan,
                graph_sha256: sha ?? graph, leg: leg, position_id: String(repeating: "d", count: 64),
                previous_position_id: previous, frame: frame, geometry: [.init(mark.point), .init(end)])
            _ = try view.checked(for: ride, release: release, previous: nil, now: at ?? now)
        }
        try check()
        XCTAssertThrowsError(try check(id: UUID()))
        XCTAssertThrowsError(try check(revision: 3))
        XCTAssertThrowsError(try check(leg: "on_trip"))
        XCTAssertThrowsError(try check(sha: plan))
        XCTAssertThrowsError(try check(route: graph))
        XCTAssertThrowsError(try check(previous: graph))
        XCTAssertThrowsError(try check(wrongEnd: true))
        XCTAssertThrowsError(try check(at: frame.validUntil))
        XCTAssertNil(frame.arrival(at: now.addingTimeInterval(10)))
        XCTAssertNotNil(try frame.validated(now: now.addingTimeInterval(10), contains: release.contains))
    }

    func testDirectedQuotesRequireSamePlanEvenWithIdenticalDurations() throws {
        var a = try response(state: "requested", revision: 1).quote.fare()
        a.planID = String(repeating: "b", count: 64)
        var b = FareQuote(id: UUID(), fare: .standard, total: a.total, pickupMinutes: 0, expiresAt: a.expiresAt,
                          serverDistanceMeters: a.serverDistanceMeters, serverDrivingSeconds: a.serverDrivingSeconds)
        XCTAssertThrowsError(try JourneyEstimate.validate([a,b], supported: [.comfort,.standard]))
        b.planID = String(repeating: "c", count: 64)
        XCTAssertThrowsError(try JourneyEstimate.validate([a,b], supported: [.comfort,.standard]))
        b.planID = a.planID
        try JourneyEstimate.validate([a,b], supported: [.comfort,.standard])
        var bad = try response(state: "requested", revision: 1).quote
        bad.plan_id = "truncated"
        XCTAssertThrowsError(try bad.fare())
    }
}

extension PassengerContractTests {
    private actor ConflictTransport {
        var count = 0
        func read(_ content: Data) throws -> Data {
            count += 1
            guard count == 2 else { throw RideError.conflict }
            return content
        }
    }

    func testOldPairingNegotiatesDirectedLegAndRetriesOnlyOneConflictingRead() async throws {
        let graph = String(repeating: "a", count: 64)
        let plan = String(repeating: "b", count: 64)
        var dto = try XCTUnwrap(JSONSerialization.jsonObject(with: payload(state: "assigned", revision: 2)) as? [String: Any])
        var quote = try XCTUnwrap(dto["quote"] as? [String: Any])
        quote["plan_id"] = plan
        dto["quote"] = quote
        let now = Int64(Date().timeIntervalSince1970 * 1000)
        dto["created_at_ms"] = now - 5_000
        dto["updated_at_ms"] = now - 2_000
        let event: [String: Any] = [
            "trip_id": tripID.uuidString, "trip_revision": 2, "plan_id": plan,
            "graph_sha256": graph, "leg": "pickup", "position_id": String(repeating: "d", count: 64),
            "geometry": [],
            "frame": ["matching": "acquired", "observed": [
                "coordinate": ["lat": 24.7, "lon": 46.6703], "accuracy_m": 3,
                "recorded_at_ms": now - 100, "valid_until_ms": now + 20_000
            ]] as [String: Any]
        ]
        let frame = try JSONSerialization.data(withJSONObject: event)
        let gate = ConflictTransport()
        let expectedPath = "/v1/mobile/bookings/" + tripID.uuidString.lowercased() + "/frame"
        let api = try service(isolatedJournal(), active: JSONSerialization.data(withJSONObject: dto), directed: true) { verb, path in
            XCTAssertEqual(verb, "POST")
            XCTAssertEqual(path, expectedPath)
            return try await gate.read(frame)
        }
        let restored = try await api.recoverActiveRide()
        let active = try XCTUnwrap(restored)
        let leg = try await api.leg(for: active, previous: nil)
        XCTAssertTrue(leg.matches(active))
        XCTAssertNil(leg.frame.playback)
        let first = await gate.count
        XCTAssertEqual(first, 2)
        do {
            _ = try await api.leg(for: active, previous: leg)
            XCTFail("A persistent conflict must stop the retry")
        } catch RideError.conflict {}
        let total = await gate.count
        XCTAssertEqual(total, 4)
    }
}
