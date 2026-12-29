import Foundation

/// The Rust engine computes all decisions. The client advances a virtual clock
/// through a signed app resource, never a live passenger or a location stream.
struct NavigationReplay: Decodable, Sendable {
    enum Failure: Error { case invalid }
    enum Scenario: String, Decodable, Sendable { case city, airport, detour }
    enum Maneuver: String, Decodable, Sendable {
        case depart, straight, slight_left, left, sharp_left, slight_right, right, sharp_right
        case roundabout, exit_roundabout, arrive
    }
    enum State: String, Decodable, Sendable {
        case acquiring, uncertain, tracking, deviating, off_route, rerouted, arrived
        var permitsPreview: Bool { self == .tracking || self == .rerouted }
    }
    struct Position: Decodable, Sendable {
        let point: GeoPoint
        init(from decoder: Decoder) throws {
            let xy = try [Double](from: decoder)
            guard xy.count == 2 else { throw Failure.invalid }
            point = GeoPoint(latitude: xy[1], longitude: xy[0])
            guard point.isValid else { throw Failure.invalid }
        }
    }
    struct Step: Decodable, Sendable {
        let at_m: Double
        let kind: Maneuver
        let road: String?
    }
    struct Alternative: Decodable, Sendable {
        let geometry: [Position]
        let distance_m, duration_s: Double
    }
    enum Side: String, Decodable, Sendable { case left, right, unknown }
    enum Review: String, Decodable, Sendable { case restricted_road, far, check_side, unverified }
    struct Endpoint: Decodable, Sendable {
        let side: Side
        let review: Review
        let stopping_verified: Bool
    }
    struct Plan: Decodable, Sendable {
        let time_model: String
        let pickup, dropoff: Endpoint
        let geometry: [Position]
        let distance_m, duration_s, origin_offset_m, destination_offset_m: Double
        let maneuvers: [Step]
        let alternative: Alternative?
    }
    enum Cue: String, Decodable, Sendable { case prepare, now }
    struct Frame: Decodable, Sendable {
        let cue: Cue?
        let t_ms: Int
        let raw: Position
        let matched: Position?
        let confidence: Double
        let state: State
        let route: Int
        let remaining_m: Double
        let remaining_s: Double
        let next: Int?
        let to_next_m: Double?
    }
    private struct Package: Decodable {
        let schema: Int
        let scenarios: [NavigationReplay]
    }
    let id: Scenario
    let region, graph_sha256: String
    let origin, destination: Position
    let routes: [Plan]
    let frames: [Frame]

    static func load(region: AtlasCatalog.Region, from url: URL? = nil) throws -> [Self] {
        guard !region.overview, let url = url ?? Bundle.main.url(forResource: "scenarios", withExtension: "json",
                                                                 subdirectory: "SpectorNavigation"),
              url.isFileURL, let size = try url.resourceValues(forKeys: [.fileSizeKey]).fileSize,
              (1...16_777_216).contains(size) else { throw Failure.invalid }
        return try read(Data(contentsOf: url), region: region)
    }

    static func read(_ data: Data, region: AtlasCatalog.Region) throws -> [Self] {
        let bundle = try JSONDecoder().decode(Package.self, from: data)
        let trips = bundle.scenarios.filter { $0.region == region.id }
        guard bundle.schema == 1, !region.overview, (1...3).contains(trips.count),
              Set(trips.map(\.id)).count == trips.count else { throw Failure.invalid }
        for trip in trips { try trip.validate(region) }
        return trips
    }

    private func validate(_ area: AtlasCatalog.Region) throws {
        func inside(_ value: Position) -> Bool { area.contains(value.point) }
        func line(_ geometry: [Position], _ distance: Double, _ duration: Double) -> Bool {
            (2...50_000).contains(geometry.count) && (0.001...500_000).contains(distance)
                && (0.001...86_400).contains(duration)
                && SpectorRoadGeometry.accepts(geometry.map(\.point), metres: distance, inside: area.contains)
        }
        guard graph_sha256 == area.graph_sha256, inside(origin), inside(destination),
              (1...8).contains(routes.count), (2...20_000).contains(frames.count) else { throw Failure.invalid }
        for plan in routes {
            guard plan.time_model == "static", !plan.pickup.stopping_verified, !plan.dropoff.stopping_verified,
                  line(plan.geometry, plan.distance_m, plan.duration_s),
                  (0...500).contains(plan.origin_offset_m), (0...500).contains(plan.destination_offset_m),
                  (1...4096).contains(plan.maneuvers.count) else { throw Failure.invalid }
            var distance = 0.0
            for step in plan.maneuvers {
                guard (distance...(plan.distance_m + 1)).contains(step.at_m), (step.road?.utf8.count ?? 0) <= 1024 else {
                    throw Failure.invalid
                }
                distance = step.at_m
            }
            if let other = plan.alternative, !line(other.geometry, other.distance_m, other.duration_s) { throw Failure.invalid }
        }
        var lastTime = -1
        var lastRoute = 0
        for frame in frames {
            guard frame.t_ms > lastTime, frame.t_ms <= 86_400_000, inside(frame.raw),
                  frame.matched.map(inside) ?? true, (0...1).contains(frame.confidence),
                  routes.indices.contains(frame.route), frame.route >= lastRoute,
                  frame.route <= lastRoute + 1 else { throw Failure.invalid }
            let plan = routes[frame.route]
            guard (0...(plan.distance_m + 1)).contains(frame.remaining_m),
                  (0...(plan.duration_s + 1)).contains(frame.remaining_s),
                  frame.next.map({ plan.maneuvers.indices.contains($0) }) ?? true,
                  frame.to_next_m.map({ (0...(plan.distance_m + 1)).contains($0) }) ?? true else { throw Failure.invalid }
            lastTime = frame.t_ms
            lastRoute = frame.route
        }
    }

    func preview(at index: Int) -> Step? {
        guard frames.indices.contains(index) else { return nil }
        let frame = frames[index]
        guard frame.state.permitsPreview, frame.matched != nil, let next = frame.next,
              frame.to_next_m != nil else { return nil }
        return routes[frame.route].maneuvers[next]
    }
}
