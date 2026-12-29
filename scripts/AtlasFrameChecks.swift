import Foundation

/// Synthetic Directed 16 + Vision 05 wire responses. No network or credentials.
@main
struct AtlasFrameChecks {
    typealias Object = [String: Any]
    enum Failure: Error { case mismatch(String) }
    static func check(_ condition: Bool, _ label: String) throws {
        if !condition { throw Failure.mismatch(label) }
    }
    static func json(_ value: Object) throws -> Data { try JSONSerialization.data(withJSONObject: value) }
    static let graph = String(repeating: "a", count: 64)
    static let plan = String(repeating: "b", count: 64)
    static let earlier = String(repeating: "c", count: 64)
    static let latest = String(repeating: "d", count: 64)
    static let trip = UUID()
    static let base = Int64(Date().timeIntervalSince1970 * 1000) - 2_400
    static let now = Date(timeIntervalSince1970: Double(base + 2_400) / 1000)

    // Two perpendicular 10 m playback intervals. The car still has two
    // perpendicular 30 m road segments to go before reaching the stop.
    static func point(_ east: Double, _ north: Double) -> [String: Double] {
        ["lat": 24.7 + north / 111_195, "lon": 46.67 + east / (111_195 * cos(24.7 * .pi / 180))]
    }
    static let a = point(0, 0), turn = point(10, 0), car = point(10, 10)
    static let corner = point(10, 40), pickup = point(40, 40), dropoff = point(100, 40)

    static func order() throws -> Data {
        try json(["id": trip.uuidString, "booking_id": UUID().uuidString, "state": "assigned", "revision": 2,
                  "pickup": pickup, "dropoff": dropoff, "created_at_ms": base - 4000, "updated_at_ms": base - 3000,
                  "quote": ["id": UUID().uuidString, "service_class": "comfort", "total_halalas": 1805,
                            "currency": "SAR", "expires_at_ms": base + 90000, "distance_m": 60,
                            "driving_seconds": 20, "plan_id": plan] as Object])
    }
    static func interval(_ i: Int, _ changes: Object = [:]) -> Object {
        let start = base + Int64(i) * 1000
        let value: Object = ["from_ms": start, "to_ms": start + 1000, "geometry_complete": true,
                             "geometry_point_count": 2, "geometry": i == 0 ? [a, turn] : [turn, car],
                             "cumulative_m": [0, 10]]
        return value.merging(changes) { _, new in new }
    }
    static func event(first: Bool = false, history: [Object]? = nil, changes: Object = [:]) -> Object {
        let stamp = base + (first ? 0 : 2000)
        let fix: Object = ["coordinate": first ? a : car, "accuracy_m": 3, "recorded_at_ms": stamp,
                           "valid_until_ms": stamp + 30_000]
        var frame: Object = ["matching": first ? "acquired" : "matched", "observed": fix,
                             "arrival": ["estimated_arrival_at_ms": stamp + 60_000, "valid_until_ms": stamp + 9_000]]
        if let history { frame["playback"] = ["start_before_ms": base + 5_000, "intervals": history] as Object }
        var wire: Object = ["trip_id": trip.uuidString, "trip_revision": 2, "leg": "pickup", "plan_id": plan,
                            "position_id": first ? earlier : latest, "graph_sha256": graph,
                            "geometry": first ? [a, turn, car, corner, pickup] : [car, corner, pickup],
                            "geometry_complete": true, "geometry_point_count": first ? 5 : 3,
                            "geometry_distance_m": first ? 80 : 60, "frame": frame]
        if history != nil { wire["previous_position_id"] = earlier }
        return wire.merging(changes) { _, new in new }
    }

