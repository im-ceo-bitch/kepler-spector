import Foundation

/// Core Location reports both speed and uncertainty in metres per second.
/// Unknown speed is not a stop. A valid position can still guide the driver
/// when the speed sensor is missing or cannot resolve motion reliably.
enum AtlasDriveSpeed {
    static func measured(_ metresPerSecond: Double, accuracy: Double) -> Double? {
        guard (0...65).contains(metresPerSecond), (0...1.5).contains(accuracy) else { return nil }
        return metresPerSecond
    }
}

/// Immutable inputs for one calculation. Only the generation that requested a
/// path can install it. A secondary route can never complete a driving request.
struct AtlasDriveRequest: Sendable {
    let id = UUID()
    let origin: AtlasProgress.Fix
    let destination: GeoPoint
    let priority: AtlasRoutePriority

    func calculate(planner: AtlasRouting, catalog: AtlasCatalog, region: AtlasCatalog.Region,
                   language: String, traffic: AtlasTrafficSnapshot? = nil) async throws -> AtlasDrivePath {
        let course = origin.speed >= 4 && origin.accuracy <= 20 && (0..<360).contains(origin.course)
            ? origin.course : nil
        let (plan, policy) = try await planner.carPlan(region: region, from: origin.point, to: destination,
                                                        priority: priority, course: course, traffic: traffic)
        try Task.checkCancellation()
        guard plan.source == .localCar, plan.graph == region.graph_sha256,
              plan.connects(origin.point, destination) else { throw AtlasRoutingError.noRoute }
        guard plan.startOffset <= 25 else { throw AtlasRoutingError.noRoad }
        // A missing road label must not suppress a real junction or leave a
        // stale name from an earlier path on the screen.
        let labels = (try? await AtlasRoadLabels.sections(for: plan, catalog: catalog, language: language)) ?? []
        try Task.checkCancellation()
        let directions = try AtlasManeuvers(plan: plan, sections: labels, policy: policy)
        guard let matcher = AtlasProgress(path: plan.path, metres: plan.metres, seconds: plan.seconds,
                                          edgeSeconds: plan.segments.map(\.seconds)) else {
            throw AtlasRoutingError.noRoute
        }
        try Task.checkCancellation()
        return AtlasDrivePath(id: id, plan: plan, directions: directions, tracker: matcher)
    }
}

struct AtlasDrivePath: Sendable {
    let id: UUID
    var plan: AtlasRoutePlan
    var directions: AtlasManeuvers
    var tracker: AtlasProgress
}

/// One instant and its matching duration. Both refer to the end of the
/// drivable road, never the remaining walk to a building or entrance.
struct AtlasDriveArrival: Sendable {
    let arrival: Date
    let remainingSeconds: TimeInterval
    let remainingMetres: Double
}

/// No persistent GPS history, passenger objects, network tasks or UI dependencies.
/// The navigator always starts at a live fix, even when A was a searched address.
struct AtlasDriveSession: Sendable {
    enum State: String, Sendable {
        case locating, calculating, tracking, uncertain, deviating, recalculating, arrived
        case outside, noRoad, noRoute, unavailable, denied, paused
        var failure: Bool {
            switch self {
            case .outside, .noRoad, .noRoute, .unavailable, .denied: return true
            default: return false
            }
        }
    }
    enum Speech: Sendable {
        case instruction(AtlasManeuvers.Cue), rerouted, arrived
    }

    let region: AtlasCatalog.Region
    let destination: GeoPoint
    let priority: AtlasRoutePriority
    private(set) var state = State.locating
    private(set) var path: AtlasDrivePath?
    private(set) var frame: AtlasProgress.Frame?
    private(set) var current: AtlasProgress.Fix?
    private(set) var request: AtlasDriveRequest?
    private(set) var speech: Speech?
    private(set) var revisions = 0
    // Later reports can renew the same costs without resetting the matcher.
    private(set) var trafficExpires: Date?
    // Session-only safety interlock. Expiry removes the overlay and prices,
    // but cannot authorize a new route across the last reported closure.
    private var lastClosures = Set<Int>()
    private(set) var closuresUnverified = false
    private var lastAttempt: Date?
    private var lastOrigin: GeoPoint?
    private var lastStamp: Date?
    private var lastProgress: Date?
    private var requiresFreshStart = true
    private var updatedPending = false

