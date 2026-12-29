import Foundation

/// A stop picked on the local map. Never a verified RidePlace or a server quote.
struct AtlasStop: Equatable, Sendable {
    let regionID: String
    let point: GeoPoint
    let title: String
    let doorID: String?
    let doorNumber: Int?

    init?(fix: GeoPoint, accuracy: Double, timestamp: Date, now: Date, region: AtlasCatalog.Region, title: String) {
        guard region.contains(fix), accuracy.isFinite, (0...50).contains(accuracy),
              (0...60).contains(now.timeIntervalSince(timestamp)) else { return nil }
        regionID = region.id
        self.title = title
        point = fix
        doorID = nil
        doorNumber = nil
    }

    init?(_ selection: AtlasSelection, door: AtlasDoor?, region: AtlasCatalog.Region) {
        guard region.contains(selection.place.point) else { return nil }
        if region.overview {
            // Only a real settlement in the country directory or an explicit
            // map pin. Never reuse a road label as a graph node or taxi stop.
            let place = selection.place
            let settlement = selection.indexed && ["city","town","village","hamlet"].contains(place.kind) &&
                place.id.hasPrefix("n") && place.id.count > 1 && place.id.dropFirst().allSatisfy(\.isNumber)
            guard door == nil, settlement || (!selection.indexed && place.kind == "pin") else { return nil }
        }
        if let door {
            guard AtlasDoorRules.current(region)?.allows(site: selection.place.id, door: door.id) == true else { return nil }
        }
        guard let target = selection.target(door), region.contains(target) else { return nil }
        regionID = region.id
        point = target
        doorNumber = door.flatMap { selection.doors.firstIndex(of: $0) }.map { $0 + 1 }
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
    let accessHash: String?

    init(_ connection: PassengerConnection) {
        accessHash = connection.accessHash
        directed = connection.maps06Enabled
        scope = connection.localScope
        release = connection.release
    }

    func accepts(_ stop: AtlasStop) -> Bool {
        guard stop.regionID != "sa-national" else { return false }
        if let policy = release.manifest.region_policy, policy.region_id != stop.regionID { return false }
        return release.contains(stop.point)
    }

    func current(_ connection: PassengerConnection?, ready: Bool, now: Date = Date()) -> Bool {
        guard let connection, ready, connection.expires > now else { return false }
        return self == AtlasPassengerScope(connection)
    }
}

struct AtlasJourney: Sendable {
    enum Side: String, Hashable, Sendable { case start, end }
    enum Problem: String, Sendable { case tooClose, unavailable, outsideCoverage, noRoad, noRoute, budget, testFailed }
    private(set) var start: AtlasStop?
    private(set) var end: AtlasStop?
    private(set) var route: AtlasRoutePlan?
    private(set) var problem: Problem?
    private(set) var alternative: AtlasRoutePlan?
    private(set) var sameRoads = false
    private(set) var comparing = false
    private(set) var refreshingTimes = false

    mutating func remove(_ side: Side) {
        if side == .start { start = nil } else { end = nil }
        refresh()
    }

    // Both options belong to one revision and the same two pins. The full
    // second geometry stays available so switching never flashes an empty map.
    mutating func beginComparison(for id: UUID) -> Bool {
        guard id == revision, route?.source.bundled == true, !comparing,
              alternative == nil, !sameRoads else { return false }
        comparing = true
        return true
    }

    mutating func compare(_ plan: AtlasRoutePlan?, for id: UUID) {
        guard id == revision, comparing else { return }
        comparing = false
        guard let route, let plan, plan.source == route.source, plan.graph == route.graph,
              let a = start, let b = end, plan.connects(a.point, b.point) else { return }
        if plan.path == route.path { sameRoads = true }
        else { alternative = plan }
    }
    private(set) var revision = UUID()
    private(set) var priority: AtlasRoutePriority = .time

    mutating func prefer(_ value: AtlasRoutePriority) {
        guard value != priority, !comparing, !refreshingTimes else { return }
        priority = value
        if route != nil, sameRoads { return }
        if let alternative, let route {
            self.route = alternative
            self.alternative = route
            return
        }
        refresh()
    }

    // Carry safe geometry across a traffic update, but never its times. A
    // newly forbidden road disappears immediately, including on option B.
    mutating func refreshTimes(using report: AtlasTrafficSnapshot?) {
        let primary = route, secondary = alternative, same = sameRoads
        refresh()
        guard let primary, primary.source == .localCar, pending else { return }
        func usable(_ line: AtlasRoutePlan) -> Bool {
            guard let report else { return true }
            return line.graph == report.graph && !line.segments.contains { report.closures[$0.edge] != nil }
        }
        guard usable(primary) else { return }
        refreshingTimes = true
        route = primary.restoringBaseline()
        alternative = secondary.flatMap { usable($0) ? $0.restoringBaseline() : nil }
        sameRoads = same
    }