    static func main() async throws {
        let origin = try PassengerOrigin("https://passenger.invalid")
        let release = SpectorMapRelease(version: graph, manifest: .init(schema_version: 1, graph_sha256: graph,
            gazetteer_sha256: graph, bounds: [46.6,24.6,46.8,24.8], min_zoom: 0, max_zoom: 16,
            source: .init(attribution: "Fixture")), tilejson: origin.endpoint("/tilejson"), style_ar: origin.endpoint("/ar"),
            style_en: origin.endpoint("/en"), labels_available: false)
        let active = try order()
        let ride = try JSONDecoder().decode(PassengerRideDTO.self, from: active).ride(request: nil)
        func leg(_ body: Object, _ prior: PassengerLeg? = nil, at: Date = now, for target: Ride? = nil) throws -> PassengerLeg {
            let reply = try JSONDecoder().decode(PassengerLeg.self, from: json(body))
            return try reply.checked(for: target ?? ride, release: release, previous: prior, now: at)
        }
        let prior = try leg(event(first: true))
        let chain = [interval(0), interval(1)]
        let full = try leg(event(history: chain), prior)
        try check(full.frame.playback?.intervals.count == 2 && full.geometry.count == 3, "confirmed turn and remaining path")
        let empty: Object = ["geometry_complete": false, "geometry_point_count": 0, "geometry_distance_m": NSNull(), "geometry": []]
        let clear = try leg(event(history: chain, changes: empty), prior)
        try check(clear.geometry.isEmpty && clear.frame.playback != nil && clear.frame.arrival(at: now) != nil, "line cleared independently")
        let repeated = try leg(event(changes: empty), full)
        try check(repeated.geometry.isEmpty && repeated.frame.point == full.frame.point, "repeat cannot resurrect geometry")
        let expired = try leg(event(), prior, at: now.addingTimeInterval(10))
        try check(expired.geometry.isEmpty && expired.frame.arrival(at: now.addingTimeInterval(10)) == nil, "ETA expires first")
        let mutations: [Object] = [
            ["geometry_complete": false], ["geometry_complete": NSNull()], ["geometry_complete": "true"],
            ["geometry_point_count": 2], ["geometry_point_count": NSNull()], ["geometry_distance_m": NSNull()],
            ["geometry_distance_m": 4], ["geometry": [car, NSNull(), pickup] as [Any]],
            ["geometry": [car, pickup], "geometry_point_count": 2], ["geometry": [car, corner, dropoff]],
            ["geometry": [car, corner, corner, pickup], "geometry_point_count": 4],
            ["geometry": [corner, pickup], "geometry_point_count": 2, "geometry_distance_m": 30],
            ["geometry": [car, point(25000, 0), pickup]], ["geometry_point_count": 50_001]
        ]
        for (i, change) in mutations.enumerated() {
            let bad = try leg(event(changes: change), prior)
            try check(bad.geometry.isEmpty && bad.frame.point == full.frame.point, "partial geometry \(i)")
        }

        func legacy(_ value: Object) -> Object { value.filter { !$0.key.hasPrefix("geometry_") } }
        let old = try leg(legacy(event(first: true)))
        let oldNext = try leg(legacy(event(history: chain.map(legacy))), old)
        try check(oldNext.geometry == full.geometry && oldNext.frame.playback != nil, "pre-Vision 05")
        let stale = try leg(legacy(event()), old, at: now.addingTimeInterval(10))
        try check(stale.geometry.isEmpty && stale.frame.point == full.frame.point, "legacy ETA expired, fresh fix")
        let stripped = try leg(legacy(event(history: chain.map(legacy))), prior)
        try check(stripped.geometry.isEmpty && stripped.frame.playback == nil, "declarations vanished during poll")
        let partial = try leg(event().filter { $0.key != "geometry_point_count" })
        try check(partial.geometry.isEmpty, "missing count")
        var inTrip = ride
        inTrip.phase = .inProgress
        let onTrip = try leg(event(changes: ["leg": "on_trip", "geometry": [car, corner, dropoff], "geometry_distance_m": 120]), for: inTrip)
        try check(onTrip.geometry.last?.point.represents(ride.request.draft.destination!.point) == true, "drop-off target")
        let gaps: [[Object]] = [
            [interval(0, ["geometry_complete": false]), interval(1)],
            [interval(0), interval(1, ["geometry_point_count": 1])],
            [interval(0), interval(1, ["geometry_point_count": NSNull()])],
            [interval(0), legacy(interval(1))], chain.map(legacy),
            [interval(0), interval(1, ["from_ms": base + 1001])],
            [interval(0), interval(1, ["geometry": [point(10, 1), point(10, 11)]])],
            [interval(0, ["geometry": [point(20, 0), turn]]), interval(1)],
            [interval(0), interval(1, ["cumulative_m": [0, 9]])],
            [interval(0), interval(1, ["geometry": [turn, NSNull()] as [Any]])],
            [interval(0)], [], Array(repeating: interval(0), count: 9)
        ]
        for (i, history) in gaps.enumerated() {
            let bad = try leg(event(history: history), prior)
            try check(bad.frame.playback == nil && bad.previous_position_id == nil &&
                      bad.frame.point == full.frame.point && bad.geometry == full.geometry, "history gap \(i)")
        }
        let wrong: [Object] = [["trip_id": UUID().uuidString], ["trip_revision": 3], ["plan_id": earlier],
                               ["leg": "on_trip"], ["graph_sha256": plan], ["position_id": earlier],
                               ["previous_position_id": graph]]
        for (i, change) in wrong.enumerated() {
            do { _ = try leg(event(history: chain, changes: change), prior); throw Failure.mismatch("wrong scope \(i)") }
            catch RideError.conflict {}
        }
        do { _ = try leg(event(), prior, at: full.frame.validUntil); throw Failure.mismatch("expired position") }
        catch RideError.conflict {}

        let epoch = UUID()
        func sample(_ leg: PassengerLeg, epoch token: UUID? = nil) -> VehicleObservation? {
            VehicleObservation(ride: ride, epoch: token ?? epoch, now: now, frame: leg.frame, planID: leg.plan_id,
                               positionID: leg.position_id, previousPositionID: leg.previous_position_id)
        }
        var motion = VehicleMotion()
        _ = motion.update(sample(prior), route: [], now: now, uptime: 1, reduceMotion: false)
        _ = motion.update(sample(clear), route: [], now: now, uptime: 2, reduceMotion: false)
        let mid = motion.frame(now: now.addingTimeInterval(1), uptime: 3)
        let bend = try JSONDecoder().decode(PassengerPoint.self, from: json(turn)).point
        try check(motion.animating && mid?.represents(bend) == true, "keep bend, never connect fixes by a chord")
        _ = motion.update(sample(full, epoch: UUID()), route: [], now: now, uptime: 3, reduceMotion: false)
        try check(!motion.animating, "prior epoch")
        try await verifyTransport(origin, release, active)
        print("PASS synthetic taxi frames: both legs, legacy, empty, \(mutations.count) damaged paths, \(gaps.count) broken histories, \(wrong.count) scope mismatches, TTL, epoch, concurrent reads")
    }