    init(region: AtlasCatalog.Region, destination: GeoPoint, priority: AtlasRoutePriority) {
        self.region = region
        self.destination = destination
        self.priority = priority
    }

    var next: AtlasManeuvers.Step? {
        guard state == .tracking, let frame else { return nil }
        return path?.directions.next(at: frame.along)
    }
    var distanceToNext: Double? {
        guard let next, let frame else { return nil }
        return max(0, next.at - frame.along)
    }

    /// Speed expires sooner than the eight-second position window. Never
    /// estimate it from route distance, camera interpolation or map matching.
    func liveSpeed(at now: Date) -> Double? {
        guard !state.failure, state != .paused, state != .uncertain, state != .arrived,
              let fix = current, (0..<3).contains(now.timeIntervalSince(fix.timestamp)),
              (0...65).contains(fix.speed) else { return nil }
        return fix.speed
    }

    func speedKPH(at now: Date) -> Int? {
        liveSpeed(at: now).map { Int(($0 * 3.6).rounded()) }
    }

    /// Include the current edge only while there is still road to travel on
    /// it. At a vertex the matcher may legitimately return the previous edge.
    var remainingVertex: Int {
        guard let plan = path?.plan, let frame else { return 0 }
        let next = frame.vertex + 1
        if let point = frame.matched, plan.path.indices.contains(next),
           AtlasRoutePlan.separation(plan.path[next], point) < 0.01 { return next }
        return frame.vertex
    }

    func trafficExpired(at now: Date) -> Bool {
        trafficExpires.map { now >= $0 } ?? false
    }

    /// Recalculate only when the remaining route's costs or permissions
    /// changed. Drop the old request, instructions and estimate together.
    /// A traffic change, unlike a noisy GPS deviation, needs no cooldown.
    @discardableResult
    mutating func updateTraffic(_ report: AtlasTrafficSnapshot?, now: Date) -> Bool {
        let snapshot = report.flatMap {
            $0.graph == region.graph_sha256 && $0.regionID == region.id && $0.fresh(at: now) ? $0 : nil
        }
        if let snapshot { lastClosures = Set(snapshot.closures.keys) }
        closuresUnverified = snapshot == nil && !lastClosures.isEmpty
        guard !requiresFreshStart, request == nil, state != .arrived,
              let plan = path?.plan else { return false }
        guard let snapshot else {
            trafficExpires = nil
            // Retain the detour and every turn. Returning to normal costs
            // must not direct the car through a previously closed road.
            guard plan.trafficExpires != nil else { return false }
            let restored = plan.restoringBaseline()
            guard path?.tracker.replaceTiming(seconds: restored.seconds,
                                               edgeSeconds: restored.segments.map(\.seconds), frame: &frame) == true else {
                path = nil
                suspend(.unavailable)
                return true
            }
            path?.plan = restored
            return false
        }
        let vertex = remainingVertex
        guard snapshot.affects(plan, from: vertex), vertex < plan.segments.count else {
            let observed = plan.hasTraffic(from: vertex) || !snapshot.closures.isEmpty
            trafficExpires = observed ? snapshot.expiresAt : nil
            return false
        }
        path = nil
        trafficExpires = nil
        updatedPending = false
        requiresFreshStart = true
        guard state == .tracking || state == .locating, let fix = current,
              (0...8).contains(now.timeIntervalSince(fix.timestamp)) else {
            suspend(.uncertain)
            return true
        }
        lastAttempt = nil
        begin(fix, now: now)
        return true
    }

    /// A request may fail under a restriction that is no longer valid.
    /// Retry once for the new generation, from a still-current observation.
    mutating func replaceCalculation(_ id: UUID, now: Date) {
        guard request?.id == id else { return }
        guard let fix = current, (0...8).contains(now.timeIntervalSince(fix.timestamp)) else {
            suspend(.uncertain)
            return
        }
        request = nil
        lastAttempt = nil
        begin(fix, now: now)
    }

