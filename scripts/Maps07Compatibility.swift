import Foundation

// Replay actual Maps 07 responses against the app. There is no URL session,
// pairing, real booking, payment, keychain access or customer data in this test.
private enum Invalid: Error { case capture(String) }
private func require(_ condition: Bool, _ context: String) throws {
    guard condition else { throw Invalid.capture(context) }
}
private let scratch = URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true)
private func read<T: Decodable>(_ file: String, _: T.Type = T.self) throws -> T {
    try JSONDecoder().decode(T.self, from: Data(contentsOf: scratch.appendingPathComponent(file + ".json")))
}
private struct Wire: Decodable, Equatable {
    let pickup, dropoff: PassengerPoint
    let pickup_stop, dropoff_stop: DirectedStop.Wire?
}
private struct Result {
    let wire: Wire
    let draft: TripDraft
    let route: RouteSummary
    let quote: FareQuote
}
private struct FrameCapture: Decodable {
    let now_ms: Int64
    let ride: PassengerRideDTO
    let previous: PassengerLeg?
    let frame: PassengerLeg
}

@MainActor
private final class CapturedStop: DirectedPinService {
    let request: DirectedStop.Request
    let reply: DirectedEndpointResponse
    let release: SpectorMapRelease
    var reads = 0
    var secondReply: DirectedEndpointResponse?
    var approach: PassengerApproach?
    init(_ name: String, _ release: SpectorMapRelease) throws {
        request = try read(name + ".request")
        reply = try read(name)
        self.release = release
    }
    func reverse(_ point: GeoPoint, language: String) async throws -> RidePlace {
        RidePlace(name: request.role, point: point)
    }
    func pickupOptions(_ point: GeoPoint, siteID: String?) async throws -> PickupOptions {
        throw Invalid.capture("Unexpected downgrade")
    }
    func directedOptions(_ request: DirectedStop.Request) async throws -> PickupOptions {
        reads += 1
        try require(request == self.request, "Changed endpoint request")
        let result = try (reads == 2 ? secondReply ?? reply : reply).options(for: request, release: release)
        return result
    }
    func pick(_ name: String, count: Int, eligible: Int, selection: DirectedStop.Wire?) async throws -> RidePlace? {
        let picker = PinSelection(pickup: request.role == "pickup", gazetteer: release.manifest.gazetteer_sha256,
            source: nil, directed: true, graph: release.manifest.graph_sha256, covers: release.contains)
        let pin = request.coordinate.point
        picker.settle(at: pin, language: "ar", accuracy: request.horizontal_accuracy_m)
        guard let work = picker.request else { throw Invalid.capture(name + " bounds") }
        await picker.resolve(work, service: self, debounce: .zero)
        let choices = picker.choices
        try require(reads == 1 && choices.count == count && !picker.optionsFailed && !picker.canConfirm,
                    name + " directed pin")
        let valid = choices.filter { $0.directedStop?.confirmable == true }
        try require(valid.count == eligible, name + " selection count")
        for candidate in choices where candidate.directedStop?.confirmable != true {
            picker.togglePreview(candidate, requestID: work.id)
            try require(picker.preview == nil && picker.review == nil, name + " accepted unsupported curb")
        }
        if name == "opposite-pickup" {
            try require(choices.contains { $0.directedStop?.warningKey == "pin.wrongSide" }, "wrong side warning")
        }
        guard let selection else { return nil }
        guard let choice = valid.first(where: { $0.directedStop?.wire == selection }) else {
            throw Invalid.capture(name + " selection ID")
        }
        picker.togglePreview(choice, requestID: work.id)
        guard let preview = picker.preview else { throw Invalid.capture(name + " preview") }
        try require(picker.approach == nil, "Unconfirmed approach visible")
        await picker.checkPreview(preview, service: self)
        approach = picker.approach
        guard let review = picker.review, reads == 2,
              picker.confirmReview(review, language: "ru", isSettled: { _ in true }) == nil,
              let stop = picker.confirmReview(review, language: "ar", isSettled: { $0 == pin }),
              stop.directedStop?.wire == selection, stop.passengerPin.point == pin,
              picker.confirmReview(review, language: "ar", isSettled: { _ in true }) == nil else {
            throw Invalid.capture(name + " review")
        }
        try require(picker.approach == nil, "Stale approach after confirmation")
        return stop
    }
}

