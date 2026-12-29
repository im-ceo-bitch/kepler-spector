import Foundation

/// Fixed-clock synthetic JSON. Includes the legacy passenger projection,
/// directed frames and the optional proposal for an explicitly bound basis.
@main
struct TaxiETAChecks {
    typealias Object = [String: Any]
    struct Failed: Error { let description: String }

    static func main() throws {
        var count = 0
        func check(_ valid: Bool, _ label: String) throws {
            guard valid else { throw Failed(description: label) }
            count += 1
        }
        let id = UUID(), key = UUID(), quoteID = UUID()
        let plan = String(repeating: "d", count: 64), graph = String(repeating: "b", count: 64)
        let base: Int64 = 1_800_000_000_000
        func date(_ delta: Int64) -> Date { PassengerFrame.date(base + delta) }
        let now = date(2_000)
        let a = ["lat": 24.70, "lon": 46.67], b = ["lat": 24.71, "lon": 46.69]
        func decode<T: Decodable>(_ value: Object) throws -> T {
            try JSONDecoder().decode(T.self, from: JSONSerialization.data(withJSONObject: value))
        }
        func order(_ status: String = "assigned", rev: Int = 2, directed: Bool = false,
                   fix: Int64 = 0, eta: Int64? = 300_000) throws -> Ride {
            var quote: Object = ["id": quoteID.uuidString, "service_class": "comfort", "total_halalas": 2_045,
                                 "currency": "SAR", "expires_at_ms": base + 60_000, "distance_m": 3210, "driving_seconds": 314]
            if directed { quote["plan_id"] = plan }
            var telemetry: Object = ["recorded_at_ms": base + fix, "coordinate": a]
            if let eta { telemetry["estimated_arrival_at_ms"] = base + eta }
            let dto: PassengerRideDTO = try decode(["id": id.uuidString, "booking_id": key.uuidString,
                "pickup": a, "dropoff": b, "state": status, "revision": rev, "quote": quote, "telemetry": telemetry,
                "created_at_ms": base - 60_000, "updated_at_ms": base - 1_000])
            return try dto.ride(request: nil)
        }
        let assigned = try order()
        func decision(_ changes: Object = [:]) throws -> PassengerETA {
            let body: Object = ["trip_id": id.uuidString, "trip_revision": 2, "state": "assigned",
                "queue_elapsed_ms": 27_000, "live_status": "estimated", "live_leg": "pickup",
                "live_evaluated_at_ms": base + 1_000, "live_arrival_at_ms": base + 300_000, "live_basis": "mixed",
                "estimated_pickup_at_ms": base + 130_000, "pickup_band_latest_ms": base + 420_000]
            return try decode(body.merging(changes) { _, new in new })
        }
        func forecast(_ ride: Ride, _ dto: PassengerETA? = nil, leg: PassengerLeg? = nil,
                      at time: Date? = nil) -> PassengerArrival? {
            PassengerArrival(ride: ride, leg: leg, decision: dto, at: time ?? now, contains: { $0.isValid })
        }
        let old = try decision()
        let first = forecast(assigned, old)
        try check(first?.estimate == date(300_000) && first?.deadline == date(30_000), "absolute ETA and GPS deadline")
        try check(first?.basisKey == nil, "unbound decision cannot describe the GPS estimate")
        try check(try forecast(order(eta: nil), old) == nil, "promised pickup never becomes an estimate")
        try check(try forecast(order(fix: 2_001)) == nil, "future fix")
        try check(try forecast(order(eta: 86_400_001)) == nil, "more than a day")
        try check(forecast(assigned, at: date(30_000)) == nil, "expired GPS")
        try check(PassengerArrival(ride: assigned, leg: nil, decision: nil, at: now, contains: { _ in false }) == nil,
                  "outside the map release")
        for state in ["requested", "arrived", "cancelled", "completed"] {
            try check(try forecast(order(state)) == nil, "no estimate for \(state)")
        }
        for mismatch: Object in [["live_status": "no_route"], ["live_leg": "passenger"], ["trip_revision": 1],
                                  ["live_evaluated_at_ms": base + 2_001], ["trip_id": UUID().uuidString],
                                  ["live_arrival_at_ms": base + 2_000], ["live_valid_until_ms": base + 10_000]] {
            try check(try forecast(assigned, decision(mismatch)) == nil, "invalid or withdrawn decision")
        }
        let conflict = try decision(["live_arrival_at_ms": base + 15_000])
        try check(forecast(assigned, conflict)?.estimate == date(300_000) &&
                  forecast(assigned, conflict)?.deadline == date(15_000), "secondary can only shorten validity")
        let binding: Object = ["live_fix_recorded_at_ms": base, "live_valid_until_ms": base + 7_000]
        let explicit = try decision(binding)
        let bound = forecast(assigned, explicit)
        try check(bound?.basisKey == "active.etaPartial" && bound?.deadline == date(7_000), "bound mixed estimate")
        try check(forecast(assigned, explicit, at: date(7_000)) == nil, "expiry before GPS")
        try check(try forecast(order(fix: 500), explicit) == nil, "binding is for a different sample")
        let riding = try order("in_progress", rev: 3, eta: 1_800_000)
        let route = try decision(["state": "in_progress", "live_leg": "passenger", "trip_revision": 3,
                                  "live_arrival_at_ms": base + 1_800_000])
        try check(forecast(riding, route)?.estimate == date(1_800_000), "drop-off estimate")
        try check(forecast(riding, old) == nil, "pickup decision on current passenger leg")

        var monitor = PassengerArrivalMonitor()
        monitor.observe(first, at: now)
        let small = try forecast(order(fix: 1_000, eta: 310_000))
        monitor.observe(small, at: now)
        try check(monitor.current(for: assigned, at: now) == small, "small change appears immediately")
        let early = try forecast(order(fix: 2_000, eta: 55_000))
        monitor.observe(early, at: now)
        try check(monitor.displayed == nil, "abruptly earlier estimate withheld")
        monitor.observe(early, at: date(2_900))
        try check(monitor.displayed == nil, "same sample cannot confirm itself")
        let confirmed = try forecast(order(fix: 3_000, eta: 60_000), at: date(3_000))
        monitor.observe(confirmed, at: date(3_000))
        try check(monitor.displayed == confirmed, "independent fix, exact server time without averaging")
        monitor.observe(first, at: date(4_000))
        try check(monitor.displayed == nil, "older fix cannot roll back the clock")
        monitor.observe(try forecast(order(fix: 5_000, eta: 900_000), at: date(5_000)), at: date(5_000))
        try check(monitor.displayed == nil, "abruptly later estimate withheld")
        monitor.observe(forecast(riding, route), at: date(6_000))
        try check(monitor.current(for: riding, at: date(6_000))?.estimate == date(1_800_000), "new leg does not inherit pickup")
        try check(monitor.current(for: assigned, at: date(6_000)) == nil, "no revision leakage")
        try check(monitor.current(for: riding, at: date(30_000)) == nil, "no rendering at GPS expiry")
        monitor.observe(nil, at: date(7_000))
        try check(monitor.displayed == nil, "missing forecast clears countdown")

        let origin = try PassengerOrigin("https://passenger.invalid")
        let release = SpectorMapRelease(version: graph, manifest: .init(schema_version: 1, graph_sha256: graph,
            gazetteer_sha256: graph, bounds: [46.6,24.6,46.8,24.8], min_zoom: 0, max_zoom: 16,
            source: .init(attribution: "Fixture")), tilejson: origin.endpoint("/tilejson"), style_ar: origin.endpoint("/ar"),
            style_en: origin.endpoint("/en"), labels_available: false)
        let directed = try order(directed: true)
        func frame(_ basis: String?, eta: Int64 = 125_000) throws -> PassengerLeg {
            var arrival: Object = ["estimated_arrival_at_ms": base + eta, "valid_until_ms": base + 8_000]
            if let basis { arrival["basis"] = basis }
            let fix: Object = ["coordinate": a, "accuracy_m": 3, "recorded_at_ms": base, "valid_until_ms": base + 30_000]
            let body: Object = ["observed": fix, "matching": "matched", "arrival": arrival]
            let raw: PassengerLeg = try decode(["trip_id": id.uuidString, "trip_revision": 2, "leg": "pickup", "plan_id": plan,
                "graph_sha256": graph, "position_id": String(repeating: "c", count: 64), "geometry": [], "frame": body])
            return try raw.checked(for: directed, release: release, previous: nil, now: now)
        }
        try check(forecast(directed, old) == nil, "a directed booking requires a frame")
        let pickup = try frame("fleet_probes")
        let fresh = forecast(directed, leg: pickup)
        try check(fresh?.estimate == date(125_000) && fresh?.basisKey == "active.etaObserved", "frame and basis")
        try check(forecast(directed, leg: pickup, at: date(8_000)) == nil && pickup.frame.validUntil > date(8_000),
                  "prediction can expire while marker remains valid")
        try check(try forecast(directed, leg: frame(nil))?.estimate == date(125_000), "old frame without basis")
        try check(try forecast(directed, leg: frame("static_baseline"))?.basisKey == "active.etaBaseline", "baseline")
        try check(try forecast(directed, leg: frame("unknown"))?.basisKey == nil, "unknown basis")
        try check(try forecast(directed, leg: frame(nil, eta: 86_400_001)) == nil, "unreasonable frame horizon")
        try check(try forecast(order("in_progress", rev: 3, directed: true), leg: pickup) == nil, "wrong leg")

        let locked = RideActivitySnapshot(ride: directed, demo: true, language: "ar", eta: fresh?.estimate, verified: now,
            remote: true, predictionDeadline: fresh?.deadline)
        try check(locked.deadline == date(8_000) && locked.state.eta == date(125_000), "lock screen shares deadline")
        let access = RideActivitySnapshot(ride: assigned, demo: true, language: "ru", eta: first?.estimate, verified: now,
            remote: true, predictionDeadline: date(45_000), accessDeadline: date(6_000))
        try check(access.deadline == date(6_000), "session expires before ETA")
        let stale = RideActivitySnapshot(ride: assigned, demo: true, language: "en", eta: first?.estimate, verified: now,
            remote: true, remoteUncertain: true, predictionDeadline: date(45_000))
        try check(stale.state.eta == nil && stale.deadline == .distantPast, "uncertain status cannot show countdown")
        let bytes = try JSONEncoder().encode(locked.state)
        let object = try JSONSerialization.jsonObject(with: bytes) as? Object
        try check(object?.count == 4 && object?["eta"] != nil && object?["phase"] as? String == "assigned",
                  "no vehicle, coordinate, plan or forecast details in widget payload")
        print("PASS \(count) taxi ETA checks on synthetic JSON and a fixed clock")
    }
}