    /// The matcher apportions each edge's own time at the projected fix.
    /// A moving car's clock must not drift on redraws between GPS samples.
    /// A stationary car has the same drive left, even as wall time advances.
    func arrival(at now: Date) -> AtlasDriveArrival? {
        guard state == .tracking, request == nil, path != nil, !trafficExpired(at: now),
              let fix = current, let frame, frame.state == .tracking, frame.matched != nil,
              frame.remainingSeconds.isFinite, frame.remainingMetres.isFinite else { return nil }
        let age = now.timeIntervalSince(fix.timestamp)
        guard (0...8).contains(age) else { return nil }
        let moving = fix.speed >= 0.8
        let seconds = max(0, frame.remainingSeconds - (moving ? age : 0))
        return AtlasDriveArrival(arrival: now.addingTimeInterval(seconds), remainingSeconds: seconds,
                                 remainingMetres: max(0, frame.remainingMetres))
    }

    mutating func suspend(_ cause: State = .paused) {
        guard state != .arrived else { return }
        request = nil
        current = nil
        speech = nil
        frame = nil
        lastProgress = nil
        lastAttempt = nil
        lastOrigin = nil
        updatedPending = false
        requiresFreshStart = true
        state = cause
    }

    mutating func resume() {
        guard state != .arrived else { return }
        suspend(.locating)
    }

    // Also use this when Core Location stops sending callbacks altogether.
    mutating func expire(now: Date) {
        guard state != .paused, state != .denied, state != .arrived, state != .outside,
              let stamp = current?.timestamp ?? lastProgress,
              !(0...8).contains(now.timeIntervalSince(stamp)) else { return }
        suspend(.uncertain)
    }

    mutating func consume(_ fix: AtlasProgress.Fix, now: Date) {
        speech = nil
        guard state != .arrived, state != .paused, state != .denied else { return }
        guard (0...8).contains(now.timeIntervalSince(fix.timestamp)) else {
            expire(now: now)
            return
        }
        if let lastStamp, fix.timestamp <= lastStamp { return }
        lastStamp = fix.timestamp
        guard fix.point.isValid, (1...20).contains(fix.accuracy), fix.speed.isFinite, fix.speed <= 65, fix.course.isFinite else {
            _ = path?.tracker.update(fix, now: now)
            current = nil
            frame = nil
            state = .uncertain
            return
        }
        guard region.contains(fix.point), region.contains(destination), !region.overview else {
            suspend(.outside)
            return
        }
        current = fix
        lastProgress = fix.timestamp
        if request != nil {
            state = revisions == 0 ? .calculating : .recalculating
            return
        }
        if requiresFreshStart || path == nil {
            begin(fix, now: now)
        } else {
            track(fix, now: now)
        }
    }

    private mutating func begin(_ fix: AtlasProgress.Fix, now: Date) {
        frame = nil
        speech = nil
        let moved = lastOrigin.map { AtlasRoutePlan.separation($0, fix.point) } ?? .infinity
        if let lastAttempt, now.timeIntervalSince(lastAttempt) < (moved > 60 ? 5 : 12) {
            if !state.failure { state = .deviating }
            return
        }
        requiresFreshStart = true
        guard AtlasRoutePlan.separation(fix.point, destination) > 4 else {
            // A fix coincident with the pin is not evidence of a completed drive.
            state = .noRoute
            return
        }
        request = AtlasDriveRequest(origin: fix, destination: destination, priority: priority)
        lastAttempt = now
        lastOrigin = fix.point
        state = revisions == 0 ? .calculating : .recalculating
    }

    mutating func complete(_ id: UUID, result: Result<AtlasDrivePath, Error>, now: Date) {
        guard let pending = request, pending.id == id else { return }
        request = nil
        speech = nil
        guard let fix = current, (0...8).contains(now.timeIntervalSince(fix.timestamp)),
              now.timeIntervalSince(pending.origin.timestamp) <= 12 else {
            suspend(.uncertain)
            return
        }
        switch result {
        case .success(let fresh):
            guard fresh.id == id, fresh.plan.source == .localCar,
                  fresh.plan.graph == region.graph_sha256, fresh.plan.startOffset <= 25,
                  fresh.plan.connects(pending.origin.point, destination),
                  fresh.plan.path.allSatisfy(region.contains) else { state = .unavailable; return }
            if closuresUnverified && fresh.plan.segments.contains(where: { lastClosures.contains($0.edge) }) {
                path = nil
                trafficExpires = nil
                state = .noRoute
                return
            }
            updatedPending = revisions > 0
            revisions += 1
            path = fresh
            trafficExpires = fresh.plan.trafficExpires
            requiresFreshStart = false
            track(fix, now: now)
        case .failure(let error):
            switch error as? AtlasRoutingError {
            case .outsideCoverage: state = .outside
            case .noRoad: state = .noRoad
            case .noRoute: state = .noRoute
            default: state = .unavailable
            }
        }
    }