// Enforce the last check at the car's coordinate. Stop at the local dispatch
// boundary with a deterministic error even when the operator policy permits it.
private actor PolicyTransport: PassengerRideTransport {
    struct Pin: Decodable, Equatable { let coordinate: PassengerPoint }
    let name: String
    private(set) var sequence: [String] = []
    init(_ name: String) { self.name = name }
    func get<T: Decodable>(_ path: String) async throws -> T { throw Invalid.capture("Unexpected GET") }
    func post<T: Decodable, B: Encodable>(_ path: String, _ body: B) async throws -> T {
        sequence.append(path)
        if path == "/v1/mobile/pickup" {
            let actual = try JSONDecoder().decode(Pin.self, from: JSONEncoder().encode(body))
            try require(actual == read(name + ".request", Pin.self), name + " wrong pickup coordinate")
            return try read(name)
        }
        guard path == "/v1/mobile/bookings" else { throw Invalid.capture("Unexpected POST") }
        throw RideError.expiredQuote
    }
}

@main @MainActor
private enum Maps07Compatibility {
    struct Coverage: Decodable {
        struct Area: Decodable { let with_any_selection, without_selection, at_least_two: Int }
        let entry_count, radius_m: Int
        let graph_sha256, access_sha256: String
        let pickup, dropoff: Area
    }
    static func session(_ directed: Bool) throws -> PassengerConnection {
        struct Atlas: Decodable {
            struct Region: Decodable {
                let id, archive_sha256: String
                let graph_sha256: String?
                let bounds: [Double]
            }
            let regions: [Region]
        }
        let atlas = try JSONDecoder().decode(Atlas.self, from: Data(contentsOf:
            URL(fileURLWithPath: "Spector/Resources/SpectorAtlas/atlas.json")))
        guard let r = atlas.regions.first(where: { $0.id == "sa-riyadh-ruh" }),
              let graph = r.graph_sha256 else { throw Invalid.capture("Missing Saudi atlas") }
        let origin = try PassengerOrigin("https://replay.invalid")
        let directory = "/maps/" + r.archive_sha256 + "/"
        let release = SpectorMapRelease(version: r.archive_sha256, manifest: .init(schema_version: 1, graph_sha256: graph,
            gazetteer_sha256: "ed1ed464877274aa25361f465b8a64dc6d3785a15f589fd3463812d388b7e77d", bounds: r.bounds,
            min_zoom: 0, max_zoom: 16, source: .init(attribution: "OpenStreetMap contributors")),
            tilejson: origin.endpoint(directory + "tilejson.json"), style_ar: origin.endpoint(directory + "style-ar.json"),
            style_en: origin.endpoint(directory + "style-en.json"), labels_available: false)
        let label = directed ? "session" : "legacy-session"
        var value: PassengerSession = try read(label)
        if value.expires <= Date() {
            do { try value.validate(release: release); throw Invalid.capture("Expired session accepted") }
            catch RideError.unauthorized {}
            // Exercise the rest of the app after expiry without changing any identity or map field.
            let file = try Data(contentsOf: scratch.appendingPathComponent(label + ".json"))
            guard var object = try JSONSerialization.jsonObject(with: file) as? [String: Any] else {
                throw Invalid.capture(label)
            }
            object["expires_at_ms"] = Int64(Date().addingTimeInterval(3600).timeIntervalSince1970 * 1000)
            value = try JSONDecoder().decode(PassengerSession.self, from: JSONSerialization.data(withJSONObject: object))
            print(label, "expired capture rejected, adjusting only its test clock")
        }
        try value.validate(release: release)
        let result = PassengerConnection(origin: origin, code: String(repeating: "0", count: 64), sessionID: value.session_id,
            expires: value.expires, fares: value.fares, driverSimulationEnabled: value.driver_simulation_enabled,
            release: release, maps06: value.maps06, accessHash: value.map?.access_sha256)
        try result.validate()
        try require(result.maps06Enabled == directed, label + " capability")
        return result
    }

