import Foundation

/// A stop picked on the local map. Never a verified RidePlace or a server quote.
struct AtlasStop: Equatable, Sendable {
    let regionID: String
    let point: GeoPoint
    let title: String
    let doorID: String?

    init?(_ selection: AtlasSelection, door: AtlasDoor?, region: AtlasCatalog.Region) {
        guard !region.overview, region.contains(selection.place.point) else { return nil }
        if let door {
            guard selection.doors.contains(where: { $0.id == door.id && $0.point == door.point }),
                  region.contains(door.point) else { return nil }
        }
        regionID = region.id
        point = door?.point ?? selection.place.point
        title = selection.place.title
        doorID = door?.id
    }
}

/// The atlas sees only geography and an opaque session fingerprint. A returned
/// coordinate must still go through the connected map's normal reverse lookup.
struct AtlasPassengerScope: Equatable, Sendable {
    let scope: String
    let release: SpectorMapRelease
    let directed: Bool

    init(_ connection: PassengerConnection) {
        directed = connection.maps06Enabled
        scope = connection.localScope
        release = connection.release
    }

    func accepts(_ stop: AtlasStop) -> Bool {
        if let policy = release.manifest.region_policy, policy.region_id != stop.regionID { return false }
        return release.contains(stop.point)
    }

    func current(_ connection: PassengerConnection?, ready: Bool, now: Date = Date()) -> Bool {
        guard let connection, ready, connection.expires > now else { return false }
        return self == AtlasPassengerScope(connection)
    }
}

struct AtlasJourney {
    enum Side { case start, end }
    enum Problem: String { case tooClose, unavailable, outsideCoverage, noRoad, noRoute, budget }
    private(set) var start: AtlasStop?
    private(set) var end: AtlasStop?
    private(set) var route: AtlasRoutePlan?
    private(set) var problem: Problem?
    private(set) var revision = UUID()
    private(set) var priority: AtlasRoutePriority = .time

    mutating func prefer(_ value: AtlasRoutePriority) {
        guard value != priority else { return }
        priority = value
        refresh()
    }

    var empty: Bool { start == nil && end == nil }
    var pending: Bool { start != nil && end != nil && route == nil && problem == nil }

    mutating func set(_ side: Side, _ stop: AtlasStop) {
        if let previous = start ?? end, previous.regionID != stop.regionID { self = Self() }
        switch side {
        case .start: start = stop
        case .end: end = stop
        }
        refresh()
    }

    mutating func reverse() {
        (start, end) = (end, start)
        refresh()
    }

    mutating func refresh() {
        route = nil
        problem = nil
        revision = UUID()
        guard let a = start?.point, let b = end?.point else { return }
        let x = (b.longitude - a.longitude) * cos((a.latitude + b.latitude) * .pi / 360)
        if hypot(b.latitude - a.latitude, x) * 111_195 < 15 { problem = .tooClose }
    }

    @discardableResult
    mutating func finish(_ result: Result<AtlasRoutePlan, Error>, for request: UUID) -> Bool {
        guard request == revision, pending else { return false }
        switch result {
        case .success(let plan):
            guard plan.path.count >= 2, plan.path.allSatisfy(\.isValid),
                  plan.seconds.isFinite, plan.seconds > 0, plan.metres.isFinite, plan.metres > 0,
                  [plan.startOffset, plan.endOffset].allSatisfy({ $0.isFinite && $0 >= 0 }) else {
                problem = .noRoute
                return false
            }
            route = plan
            return true
        case .failure(let error):
            switch error as? AtlasRoutingError {
            case .outsideCoverage: problem = .outsideCoverage
            case .noRoad: problem = .noRoad
            case .noRoute: problem = .noRoute
            case .budget: problem = .budget
            default: problem = .unavailable
            }
            return false
        }
    }

    /// Fit the actual road shape and both unsnapped pins in the map's visible
    /// rectangle. These two local city extents never cross the antimeridian.
    func frame(width: Double, height: Double) -> (center: GeoPoint, zoom: Double)? {
        guard let route, let a = start?.point, let b = end?.point,
              width.isFinite, height.isFinite, width > 0, height > 0 else { return nil }
        var west = min(a.longitude, b.longitude), east = max(a.longitude, b.longitude)
        var south = min(a.latitude, b.latitude), north = max(a.latitude, b.latitude)
        for p in route.path {
            west = min(west, p.longitude)
            east = max(east, p.longitude)
            south = min(south, p.latitude)
            north = max(north, p.latitude)
        }
        func y(_ lat: Double) -> Double { asinh(tan(lat * .pi / 180)) }
        let low = y(south), high = y(north)
        let horizontal = max(1, width - 88) / max(1e-9, (east - west) / 360)
        let vertical = max(1, height - 112) / max(1e-9, (high - low) / (2 * .pi))
        let center = GeoPoint(latitude: atan(sinh((low + high) / 2)) * 180 / .pi,
                              longitude: (west + east) / 2)
        return (center, min(18.5, log2(min(horizontal, vertical) / 512)))
    }
}