    private mutating func track(_ fix: AtlasProgress.Fix, now: Date) {
        guard let sample = path?.tracker.update(fix, now: now) else { return }
        frame = sample
        switch sample.state {
        case .tracking:
            state = .tracking
            if let cue = path?.directions.update(along: sample.along, speed: fix.speed, now: now) {
                speech = .instruction(cue)
            } else if updatedPending {
                speech = .rerouted
            }
            updatedPending = false
        case .acquiring: state = .locating
        case .uncertain: state = .uncertain
        case .deviating: state = .deviating
        case .offRoute:
            state = .deviating
            if sample.shouldReroute { begin(fix, now: now) }
        case .arrived:
            state = .arrived
            speech = .arrived
        }
    }
}

/// One timestamp for the dashboard, map and maneuver card. The live speed
/// has its own shorter lifetime and does not require a road match.
struct AtlasDriveDisplay: Sendable {
    let state: AtlasDriveSession.State
    let active: Bool
    let estimate: AtlasDriveArrival?
    let remaining: [GeoPoint]
    let context: [GeoPoint]
    let fraction: Double?
    let next: AtlasManeuvers.Step?
    let distance: Double?
    let then: AtlasManeuvers.Step?
    let matched: GeoPoint?
    let speedKPH: Int?
    let traffic: SpectorTrafficOverlay?
    enum Source: Sendable { case base, observations, avoidingClosures }
    let source: Source
}

/// One transient value per visible guide. Never retain a request, complete
/// session, traffic store or previous matches. The dashboard itself is never
/// cached: speed, arrival, map validity and expiry use the current instant.
struct AtlasDriveProjection {
    private struct Match: Equatable {
        let path: UUID
        let vertex: Int
        let first: GeoPoint
    }

    private struct Report: Equatable {
        let revision: UUID
        let issued: Date
        let expires: Date
        let pricing: Date?
    }

    private var match: Match?
    private var report: Report?
    private(set) var remaining: [GeoPoint] = []
    private(set) var traffic: SpectorTrafficOverlay?
    private(set) var source = AtlasDriveDisplay.Source.base

    mutating func reset() {
        guard match != nil else { return }
        self = AtlasDriveProjection()
    }

    private mutating func clearTraffic() {
        report = nil
        traffic = nil
        source = .base
    }

    fileprivate mutating func update(path: AtlasDrivePath, vertex: Int, first: GeoPoint,
                                     report snapshot: AtlasTrafficSnapshot?, revision: UUID?,
                                     expires: Date?, now: Date) {
        let next = Match(path: path.id, vertex: vertex, first: first)
        let plan = path.plan
        if next != match {
            // A vertex alone is not a location. Within one segment the
            // first coordinate moves, and loops can visit a point twice.
            clearTraffic()
            match = next
            let line = plan.path
            if vertex + 1 >= line.count {
                remaining = []
            } else if vertex == 0 && first == line[0] {
                remaining = line
            } else {
                remaining = Array(line[vertex...])
                remaining[0] = first
            }
        }

        // AtlasTrafficStore publishes a new revision on installation and
        // withdrawal. A timer may also cross expiry without a new revision.
        guard let snapshot, let revision, snapshot.fresh(at: now), snapshot.graph == plan.graph else {
            clearTraffic()
            return
        }
        let token = Report(revision: revision, issued: snapshot.asOf, expires: snapshot.expiresAt,
                           pricing: expires)
        guard report != token else { return }
        report = token
        // Cache even a nil result. Sparse reports often cover no route edge.
        traffic = snapshot.overlay(for: plan, from: vertex, path: remaining, at: now)
        if expires != nil, plan.hasTraffic(from: vertex) { source = .observations }
        else if expires != nil, !snapshot.closures.isEmpty { source = .avoidingClosures }
        else { source = .base }
    }
}

