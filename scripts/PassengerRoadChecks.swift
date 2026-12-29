import Foundation

/// Synthetic /v1/mobile/route responses. No passenger credentials or network.
@main
struct PassengerRoadChecks {
    enum Failure: Error { case mismatch(String) }
    static func require(_ condition: Bool, _ message: String) throws {
        guard condition else { throw Failure.mismatch(message) }
    }

    static func main() async throws {
        let graph = String(repeating: "a", count: 64)
        let plan = String(repeating: "b", count: 64)
        let origin = try PassengerOrigin("https://passenger.invalid")
        let release = SpectorMapRelease(version: graph,
            manifest: .init(schema_version: 1, graph_sha256: graph, gazetteer_sha256: graph,
                            bounds: [46.60,24.60,46.80,24.80], min_zoom: 0, max_zoom: 16,
                            source: .init(attribution: "Test fixture")),
            tilejson: origin.endpoint("/tilejson"), style_ar: origin.endpoint("/ar"),
            style_en: origin.endpoint("/en"), labels_available: false)
        func point(_ lat: Double, _ lon: Double) -> GeoPoint { .init(latitude: lat, longitude: lon) }
        let a = point(24.70, 46.67)
        let bend = point(24.71, 46.67)
        let b = point(24.71, 46.68)
        let short = point(24.7003, 46.67)
        func draft(_ to: GeoPoint) -> TripDraft {
            TripDraft(pickup: RidePlace(name: "A", point: a), destination: RidePlace(name: "B", point: to))
        }
        let trip = draft(b)
        // Use great-circle distances as an independent check of the projection.
        func length(_ points: [GeoPoint]) -> Double {
            var total = 0.0
            let k = Double.pi / 180
            for (p, q) in zip(points, points.dropFirst()) {
                let lat = sin((q.latitude - p.latitude) * k / 2)
                let lon = sin((q.longitude - p.longitude) * k / 2)
                let h = lat * lat + cos(p.latitude*k) * cos(q.latitude*k) * lon * lon
                total += 12_742_000 * asin(sqrt(h))
            }
            return total
        }

        typealias Fields = [String: Any]
        func json(_ points: [GeoPoint], _ extras: Fields = [:]) throws -> Data {
            var body: Fields = ["geometry": points.map { ["lat": $0.latitude, "lon": $0.longitude] },
                                "distance_m": length(points), "driving_seconds": 162,
                                "estimate_basis": "base_speed", "graph_sha256": graph]
            body.merge(extras) { _, new in new }
            return try JSONSerialization.data(withJSONObject: body)
        }
        func decode(_ data: Data) throws -> MobileMapService.RouteResult {
            try JSONDecoder().decode(MobileMapService.RouteResult.self, from: data)
        }
        func route(_ data: Data, _ input: TripDraft, directed: Bool = false) async throws -> RouteSummary {
            try await MobileMapService.checkedRoute(decode(data), draft: input, release: release, directed: directed)
        }
        func reject(_ data: Data, _ input: TripDraft, _ label: String, directed: Bool = false,
                    expected: RideError = .invalidRoute) async throws {
            do {
                _ = try await route(data, input, directed: directed)
                throw Failure.mismatch("accepted " + label)
            } catch let error as RideError {
                try require(error == expected, label + " unexpected error")
            } catch is DecodingError {
                try require(expected == .invalidRoute, label + " malformed fixture")
            }
        }

        let road = [a, bend, b]
        let wire = try json(road)
        let legacy = try await route(wire, trip)
        try require(legacy.coordinates == road && legacy.planID == nil && legacy.durationSeconds == 162, "legacy v1")
        let shifted = point(24.70022, 46.67)
        let snapped = try await route(json([shifted, bend, b]), trip)
        try require(snapped.coordinates == [shifted, bend, b], "never prepend pickup pin")
        let full: Fields = ["geometry_complete": true, "geometry_point_count": 3, "plan_id": plan]
        let directed = try await route(json(road, full), trip, directed: true)
        try require(directed.coordinates == road && directed.planID == plan, "verified directed line")
        try await reject(json([shifted, bend, b], full), trip, "shifted directed stop", directed: true)
        try await reject(json(road, ["plan_id": "unknown"]), trip, "malformed plan", directed: true)
        try await reject(wire, trip, "missing plan", directed: true, expected: .conflict)
        try await reject(json(road, full), trip, "unexpected plan", expected: .conflict)
        try await reject(json(road, ["graph_sha256": plan]), trip, "wrong graph", expected: .serviceUnavailable)
        try await reject(json([a, b], ["distance_m": length(road)]), trip, "missing bend")
        try await reject(json([a, b], ["geometry_point_count": 3]), trip, "declared path truncated")
        try await reject(json([a, point(24.81, 46.67), b]), trip, "middle coordinate outside release")
        try await reject(json([a, point(24.707, 46.68)]), trip, "wrong destination")
        try await reject(json([point(24.701, 46.67), b]), trip, "wrong pickup")
        try await reject(json([short, a]), draft(short), "reversed nearby pins")
        try await reject(json([]), trip, "empty")
        try await reject(json([a]), trip, "singleton")
        try await reject(json([a, a]), trip, "degenerate")
        let gap: [Any] = [["lat": a.latitude, "lon": a.longitude], NSNull(), ["lat": b.latitude, "lon": b.longitude]]
        for fields: Fields in [
            ["geometry": gap], ["geometry_complete": false], ["geometry_complete": NSNull()],
            ["geometry_point_count": NSNull()], ["geometry_point_count": -1], ["geometry_point_count": 2],
            ["geometry_point_count": 4], ["geometry_point_count": 50_001], ["geometry_complete": "true"],
            ["geometry_point_count": 3, "geometry_complete": false],
            ["driving_seconds": 172_801], ["driving_seconds": 10.5], ["driving_seconds": 0], ["distance_m": -1]
        ] {
            try await reject(json(road, fields), trip, String(describing: fields))
        }
        try await reject(json([], ["distance_m": 0, "driving_seconds": 0]), trip, "zero leg", expected: .noRoadTravel)
        try await reject(json(road, ["estimate_basis": "no_road_travel"]), trip, "no road", expected: .noRoadTravel)

        let dense = (0..<50_000).map { i -> GeoPoint in
            let fraction = Double(i) / 49_999
            return point(a.latitude + (b.latitude-a.latitude)*fraction,
                         a.longitude + (b.longitude-a.longitude)*fraction)
        }
        let denseData = try json(dense, ["geometry_complete": true, "geometry_point_count": dense.count])
        let decoded = try await route(denseData, trip)
        try require(decoded.coordinates.count == dense.count &&
                    zip(decoded.coordinates, dense).allSatisfy { $0.represents($1) }, "full 50k path, in order")
        try await reject(json(dense + [b]), trip, "50,001 samples")
        let cancelled = Task {
            withUnsafeCurrentTask { $0?.cancel() }
            _ = try decode(wire)
        }
        do { try await cancelled.value; throw Failure.mismatch("ignored cancellation") } catch is CancellationError {}
        let value = try decode(wire)
        let interrupted = Task {
            withUnsafeCurrentTask { $0?.cancel() }
            _ = try await MobileMapService.checkedRoute(value, draft: trip, release: release, directed: false)
        }
        do { try await interrupted.value; throw Failure.mismatch("cancelled route returned") } catch is CancellationError {}
        print("PASS synthetic passenger roads: legacy + directed, A/B, release, gaps, metadata, 50k/50001, cancellation")
    }
}
