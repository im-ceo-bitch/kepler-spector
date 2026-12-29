import Foundation

/// A short-lived, anonymous public projection. Never decode an operator
/// diagnostic or infer a closure from an absent/slow vehicle.
struct AtlasTrafficSnapshot: Sendable {
    struct Sample: Sendable, Equatable {
        let factor: Double
        var kind: SpectorTrafficOverlay.Kind {
            let ratio = 1 / factor
            if ratio < 0.35 { return .heavy }
            if ratio < 0.85 { return .slow }
            return .flowing
        }
    }
    static let byteLimit = 2 * 1024 * 1024
    let regionID: String
    let graph: String
    let count: Int
    let asOf: Date
    let expiresAt: Date
    let speeds: [Int: Sample]
    let closures: [Int: [GeoPoint]]

    private struct Report: Decodable {
        let schema_version, graph_edges: Int
        let region, graph_sha256: String
        let as_of_ms, expires_at_ms: Int64
        struct Edge: Decodable {
            let edge_id, distinct_vehicles: Int
            let baseline_speed_kmh, effective_speed_kmh: Double
            let speed_source: String
        }
        struct Closure: Decodable {
            let edge_id: Int
            let source: String
            let valid_from_ms, valid_until_ms: Int64
        }
        let edges: [Edge]
        let closures: [Closure]
    }

    // Only the installed, integrity-checked graph supplies geometry. Validate
    // the entire batch before publishing any speed or restriction.
    init(data: Data, region: AtlasCatalog.Region, edgeCount: Int, now: Date,
         geometry: (Int) -> [GeoPoint], acceptsSpeed: (Int, Double) -> Bool) throws {
        guard !region.overview, data.count <= Self.byteLimit,
              let report = try? JSONDecoder().decode(Report.self, from: data),
              report.schema_version == 1, region.id == report.region,
              region.graph_sha256 == report.graph_sha256, report.graph_edges == edgeCount,
              report.edges.count <= 10_000, report.closures.count <= 150 else {
            throw AtlasRoutingError.testFailed
        }
        asOf = Date(timeIntervalSince1970: Double(report.as_of_ms) / 1000)
        expiresAt = Date(timeIntervalSince1970: Double(report.expires_at_ms) / 1000)
        guard report.as_of_ms >= 0, report.expires_at_ms > report.as_of_ms,
              report.expires_at_ms - report.as_of_ms <= 120_000,
              asOf <= now, now < expiresAt else {
            throw AtlasRoutingError.testFailed
        }
        regionID = report.region
        graph = report.graph_sha256
        count = edgeCount
        var samples = [Int: Sample]()
        for item in report.edges {
            guard (0..<edgeCount).contains(item.edge_id), samples[item.edge_id] == nil,
                  item.speed_source == "fleet_probes", (3...100_000).contains(item.distinct_vehicles),
                  (1...180).contains(item.baseline_speed_kmh),
                  (1...item.baseline_speed_kmh).contains(item.effective_speed_kmh),
                  acceptsSpeed(item.edge_id, item.baseline_speed_kmh) else {
                throw AtlasRoutingError.testFailed
            }
            samples[item.edge_id] = Sample(factor: item.baseline_speed_kmh / item.effective_speed_kmh)
        }
        var blocked = [Int: [GeoPoint]]()
        for item in report.closures {
            guard (0..<edgeCount).contains(item.edge_id), blocked[item.edge_id] == nil,
                  samples[item.edge_id] == nil, item.source == "road_authority",
                  item.valid_from_ms <= report.as_of_ms, item.valid_until_ms >= report.expires_at_ms else {
                throw AtlasRoutingError.testFailed
            }
            let points = geometry(item.edge_id)
            guard points.count == 2, points[0] != points[1], points.allSatisfy(region.contains) else {
                throw AtlasRoutingError.testFailed
            }
            blocked[item.edge_id] = points
        }
        speeds = samples
        closures = blocked
    }

    func fresh(at date: Date) -> Bool { asOf <= date && date < expiresAt }

    func affects(_ plan: AtlasRoutePlan, from vertex: Int) -> Bool {
        guard plan.graph == graph, plan.source == .localCar,
              (0...plan.segments.count).contains(vertex) else { return true }
        return plan.segments.dropFirst(vertex).contains {
            closures[$0.edge] != nil || speeds[$0.edge] != $0.observation
        }
    }

    var closureLines: [[GeoPoint]] { closures.keys.sorted().compactMap { closures[$0] } }