extension AtlasDriveSession {
    func display(at now: Date, mapReady: Bool) -> AtlasDriveDisplay {
        var projection = AtlasDriveProjection()
        return display(at: now, mapReady: mapReady, report: nil, revision: nil, cache: &projection)
    }

    private func livePresentation(at now: Date, mapReady: Bool)
        -> (estimate: AtlasDriveArrival, path: AtlasDrivePath, frame: AtlasProgress.Frame,
            point: GeoPoint, step: AtlasManeuvers.Step)? {
        // arrival(at:) also checks the frame, current fix, eight-second
        // window, pending recalculation and traffic lifetime. A retained path
        // after suspension is useful to the session but is not a live route.
        guard mapReady, let estimate = arrival(at: now), let path, let frame,
              let point = frame.matched, point.isValid, frame.along.isFinite,
              frame.along >= 0, path.plan.metres.isFinite, path.plan.metres > 0,
              path.plan.segments.indices.contains(frame.vertex),
              path.plan.path.count == path.plan.segments.count + 1,
              let step = next, step.at.isFinite else { return nil }
        return (estimate, path, frame, point, step)
    }

    // Revalidate on touch. A GPS fix can expire after the control was drawn.
    // Following the car needs neither a copied route nor a new traffic layer.
    func followPosition(at now: Date, mapReady: Bool) -> (point: GeoPoint, distance: Double)? {
        guard let live = livePresentation(at: now, mapReady: mapReady) else { return nil }
        return (live.point, max(0, live.step.at - live.frame.along))
    }

    func display(at now: Date, mapReady: Bool, report: AtlasTrafficSnapshot?,
                 revision: UUID?, cache: inout AtlasDriveProjection) -> AtlasDriveDisplay {
        guard let (estimate, path, frame, point, step) = livePresentation(at: now, mapReady: mapReady) else {
            cache.reset()
            let status: State = state == .tracking ? .uncertain : state
            return AtlasDriveDisplay(state: status, active: false, estimate: nil, remaining: [],
                context: [], fraction: nil, next: nil, distance: nil, then: nil, matched: nil,
                speedKPH: mapReady && status != .uncertain ? speedKPH(at: now) : nil,
                traffic: nil, source: .base)
        }

        // The installed plan is validated by complete(). Its prefix may
        // include a loop or a road travelled twice. Never infer progress by
        // searching the path for the nearest occurrence of this coordinate.
        let line = path.plan.path
        let vertex = remainingVertex
        let first = vertex == frame.vertex ? point : line[vertex]
        let snapshot = report.flatMap { $0.regionID == region.id ? $0 : nil }
        cache.update(path: path, vertex: vertex, first: first, report: snapshot,
                     revision: revision, expires: trafficExpires, now: now)
        let gap = max(0, step.at - frame.along)
        let fraction = min(1, frame.along / path.plan.metres)
        let second = followingTurn(after: step, gap: gap, directions: path.directions)
        return AtlasDriveDisplay(state: .tracking, active: true, estimate: estimate, remaining: cache.remaining,
            context: line, fraction: fraction, next: step, distance: gap, then: second,
            matched: point, speedKPH: speedKPH(at: now), traffic: cache.traffic, source: cache.source)
    }

    /// A spoken cue is emitted once. The second line must survive subsequent
    /// samples right up to the first turn, then advance to the new pair.
    private func followingTurn(after step: AtlasManeuvers.Step, gap: Double,
                               directions: AtlasManeuvers) -> AtlasManeuvers.Step? {
        guard step.kind != .arrive, gap > 0, let fix = current else { return nil }
        if case .instruction(let cue) = speech, cue.step == step { return cue.then }
        // Same close and compound-turn distances as AtlasManeuvers.update.
        // next(at:) uses the next actual decision, not the next path vertex.
        let speed = fix.speed < 0 ? 10 : fix.speed
        guard gap <= max(24, min(180, 4.5 * speed)),
              let second = directions.next(at: step.at), second.kind != .arrive,
              second.id > step.id, second.at > step.at,
              second.at - step.at <= max(25, min(80, speed * 3)) else { return nil }
        return second
    }
}
