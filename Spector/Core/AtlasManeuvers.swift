import Foundation

/// Geometry describes the chosen path. Only the road graph can tell a curve
/// from a decision point. All metadata must come from the same generation.
protocol AtlasManeuverTopology {
    var graph: String { get }
    var edgeCount: Int { get }
    func allows(_ edge: Int) -> Bool
    func roundabout(_ edge: Int) -> Bool
    func miniRoundabout(_ edge: Int) -> Bool
    func link(_ edge: Int) -> Bool
    func motorway(_ edge: Int) -> Bool
    func junction(_ edge: Int) -> Bool
}

extension AtlasMotorcarPolicy: AtlasManeuverTopology {}

/// Per-route decision list and spoken cue state. Construct a new value on each
/// accepted reroute. Muted guidance can still advance the cue state silently.
struct AtlasManeuvers: Sendable {
    typealias Kind = NavigationReplay.Maneuver

    struct Step: Sendable, Identifiable, Equatable {
        /// Path vertex at the decision, stable across label changes.
        let id: Int
        let at: Double
        let kind: Kind
        let road: String?
        let isUTurn: Bool
        let isExit: Bool
    }

    struct Cue: Sendable {
        let step: Step
        let phase: NavigationReplay.Cue
        let distance: Double
        let then: Step?
    }

    let steps: [Step]
    private var previousFix: Date?
    private var previousCue: Date?
    private var highWater = 0.0
    private var prepared = -1
    private var announced = -1

    /// Sections are display metadata only. A missing index has no effect on
    /// the decision points. A stale or incomplete section list is discarded.
    private static func names(_ sections: [AtlasRoadSection], count: Int) -> [String?] {
        var next = 0
        var names = [String?]()
        names.reserveCapacity(count)
        for item in sections {
            guard next == item.id, item.lastVertex > next, item.lastVertex <= count else { return [] }
            names += repeatElement(item.name, count: item.lastVertex - next)
            next = item.lastVertex
        }
        return next == count ? names : []
    }

    init(plan: AtlasRoutePlan, sections: [AtlasRoadSection], policy: some AtlasManeuverTopology) throws {
        try Task.checkCancellation()
        guard plan.source == .localCar, plan.graph == policy.graph,
              plan.segments.count + 1 == plan.path.count,
              SpectorRoadGeometry.accepts(plan.path, metres: plan.metres) else {
            throw AtlasRoutingError.unavailable
        }
        let count = plan.segments.count
        let names = Self.names(sections, count: count)
        var distance = 0.0
        var legs = [Leg]()
        legs.reserveCapacity(count)
        for (i, segment) in plan.segments.enumerated() {
            if i & 255 == 0 { try Task.checkCancellation() }
            let edge = segment.edge
            guard (0..<policy.edgeCount).contains(edge), policy.allows(edge), segment.metres.isFinite, segment.metres > 0,
                  abs(AtlasRoutePlan.separation(plan.path[i], plan.path[i + 1]) - segment.metres)
                      <= 0.1 + 0.01 * segment.metres else {
                throw AtlasRoutingError.unavailable
            }
            let branches = segment.branches.compactMap { point -> Double? in
                guard point.isValid, AtlasRoutePlan.separation(plan.path[i+1], point) > 0.5 else { return nil }
                return Self.direction(plan.path[i+1], point)
            }
            let leg = Leg(at: distance, bearing: Self.direction(plan.path[i], plan.path[i+1]),
                          name: names.isEmpty ? nil : names[i], branches: branches,
                          circle: policy.roundabout(edge), mini: policy.miniRoundabout(edge),
                          link: policy.link(edge), motorway: policy.motorway(edge),
                          choice: policy.junction(edge) || !branches.isEmpty)
            legs.append(leg)
            distance += segment.metres
        }
        guard abs(distance - plan.metres) < 0.01 else { throw AtlasRoutingError.unavailable }
        var moves = [Step]()
        for i in 1..<count {
            if i & 255 == 0 { try Task.checkCancellation() }
            let incoming = legs[i-1], outgoing = legs[i]
            func add(_ kind: Kind, exit: Bool = false, turnBack: Bool = false) {
                moves.append(Step(id: i, at: outgoing.at, kind: kind, road: outgoing.name,
                                  isUTurn: turnBack, isExit: exit))
            }

            // The circular way itself contains many bends and branches.
            // Never infer an exit number by counting geometric vertices.
            if incoming.circle != outgoing.circle {
                add(outgoing.circle ? .roundabout : .exit_roundabout)
                continue
            }
            guard !incoming.circle else { continue }
            if incoming.mini {
                add(.roundabout)
                continue
            }

            let angle = Self.delta(incoming.bearing, outgoing.bearing)
            let magnitude = abs(angle)
            let enteringRamp = !incoming.link && outgoing.link
            let motorwayExit = incoming.motorway && enteringRamp
            if magnitude >= 165 {
                add(angle < 0 ? .sharp_left : .sharp_right, turnBack: true)
                continue
            }
            // A ramp can start with an almost straight connector. For a
            // fork use the selected branch's position relative to its peers
            // instead of the sign of a tiny deflection from the approach.
            guard incoming.choice || motorwayExit else { continue }
            // A freeway exit on the right is not a left turn on the
            // through lane. Reserve fork cues for a real deflection or
            // a transition onto a connector.
            let forkThreshold = incoming.motorway && outgoing.motorway ? 14.0 : 7.0
            if magnitude <= 40 && (enteringRamp || magnitude >= forkThreshold) {
                let rivals = incoming.branches.map { Self.delta(incoming.bearing, $0) }
                    .filter { abs($0) <= 40 && abs($0 - angle) >= 3 }
                if !rivals.isEmpty {
                    let leftmost = rivals.allSatisfy { $0 > angle }
                    let rightmost = rivals.allSatisfy { $0 < angle }
                    if leftmost || rightmost {
                        add(leftmost ? .slight_left : .slight_right, exit: motorwayExit)
                        continue
                    }
                }
            }
            if motorwayExit && magnitude < 10 {
                add(.straight, exit: true)
                continue
            }
            // A language change or a missing name must never move a decision.
            // Suppress gentle curves if every competing branch turns away.
            guard magnitude >= (enteringRamp ? 10 : 35) else { continue }
            let kind: Kind
            switch magnitude {
            case ..<50: kind = angle < 0 ? .slight_left : .slight_right
            case ..<125: kind = angle < 0 ? .left : .right
            default: kind = angle < 0 ? .sharp_left : .sharp_right
            }
            add(kind, exit: motorwayExit)
        }
        moves.append(Step(id: count, at: plan.metres, kind: .arrive, road: legs.last?.name,
                          isUTurn: false, isExit: false))
        steps = moves
    }