    // Opposite directions can share the same centreline. Never paint a
    // closure on top of the open direction (including partial endpoints).
    private func separateClosures(from plan: AtlasRoutePlan, vertex: Int) -> [[GeoPoint]] {
        guard !closures.isEmpty else { return [] }
        var reverse: [GeoPoint: Set<GeoPoint>] = [:]
        for i in vertex..<plan.segments.count {
            reverse[plan.path[i+1], default: []].insert(plan.path[i])
        }
        func lies(_ p: GeoPoint, on edge: [GeoPoint]) -> Bool {
            let a = edge[0], b = edge[1]
            let dx = b.longitude - a.longitude, dy = b.latitude - a.latitude
            let u = ((p.longitude - a.longitude) * dx + (p.latitude - a.latitude) * dy) / (dx*dx + dy*dy)
            return (0...1).contains(u) && AtlasRoutePlan.separation(p,
                GeoPoint(latitude: a.latitude + dy*u, longitude: a.longitude + dx*u)) < 0.05
        }
        return closures.keys.sorted().compactMap { id -> [GeoPoint]? in
            guard let line = closures[id], reverse[line[0]]?.contains(line[1]) != true else { return nil }
            for i in [vertex, plan.segments.count - 1] where plan.segments[i].edge != id {
                if lies(plan.path[i], on: line) && lies(plan.path[i+1], on: line) { return nil }
            }
            return line
        }
    }

    func overlay(for plan: AtlasRoutePlan, from vertex: Int, path: [GeoPoint], at now: Date) -> SpectorTrafficOverlay? {
        guard fresh(at: now), plan.graph == graph, plan.source == .localCar,
              plan.segments.count == plan.path.count - 1, plan.segments.indices.contains(vertex),
              path.count == plan.path.count - vertex, let first = path.first,
              path.dropFirst().elementsEqual(plan.path.dropFirst(vertex + 1)) else { return nil }
        // A guidance line may start inside the current edge, never away from it.
        let a = plan.path[vertex], b = plan.path[vertex + 1]
        let dx = b.longitude - a.longitude, dy = b.latitude - a.latitude
        let t = ((first.longitude - a.longitude) * dx + (first.latitude - a.latitude) * dy) / (dx*dx + dy*dy)
        guard first.isValid, t.isFinite, (-0.000001...1.000001).contains(t),
              AtlasRoutePlan.separation(first, GeoPoint(latitude: a.latitude + t*dy,
                                                      longitude: a.longitude + t*dx)) < 0.5 else { return nil }
        var spans = [SpectorTrafficOverlay.Span]()
        for (i, segment) in plan.segments.dropFirst(vertex).enumerated() {
            guard path[i] != path[i + 1] else { continue }
            let kind: SpectorTrafficOverlay.Kind
            if closures[segment.edge] != nil { kind = .closed }
            else if let sample = speeds[segment.edge] { kind = sample.kind }
            else { continue }
            if let previous = spans.last, previous.last == i, previous.kind == kind {
                spans[spans.count - 1] = .init(first: previous.first, last: i + 1, kind: kind)
            } else if spans.count < 1024 {
                spans.append(.init(first: i, last: i + 1, kind: kind))
            } else { break }
        }
        let separate = separateClosures(from: plan, vertex: vertex)
        guard !spans.isEmpty || !separate.isEmpty else { return nil }
        return .init(path: path, spans: spans, expiresAt: expiresAt, closures: separate)
    }
}

extension AtlasRoutePlan {
    var trafficApplied: Bool { hasTraffic(from: 0) }
    func hasTraffic(from vertex: Int) -> Bool {
        segments.dropFirst(max(0, vertex)).contains { $0.observation != nil }
    }
    var observedMetres: Double {
        segments.reduce(0) { $0 + ($1.observation == nil ? 0 : $1.metres) }
    }
    // Delta on this exact line. It is not a claim about time saved on a detour.
    var additionalSeconds: Double {
        segments.reduce(0) { $0 + $1.seconds * (1 - 1 / ($1.observation?.factor ?? 1)) }
    }
}

extension AtlasRoutePlan {
    /// Drop expired measurements without undoing a detour. The clock loses
    /// its traffic attribution, but the line and legal branch set stay intact.
    func restoringBaseline() -> AtlasRoutePlan {
        guard source == .localCar, segments.count == path.count - 1 else { return self }
        var updated = segments
        var total = 0.0
        for i in updated.indices {
            let factor = updated[i].observation?.factor ?? 1
            updated[i].seconds /= factor
            updated[i].observation = nil
            total += updated[i].seconds
        }
        return AtlasRoutePlan(path: path, metres: metres, seconds: total,
                              startOffset: startOffset, endOffset: endOffset,
                              source: source, segments: updated, graph: graph)
    }
}