    private actor Service: PassengerRideTransport {
        let session, active, first, next: Data
        private var suspended: CheckedContinuation<Void, Never>?
        private(set) var count = 0

        init(id: UUID, expires: Date, active: Data) throws {
            session = try json(["mode": "sandbox", "api_version": 1, "session_id": id.uuidString,
                                "maps06": PassengerConnection.directedVersion,
                                "expires_at_ms": Int64(expires.timeIntervalSince1970 * 1000),
                                "service_classes": ["comfort"], "driver_simulation_enabled": false,
                                "map": ["version": graph, "graph_sha256": graph, "gazetteer_sha256": graph]])
            self.active = active
            first = try json(event(first: true))
            next = try json(event())
        }
        func get<T: Decodable>(_ path: String) async throws -> T {
            switch path {
            case "/v1/mobile/session": return try JSONDecoder().decode(T.self, from: session)
            case "/v1/mobile/bookings/active": return try JSONDecoder().decode(T.self, from: active)
            default: throw Failure.mismatch("unexpected GET")
            }
        }
        func post<T: Decodable, B: Encodable>(_ path: String, _ value: B) async throws -> T {
            guard path == "/v1/mobile/bookings/" + trip.uuidString.lowercased() + "/frame",
                  let body = try JSONSerialization.jsonObject(with: JSONEncoder().encode(value)) as? Object,
                  body["trip_revision"] as? Int == 2, body["plan_id"] as? String == plan else {
                throw Failure.mismatch("unexpected frame request")
            }
            count += 1
            switch count {
            case 1:
                try check(body.count == 2, "first poll cannot claim an old cursor")
                await withCheckedContinuation { suspended = $0 }
                return try JSONDecoder().decode(T.self, from: first)
            case 2:
                try check(body.count == 2, "second poll started independently")
                return try JSONDecoder().decode(T.self, from: next)
            case 3, 4:
                try check(body.count == 3 && body["known_position_id"] as? String == latest, "known cursor")
                throw RideError.conflict
            default: throw Failure.mismatch("too many retries")
            }
        }
        func resumeFirst() {
            suspended?.resume()
            suspended = nil
        }
    }

    static func verifyTransport(_ origin: PassengerOrigin, _ release: SpectorMapRelease, _ active: Data) async throws {
        let connection = PassengerConnection(origin: origin, code: graph, sessionID: UUID(), expires: Date().addingTimeInterval(600),
                                             fares: [.comfort], driverSimulationEnabled: false, release: release)
        let transport = try Service(id: connection.sessionID, expires: connection.expires, active: active)
        let journal = PassengerBookingJournal(file: URL(fileURLWithPath: CommandLine.arguments[1]))
        let api = MobileRideService(connection: connection, transport: transport, journal: journal)
        guard let ride = try await api.recoverActiveRide() else { throw Failure.mismatch("active ride") }
        let before = try Data(contentsOf: journal.file)
        let delayed = Task { try await api.leg(for: ride, previous: nil) }
        for _ in 0..<1000 {
            if await transport.count > 0 { break }
            try await Task.sleep(nanoseconds: 1_000_000)
        }
        try check(await transport.count == 1, "first poll started")
        let fresh = try await api.leg(for: ride, previous: nil)
        await transport.resumeFirst()
        do { _ = try await delayed.value; throw Failure.mismatch("late reply displaced current frame") }
        catch RideError.conflict {}
        do { _ = try await api.leg(for: ride, previous: fresh); throw Failure.mismatch("persistent conflict") }
        catch RideError.conflict {}
        try check(await transport.count == 4, "retry only one conflicting read")
        try check(try Data(contentsOf: journal.file) == before, "frame leaked into booking journal")
    }
}