    private struct Leg {
        let at, bearing: Double
        let name: String?
        let branches: [Double]
        let circle, mini, link, motorway, choice: Bool
    }

    private static func direction(_ a: GeoPoint, _ b: GeoPoint) -> Double {
        let east = (b.longitude - a.longitude) * cos((a.latitude + b.latitude) * .pi / 360)
        return atan2(east, b.latitude - a.latitude) * 180 / .pi
    }

    private static func delta(_ before: Double, _ after: Double) -> Double {
        let d = after - before
        return d > 180 ? d - 360 : d < -180 ? d + 360 : d
    }

    private func index(after along: Double) -> Int {
        var low = 0, high = steps.count
        while low < high {
            let mid = (low + high) / 2
            if steps[mid].at <= along { low = mid + 1 } else { high = mid }
        }
        return min(low, steps.count - 1)
    }

    func next(at along: Double) -> Step? {
        guard along.isFinite, along >= 0 else { return nil }
        return steps[index(after: along)]
    }

    /// Call only with trusted, matched fixes, in metres and metres/second.
    /// A cue is emitted at most once per phase and vertex, including when
    /// speed changes at a light or a GPS correction moves the match back.
    mutating func update(along: Double, speed: Double, now: Date) -> Cue? {
        guard along.isFinite, along >= 0, speed.isFinite, speed <= 70,
              now.timeIntervalSinceReferenceDate.isFinite,
              previousFix.map({ now > $0 }) ?? true else { return nil }
        previousFix = now
        guard along >= highWater else { return nil }
        highWater = along
        let index = index(after: along)
        let move = steps[index]
        guard move.id > announced else { return nil }
        let distance = move.at - along
        // Never issue a turn at or after the decision. Avoid debuting a
        // command that would finish speaking beyond it after a GPS gap.
        let v = speed < 0 ? 10 : speed
        guard distance > max(7, 1.8 * v) else {
            announced = move.id
            return nil
        }
        let since = previousCue.map { now.timeIntervalSince($0) } ?? .infinity
        guard since >= 3 else { return nil }
        let close = max(24, min(180, 4.5 * v))
        let early = max(95, min(650, (move.isExit ? 18 : 13) * v))
        let phase: NavigationReplay.Cue
        var follow: Step?
        if move.kind == .arrive {
            // Only the progress matcher can declare actual arrival.
            guard distance <= max(40, min(160, v * 6)) else { return nil }
            phase = .prepare
            announced = move.id
        } else if distance <= close {
            phase = .now
            announced = move.id
            if index + 1 < steps.count {
                let second = steps[index + 1]
                if second.kind != .arrive && second.at - move.at <= max(25, min(80, v * 3)) {
                    follow = second
                    announced = second.id
                }
            }
        } else {
            // Skip a late preparatory phrase if there would not be time
            // for the action cue before reaching the junction.
            guard move.id > prepared, distance <= early, distance >= close + max(15, v * 4) else { return nil }
            phase = .prepare
            prepared = move.id
        }
        previousCue = now
        return Cue(step: move, phase: phase, distance: distance, then: follow)
    }
}