    static func journey(_ prefix: String, points: Int, connection: PassengerConnection) async throws -> Result {
        let wire: Wire = try read(prefix + "route.request")
        let repeatWire: Wire = try read(prefix + "quotes.request")
        let directed = connection.maps06Enabled
        let release = connection.release
        let draft: TripDraft
        if directed {
            let back = prefix.hasPrefix("reverse")
            let side = back ? "reverse-" : ""
            guard let start = try await CapturedStop(side + "pickup", release).pick(side + "pickup", count: 12,
                        eligible: back ? 1 : 3, selection: wire.pickup_stop),
                  let end = try await CapturedStop(side + "dropoff", release).pick(side + "dropoff", count: 12,
                        eligible: back ? 3 : 1, selection: wire.dropoff_stop) else { throw Invalid.capture(prefix) }
            draft = TripDraft(pickup: start, destination: end)
        } else {
            draft = TripDraft(pickup: .init(name: "A", point: wire.pickup.point),
                              destination: .init(name: "B", point: wire.dropoff.point))
        }
        let request = try PassengerJourney(draft, release: release, directed: directed, accessHash: connection.accessHash)
        if directed {
            do {
                _ = try PassengerJourney(draft, release: release, directed: true, accessHash: String(repeating: "1", count: 64))
                throw Invalid.capture(prefix + " stale access scope")
            } catch RideError.invalidRoute {}
        }
        let encoded = try JSONDecoder().decode(Wire.self, from: JSONEncoder().encode(request))
        try require(encoded == wire && wire == repeatWire, prefix + " request mismatch")
        let response = try read(prefix + "route", MobileMapService.RouteResult.self)
        let route = try await MobileMapService.checkedRoute(response, draft: draft, release: release, directed: directed)
        try require(route.detourReview && route.coordinates.count == points && route.coordinates == response.geometry, prefix + " path")
        let quotes = try read(prefix + "quotes", [PassengerQuoteDTO].self).map { try $0.fare() }
        guard let quote = quotes.first else { throw Invalid.capture(prefix + " quote") }
        let batch = try await JourneyEstimate.fetch(id: UUID(), draft: draft, supported: connection.fares,
            isCurrent: { true }, route: { _ in route }, quotes: { _ in quotes },
            now: { quote.expiresAt.addingTimeInterval(-1) })
        try require(batch.route == route && batch.live(at: quote.expiresAt).isEmpty &&
                    batch.offers.first?.planID == route.planID, prefix + " offer")
        print(prefix + "route", points, "vertices", Int(route.durationSeconds), "seconds, quote reconciled")
        return Result(wire: wire, draft: draft, route: route, quote: quote)
    }