    /// During a gap in closure reports keep the last safe pair of lines,
    /// remove their expired speeds and invalidate outstanding comparisons.
    mutating func retainDetour() {
        refreshingTimes = false
        if route?.source == .localCar {
            route = route?.restoringBaseline()
            alternative = alternative?.restoringBaseline()
        }
        comparing = false
        revision = UUID()
    }

    mutating func renewTraffic(until date: Date) {
        if route?.trafficExpires != nil { route?.trafficExpires = date }
        if alternative?.trafficExpires != nil { alternative?.trafficExpires = date }
    }

    mutating func retryComparison() {
        guard route?.source.bundled == true, !comparing, !sameRoads, alternative == nil else { return }
        revision = UUID()
    }

    var empty: Bool { start == nil && end == nil }
    var pending: Bool { start != nil && end != nil && route == nil && problem == nil }

    mutating func set(_ side: Side, _ stop: AtlasStop) {
        if let previous = start ?? end, previous.regionID != stop.regionID,
           !(previous.regionID.hasPrefix("sa-") && stop.regionID.hasPrefix("sa-")) { self = Self() }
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
        refreshingTimes = false
        route = nil
        alternative = nil
        comparing = false
        sameRoads = false
        problem = nil
        revision = UUID()
        guard let a = start?.point, let b = end?.point else { return }
        let x = (b.longitude - a.longitude) * cos((a.latitude + b.latitude) * .pi / 360)
        if hypot(b.latitude - a.latitude, x) * 111_195 < 15 { problem = .tooClose }
    }

    @discardableResult
    mutating func finish(_ result: Result<AtlasRoutePlan, Error>, for request: UUID) -> Bool {
        guard request == revision, pending || refreshingTimes else { return false }
        if refreshingTimes {
            refreshingTimes = false
            route = nil
            alternative = nil
            sameRoads = false
        }
        switch result {
        case .success(let plan):
            guard let a = start, let b = end, plan.connects(a.point, b.point) else {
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
            case .testFailed: problem = .testFailed
            default: problem = .unavailable
            }
            return false
        }
    }

    #if DEBUG
    // Replace only the exact request the user confirmed. This never turns a
    // local estimate into a motorcar result by changing its label.
    @discardableResult
    mutating func acceptTest(_ plan: AtlasRoutePlan, request: UUID, preference: AtlasRoutePriority) -> Bool {
        guard revision == request, preference == priority, plan.source == .testMotorcar,
              let a = start, let b = end, plan.connects(a.point, b.point) else { return false }
        refresh()
        return finish(.success(plan), for: revision)
    }
    #endif

    func fits(in region: AtlasCatalog.Region) -> Bool {
        let stops = [start, end].compactMap { $0 }
        return !stops.isEmpty && stops.allSatisfy {
            ($0.regionID == region.id || ($0.regionID.hasPrefix("sa-") && region.id.hasPrefix("sa-"))) &&
                region.contains($0.point)
        } && (route?.path.allSatisfy(region.contains) ?? true)
    }

    func roadRegion(in catalog: AtlasCatalog) -> AtlasCatalog.Region? {
        guard start != nil, end != nil else { return nil }
        let candidates = catalog.regions.filter { !$0.overview && $0.graph_sha256 != nil && fits(in: $0) }
        return candidates.count == 1 ? candidates.first : nil
    }

    /// Fit the actual road shape and both unsnapped pins in the map's visible
    /// rectangle. These two local city extents never cross the antimeridian.
    func frame(width: Double, height: Double, includePinsOnly: Bool = false) -> (center: GeoPoint, zoom: Double)? {
        guard route != nil || includePinsOnly, let a = start?.point, let b = end?.point,
              width.isFinite, height.isFinite, width > 0, height > 0 else { return nil }
        return Self.viewport(paths: [[a,b], route?.path ?? [], alternative?.path ?? []], width: width, height: height)
    }

    static func viewport(paths: [[GeoPoint]], width: Double, height: Double) -> (center: GeoPoint, zoom: Double)? {
        guard let origin = paths.first?.first, width.isFinite, height.isFinite, width > 0, height > 0 else { return nil }
        var west = origin.longitude, east = origin.longitude
        var south = origin.latitude, north = origin.latitude
        for path in paths {
            for p in path {
                guard p.isValid, abs(p.latitude) <= 85.051129 else { return nil }
                west = min(west, p.longitude)
                east = max(east, p.longitude)
                south = min(south, p.latitude)
                north = max(north, p.latitude)
            }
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