    static func approaches(_ a: Result, _ b: Result, _ access: String, _ release: SpectorMapRelease) async throws {
        let source = try String(contentsOf: scratch.appendingPathComponent("pickup.json"), encoding: .utf8)
        let original = try CapturedStop("pickup", release)
        let current = try original.reply.options(for: original.request, release: release, accessHash: access)
        guard let first = a.wire.pickup_stop, let second = b.wire.pickup_stop,
              let path = current.approaches[first.selection_id], let other = current.approaches[second.selection_id]
        else { throw Invalid.capture("Missing directed approaches") }
        try require(path.bearing == 156 && other.bearing == 336 && path.walk.count == 3 &&
                    other.walk.count == 3 && path.walk != other.walk &&
                    path.walk.first?.represents(first.request.coordinate.point) == true &&
                    path.walk.last?.represents(a.wire.pickup.point) == false,
                    "Bearing, mapped footpath or gap")
        let end = try CapturedStop("dropoff", release)
        _ = try await end.pick("dropoff", count: 12, eligible: 1, selection: a.wire.dropoff_stop)
        try require(end.approach?.bearing == 170 && end.approach?.walk.count == 2 &&
                    end.approach?.walk.last?.represents(end.request.coordinate.point) == true &&
                    end.approach?.walk.first?.represents(a.wire.dropoff.point) == false,
                    "Dropoff walk orientation or gap")
        do {
            _ = try original.reply.options(for: original.request, release: release, accessHash: String(repeating: "2", count: 64))
            throw Invalid.capture("Mismatched endpoint access accepted")
        } catch is RideError {}
        // Preserve all other JSON number spellings, including sub-metre coordinates.
        let tests: [(String, String, Int?, [GeoPoint])] = [
            (#""bearing_degrees":156"#, #""bearing_degrees":157"#, nil, path.walk),
            (#""bearing_degrees":156"#, #""bearing_degrees":360"#, nil, path.walk),
            (#""bearing_degrees":156"#, #""bearing_degrees":null"#, nil, path.walk),
            (#""geometry_complete":true"#, #""geometry_complete":false"#, 156, []),
            (#""geometry_point_count":3"#, #""geometry_point_count":2"#, 156, []),
            (#""geometry":[{"lat":"#, #""geometry":[null,{"lat":"#, 156, [])
        ]
        for (old, new, bearing, walk) in tests {
            guard let range = source.range(of: old) else { throw Invalid.capture("Capture changed: " + old) }
            let changed = source.replacingCharacters(in: range, with: new)
            let test = try CapturedStop("pickup", release)
            test.secondReply = try JSONDecoder().decode(DirectedEndpointResponse.self, from: Data(changed.utf8))
            _ = try await test.pick("pickup", count: 12, eligible: 3, selection: first)
            try require(test.approach?.bearing == bearing && test.approach?.walk == walk,
                        "Invalid optional approach accepted or affected other data: " + new)
        }
        print("PASS repeated bearings, oriented walking fragments, road gaps, six damaged or changed decorations, access mismatch")
    }

    static func compare(_ prefix: String, _ a: Result, _ b: Result, release: SpectorMapRelease) throws {
        // Cross-check the two independently validated journeys. The comparison
        // payload is only a test oracle, not an alternative booking authorization.
        struct Pair: Decodable { let current, alternative: Wire }
        struct Comparison: Decodable {
            struct Summary: Decodable {
                let distance_m: Double
                let driving_seconds, geometry_point_count: Int
                let road_detour_review: Bool
                let plan_id: String
                func matches(_ route: RouteSummary) -> Bool {
                    road_detour_review && distance_m == route.distanceMeters &&
                    Double(driving_seconds) == route.durationSeconds &&
                    geometry_point_count == route.coordinates.count && plan_id == route.planID
                }
            }
            let current, alternative: Summary
            let confirmation_required: Bool
            let distance_delta_m: Double
            let driving_delta_seconds: Int
            let graph_sha256, changed_role: String
        }
        let query: Pair = try read(prefix + "comparison.request")
        let result: Comparison = try read(prefix + "comparison")
        try require(query.current == a.wire && query.alternative == b.wire && result.current.matches(a.route)
            && result.alternative.matches(b.route) && result.graph_sha256 == release.manifest.graph_sha256
            && result.confirmation_required && result.changed_role == (prefix.isEmpty ? "pickup" : "dropoff")
            && a.quote.planID != b.quote.planID, prefix + " comparisons")
        let expected = prefix.isEmpty ? -27 : 27
        try require(abs(b.route.distanceMeters - a.route.distanceMeters - result.distance_delta_m) < 0.01
                    && result.driving_delta_seconds == expected &&
                    b.route.durationSeconds - a.route.durationSeconds == Double(expected), prefix + " deltas")
    }
    static func prebook(_ result: Result, connection: PassengerConnection) async throws {
        let quote = result.quote
        // Only this simulated preflight advances the quote deadline. No actual dispatcher is used.
        let local = FareQuote(id: quote.id, fare: quote.fare, total: quote.total, pickupMinutes: quote.pickupMinutes,
            expiresAt: Date().addingTimeInterval(600), serverDistanceMeters: quote.serverDistanceMeters,
            serverDrivingSeconds: quote.serverDrivingSeconds, planID: quote.planID)
        for zone in ["general", "limited", "staging"] {
            let mock = PolicyTransport("prebook-" + zone)
            let journal = PassengerBookingJournal(file: scratch.appendingPathComponent(zone + ".json"))
            let api = MobileRideService(connection: connection, transport: mock, journal: journal)
            let booking = BookingRequest(idempotencyKey: UUID(), draft: result.draft, quote: local,
                                         payment: .cash, preferences: [])
            do {
                _ = try await api.book(booking)
                throw Invalid.capture(zone + " unexpected booking")
            } catch PickupSubmissionFailure.staging where zone == "staging" {
                try require(await mock.sequence == ["/v1/mobile/pickup"], "Disallowed dispatch")
            } catch RideError.expiredQuote where zone != "staging" {
                try require(await mock.sequence == ["/v1/mobile/pickup", "/v1/mobile/bookings"], "Missing policy check")
            }
            try require(try journal.record() == nil, zone + " stale journal")
        }
    }
    static func frames(_ release: SpectorMapRelease) throws {
        var checkedTrip: PassengerLeg?
        for (name, count) in [("pickup", 105), ("on_trip", 177), ("history_unavailable", 0), ("interrupted", 0),
                              ("limited_accuracy", 0), ("traffic_generation", 0), ("traffic_read", 0)] {
            let packet: FrameCapture = try read("frames-" + name)
            let ride = try packet.ride.ride(request: nil)
            let now = Date(timeIntervalSince1970: Double(packet.now_ms) / 1_000)
            let prior: PassengerLeg?
            if name.hasPrefix("traffic_") {
                // Both error cases are two separate continuations of the
                // already verified in-trip update, not fresh acquisition.
                try require(checkedTrip != nil && checkedTrip == packet.previous, name + " unknown cursor")
                prior = checkedTrip
            } else {
                prior = try packet.previous?.checked(for: ride, release: release, previous: nil, now: now)
            }
            let leg = try packet.frame.checked(for: ride, release: release, previous: prior, now: now)
            if name == "on_trip" { checkedTrip = leg }
            try require(leg.geometry.count == count && packet.frame.geometry == leg.geometry &&
                        leg.frame.point == packet.frame.frame.point, name + " fix or path changed")
            try require((leg.frame.playback?.intervals.count ?? 0) == (count == 0 ? 0 : 2) &&
                        (leg.frame.arrival(at: now) != nil) == (count != 0), name + " invalid ETA or replay")
            do {
                _ = try packet.frame.checked(for: ride, release: release, previous: prior, now: leg.frame.validUntil)
                throw Invalid.capture(name + " expired frame accepted")
            } catch RideError.conflict {}
        }
        print("PASS seven frames • unbroken legs with 105/177 points • five fresh positions without line, ETA or playback")
    }

    // The Maps 08 captures include independent clocks. Drive the same
    // passenger ETA projection as the app, including the expiry boundary.
    static func eta08(_ release: SpectorMapRelease) throws {
        guard FileManager.default.fileExists(atPath: scratch.appendingPathComponent("eta-directed-expired.json").path)
        else { return }
        struct Packet: Decodable {
            let ride: PassengerRideDTO
            let now_ms: Int64
            let frame: PassengerLeg?
            let decision: PassengerETA?
        }
        let keys = ["static_baseline": "active.etaBaseline", "mixed": "active.etaPartial", "fleet_probes": "active.etaObserved"]
        var samples = ["pickup", "on_trip"].flatMap { leg in
            ["static_baseline", "mixed", "fleet_probes"].map { ("directed-" + leg + "-" + $0, $0) }
        }
        samples += [("directed-expired", ""), ("directed-resumed", "fleet_probes"),
                    ("legacy-pickup", "fleet_probes"), ("legacy-passenger", "mixed")]
        var prior: PassengerLeg?
        for (name, basis) in samples {
            let packet = try read("eta-" + name, Packet.self)
            let ride = try packet.ride.ride(request: nil)
            let now = PassengerFrame.date(packet.now_ms)
            let continuation = name == "directed-expired" || name == "directed-resumed"
            let leg = try packet.frame?.checked(for: ride, release: release, previous: continuation ? prior : nil, now: now)
            if let leg {
                let n = basis.isEmpty ? 0 : (name.contains("pickup") ? 105 : 177)
                try require(leg.geometry.count == n && leg.frame.point == packet.frame?.frame.point, name + " path")
                if name == "directed-resumed" {
                    try require(leg.frame.playback != nil && leg.previous_position_id == prior?.position_id, "resumed playback")
                }
                prior = leg
            }
            func forecast(_ time: Date) -> PassengerArrival? {
                PassengerArrival(ride: ride, leg: leg, decision: packet.decision, at: time, contains: release.contains)
            }
            if basis.isEmpty {
                try require(forecast(now) == nil && leg?.frame.arrival == nil && leg?.frame.playback == nil, "expired ETA")
                continue
            }
            guard let eta = forecast(now), let stamp = leg?.frame.arrival?.estimated_arrival_at_ms ?? packet.decision?.live_arrival_at_ms,
                  let until = leg?.frame.arrival?.valid_until_ms ?? packet.decision?.live_valid_until_ms else {
                throw Invalid.capture(name + " missing ETA")
            }
            try require(eta.basisKey == keys[basis] && eta.estimate == PassengerFrame.date(stamp) &&
                        eta.deadline == PassengerFrame.date(until) && forecast(eta.deadline) == nil, name + " basis or expiry")
        }
        print("PASS Maps 08 • 10 ETA captures, three bases on both directed legs, expiry, resumed motion and two legacy decisions")
    }

    static func run() async throws {
        let connection = try session(true)
        let release = connection.release
        let audit: Coverage = try read("coverage")
        try require(audit.entry_count == 525 && audit.radius_m == 200 && audit.graph_sha256 == release.manifest.graph_sha256,
                    "Maps sample identity")
        for area in [audit.pickup, audit.dropoff] {
            try require(area.with_any_selection == 22 && area.without_selection == 503 && area.at_least_two == 4,
                        "Changed Maps coverage. Review against the new release.")
        }
        print("Maps QA reference only • 22/525 have a candidate in 200m, 4 have multiple options")
        for (name, count, selectable) in [("center-pickup", 2, 0), ("center-dropoff", 2, 0),
                ("ruh-pickup", 1, 0), ("ruh-dropoff", 1, 0), ("limited-pickup", 12, 3),
                ("staging-pickup", 0, 0), ("overlap-pickup", 0, 0), ("opposite-pickup", 10, 0),
                ("uncertain-pickup", 12, 0)] {
            _ = try await CapturedStop(name, release).pick(name, count: count, eligible: selectable, selection: nil)
        }
        print("PASS both ends at Riyadh center and RUH T1 blocked • side, zone and accuracy constraints")
        let primary = try await journey("", points: 117, connection: connection)
        let alternative = try await journey("alternate-", points: 109, connection: connection)
        let reverse = try await journey("reverse-", points: 198, connection: connection)
        let other = try await journey("reverse-alternate-", points: 206, connection: connection)
        _ = try await journey("legacy-", points: 108, connection: session(false))
        try require(audit.access_sha256 == connection.accessHash, "Session access pack")
        try await approaches(primary, alternative, audit.access_sha256, release)
        try compare("", primary, alternative, release: release)
        try compare("reverse-", reverse, other, release: release)
        try await prebook(primary, connection: connection)
        try frames(release)
        try eta08(release)
        print("PASS two comparisons, three pre-booking checks • offline test transport only")
    }

    static func main() async {
        do { try await run() }
        catch {
            print("FAIL Maps 07:", error)
            exit(1)
        }
    }
}
