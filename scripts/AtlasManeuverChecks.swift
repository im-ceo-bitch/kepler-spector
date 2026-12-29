import Foundation

@main
enum AtlasManeuverChecks {
    // A topology with one directed edge per segment, used only by these
    // command-line tests. Real trips below use the pinned Spector policy.
    private struct Topology: AtlasManeuverTopology {
        var graph = "synthetic"
        let edgeCount = 100
        var denied: Set<Int> = []
        var choices: Set<Int> = []
        var circles: Set<Int> = []
        var minis: Set<Int> = []
        var ramps: Set<Int> = []
        var freeways: Set<Int> = []
        func allows(_ edge: Int) -> Bool { !denied.contains(edge) }
        func roundabout(_ edge: Int) -> Bool { circles.contains(edge) }
        func miniRoundabout(_ edge: Int) -> Bool { minis.contains(edge) }
        func link(_ edge: Int) -> Bool { ramps.contains(edge) }
        func motorway(_ edge: Int) -> Bool { freeways.contains(edge) }
        func junction(_ edge: Int) -> Bool { choices.contains(edge) }
    }

    static func point(_ x: Double, _ y: Double) -> GeoPoint {
        GeoPoint(latitude: y / 111_195, longitude: x / 111_195)
    }

    static func path(_ points: [GeoPoint]) -> AtlasRoutePlan {
        let segments = (0..<(points.count-1)).map { i in
            AtlasRoutePlan.Segment(edge: i, metres: AtlasRoutePlan.separation(points[i], points[i+1]))
        }
        let length = segments.reduce(0) { $0 + $1.metres }
        return AtlasRoutePlan(path: points, metres: length, seconds: length / 10,
                              startOffset: 0, endOffset: 0, source: .localCar, segments: segments, graph: "synthetic")
    }

    static func fixtures() throws {
        let ordinary = path([point(0,0), point(0,500), point(400,500), point(400,800)])
        let labelled: [AtlasRoadSection] = [
            .init(id: 0, lastVertex: 1, name: "أ", metres: 500),
            .init(id: 1, lastVertex: 2, name: "West", metres: 400),
            .init(id: 2, lastVertex: 3, name: "Восток", metres: 300)
        ]
        let graph = Topology(choices: [0,1])
        let base = try AtlasManeuvers(plan: ordinary, sections: labelled, policy: graph)
        precondition(base.steps.map(\.kind) == [.right, .left, .arrive])
        precondition(base.steps.map(\.road) == ["West", "Восток", "Восток"])
        precondition(base.steps.map(\.id) == [1,2,3])
        precondition(abs(base.steps[0].at - 500) < 0.1)
        precondition(base.next(at: .nan) == nil && base.next(at: -1) == nil)
        precondition(base.next(at: 0)?.kind == .right && base.next(at: 510)?.kind == .left)
        precondition(base.next(at: 901)?.kind == .arrive && base.next(at: ordinary.metres)?.kind == .arrive)
        let stale = try AtlasManeuvers(plan: ordinary, sections: Array(labelled.dropFirst()), policy: graph)
        precondition(stale.steps.allSatisfy { $0.road == nil } && stale.steps.map(\.kind) == base.steps.map(\.kind))

        let bends = try AtlasManeuvers(plan: ordinary, sections: labelled, policy: Topology())
        precondition(bends.steps.map(\.kind) == [.arrive])
        let back = path([point(0,0), point(0,500), point(-5,450)])
        let u = try AtlasManeuvers(plan: back, sections: [], policy: graph)
        precondition(u.steps[0].isUTurn && u.steps[0].kind == .sharp_left)
        let winding = path([point(0,0), point(0,900), point(10,910), point(-10,925), point(-50,925), point(-200,975)])
        let circle = try AtlasManeuvers(plan: winding, sections: [],
            policy: Topology(choices: [0,1,2,3], circles: [1,2,3]))
        precondition(circle.steps.map(\.kind) == [.roundabout, .exit_roundabout, .arrive])
        precondition(circle.steps.map(\.id) == [1,4,5])
        let within = try AtlasManeuvers(plan: ordinary, sections: [],
            policy: Topology(choices: [0,1], circles: [0,1]))
        precondition(within.steps.map(\.kind) == [.exit_roundabout, .arrive])
        let mini = try AtlasManeuvers(plan: ordinary, sections: [], policy: Topology(minis: [0]))
        precondition(mini.steps.map(\.kind) == [.roundabout, .arrive])
        var fork = path([point(0,0), point(0,500), point(15,600)])
        fork.segments[0].branches = [point(40,600)]
        let split = try AtlasManeuvers(plan: fork, sections: [], policy: Topology())
        precondition(split.steps[0].kind == .slight_left && !split.steps[0].isExit)
        fork.segments[0].branches = [point(0,600)]
        var through = path([point(0,0), point(0,500), point(2,600)])
        through.segments[0].branches = [point(20,600)]
        let highway = try AtlasManeuvers(plan: through, sections: [], policy: Topology(freeways: [0,1]))
        precondition(highway.steps.map(\.kind) == [.arrive])
        let exit = try AtlasManeuvers(plan: fork, sections: [], policy: Topology(ramps: [1], freeways: [0]))
        precondition(exit.steps[0].kind == .slight_right && exit.steps[0].isExit)
        let aroundSouth = path([point(-3,100), point(0,0), point(-3,-100)])
        let straight = try AtlasManeuvers(plan: aroundSouth, sections: [], policy: graph)
        precondition(straight.steps.map(\.kind) == [.arrive])

        func rejected(_ plan: AtlasRoutePlan, _ topology: Topology) {
            do {
                _ = try AtlasManeuvers(plan: plan, sections: [], policy: topology)
                preconditionFailure("Invalid maneuvers were accepted")
            } catch AtlasRoutingError.unavailable {} catch { preconditionFailure("Unexpected error \(error)") }
        }
        rejected(ordinary, Topology(denied: [1]))
        rejected(ordinary, Topology(graph: "other"))
        var wrong = ordinary
        wrong.source = .regional
        rejected(wrong, graph)
        wrong.source = .testMotorcar
        rejected(wrong, graph)
        wrong = ordinary
        wrong.segments.remove(at: 1)
        rejected(wrong, graph)
        wrong = ordinary
        wrong.segments.swapAt(0, 2)
        rejected(wrong, graph)
        wrong = ordinary
        wrong.segments[1] = .init(edge: 100, metres: ordinary.segments[1].metres)
        rejected(wrong, graph)
        wrong.segments[1] = .init(edge: 1, metres: .nan)
        rejected(wrong, graph)

        func now(_ seconds: Double) -> Date { Date(timeIntervalSinceReferenceDate: seconds) }
        var session = base
        precondition(session.update(along: 0, speed: 20, now: now(0)) == nil)
        precondition(session.update(along: 230, speed: 20, now: now(11)) == nil)
        let prepare = session.update(along: 250, speed: 20, now: now(12))
        precondition(prepare?.phase == .prepare && prepare?.step.id == 1 && prepare?.then == nil)
        precondition(session.update(along: 255, speed: 20, now: now(17)) == nil)
        precondition(session.update(along: 420, speed: 20, now: now(13)) == nil)
        let turn = session.update(along: 420, speed: 20, now: now(21))
        precondition(turn?.phase == .now && turn?.step.id == 1 && turn?.then == nil)
        precondition(session.update(along: 410, speed: 10, now: now(27)) == nil)
        precondition(session.update(along: 475, speed: 10, now: now(30)) == nil)
        precondition(session.update(along: 899, speed: 15, now: now(65)) == nil)
        precondition(session.update(along: 1154, speed: 10, now: now(85))?.phase == .prepare)
        precondition(session.update(along: 1160, speed: 10, now: now(92)) == nil)
        precondition(session.update(along: 1200, speed: 12, now: now(94)) == nil)
        var slow = base
        precondition(slow.update(along: 250, speed: 5, now: now(7)) == nil)
        precondition(slow.update(along: .nan, speed: 10, now: now(8)) == nil)
        precondition(slow.update(along: 400, speed: .nan, now: now(9)) == nil)
        precondition(slow.update(along: 400, speed: -1, now: now(10))?.phase == .prepare)
        precondition(slow.update(along: 460, speed: 10, now: now(11)) == nil)
        precondition(slow.update(along: 466, speed: 10, now: now(14))?.phase == .now)
        var close = try AtlasManeuvers(plan: path([point(0,0), point(0,100), point(18,100), point(18,240)]),
                                       sections: [], policy: graph)
        let pair = close.update(along: 60, speed: 10, now: now(1))
        precondition(pair?.phase == .now && pair?.step.kind == .right && pair?.then?.kind == .left)
        precondition(close.update(along: 101, speed: 3, now: now(12)) == nil)
        print("PASS: curves, branches, ramp exit, circle transitions, mini, reversal, denials, shape integrity and voice timing")
    }

    static func main() async throws {
        try fixtures()
        let args = CommandLine.arguments
        let catalog = try AtlasCatalog(root: URL(fileURLWithPath: args[1], isDirectory: true))
        let planner = AtlasRouting(directory: URL(fileURLWithPath: args[2], isDirectory: true))
        let clips = URL(fileURLWithPath: args[3])
        var plans = 0, turns = 0, roundabouts = 0, cues = 0, references = 0, anchors = 0
        for region in catalog.regions where !region.overview {
            let trips = try NavigationReplay.load(region: region, from: clips)
            var pairs = trips.map { ($0.id.rawValue, $0.origin.point, $0.destination.point) }
            if region.id == "sa-riyadh-ruh" {
                pairs.append(("RUH", pointAt(24.69065,46.67533), pointAt(24.9628409,46.7005984)))
                pairs.append(("Diriyah", pointAt(24.638916,46.7160104), pointAt(24.7483029,46.5717678)))
            } else {
                pairs.append(("Fidoiylar 29", pointAt(41.31058,69.27238), pointAt(41.2416695,69.3620807)))
                pairs.append(("entrance", pointAt(41.31058,69.27238), pointAt(41.2415535,69.3619801)))
            }
            for (label, a, b) in pairs {
                print("Checking", region.id, label)
                let (plan, policy) = try await planner.carPlan(region: region, from: a, to: b)
                let labels = try await AtlasRoadLabels.sections(for: plan, catalog: catalog, language: "en")
                var guide = try AtlasManeuvers(plan: plan, sections: labels, policy: policy)
                let noLabels = try AtlasManeuvers(plan: plan, sections: [], policy: policy)
                let steps = guide.steps
                precondition(steps.map(\.kind) == noLabels.steps.map(\.kind) && steps.map(\.id) == noLabels.steps.map(\.id))
                precondition(steps.last?.kind == .arrive && steps.last?.at == plan.metres && steps.count >= 2)
                precondition(steps.allSatisfy { (1..<plan.path.count).contains($0.id) })
                precondition(zip(steps, steps.dropFirst()).allSatisfy { $0.at < $1.at && $0.id < $1.id })
                // Reuse Rust's assertions only when the *whole* directed
                // path coincides. Access rules can change the legal route.
                if let clip = trips.first(where: { $0.id.rawValue == label }), let reference = clip.routes.first,
                   plan.path.count == reference.geometry.count,
                   zip(plan.path, reference.geometry).allSatisfy({ AtlasRoutePlan.separation($0, $1.point) < 0.05 }) {
                    references += 1
                    for move in reference.maneuvers where [.left,.right,.roundabout,.exit_roundabout].contains(move.kind) {
                        precondition(steps.contains { $0.kind == move.kind && abs($0.at - move.at_m) < 1 },
                                     "Missed Rust anchor on \(region.id) \(label) \(move.kind) at \(move.at_m)")
                        anchors += 1
                    }
                }
                let cumulative = plan.segments.reduce(into: [0.0]) { $0.append($0.last! + $1.metres) }
                for step in steps.dropLast() {
                    let incoming = plan.segments[step.id - 1], outgoing = plan.segments[step.id]
                    precondition(cumulative[step.id] == step.at)
                    precondition(step.kind != .roundabout || policy.roundabout(outgoing.edge) || policy.miniRoundabout(incoming.edge))
                    precondition(step.kind != .exit_roundabout || policy.roundabout(incoming.edge))
                    precondition(!step.isExit || policy.motorway(incoming.edge) && policy.link(outgoing.edge))
                    precondition(steps.last!.at > step.at)
                }
                var emitted = Set<String>()
                // The clock below is synthetic. It does not exercise audio, GPS or the UI.
                let metresPerSecond = 11.0
                for i in 0...Int(plan.metres / metresPerSecond) {
                    let along = Double(i) * metresPerSecond
                    let now = Date(timeIntervalSinceReferenceDate: Double(i))
                    if let cue = guide.update(along: along, speed: metresPerSecond, now: now) {
                        precondition(cue.step.at > along && cue.distance > 0 && cue.step == guide.next(at: along))
                        precondition(emitted.insert("\(cue.phase.rawValue):\(cue.step.id)").inserted)
                        if let then = cue.then {
                            precondition(then.id > cue.step.id && then.at > cue.step.at)
                            precondition(emitted.insert("now:\(then.id)").inserted)
                        }
                        cues += 1
                    }
                }
                print(region.id, label, Int(plan.metres.rounded()), "m", steps.count-1, "decisions", emitted.count, "spoken items")
                if ProcessInfo.processInfo.environment["SPECTOR_TRACE_MANEUVERS"] == "1" {
                    for s in steps {
                        print(Int(s.at.rounded()), s.id, s.kind.rawValue, s.isUTurn ? "U" : s.isExit ? "exit" : "", s.road ?? "-")
                    }
                }
                plans += 1
                turns += steps.count - 1
                roundabouts += steps.filter { $0.kind == .roundabout }.count
            }
        }
        precondition(plans == 10 && turns > 20 && roundabouts > 0 && cues > 0)
        precondition(references >= 3 && anchors >= 10)
        print("PASS:", anchors, "Rust turns and circle transitions within 1 m on", references, "identical shapes")
        print("PASS:", plans, "Spector car routes,", turns, "decisions,", roundabouts, "roundabouts,", cues, "synthetic cue events")
    }

    private static func pointAt(_ latitude: Double, _ longitude: Double) -> GeoPoint {
        GeoPoint(latitude: latitude, longitude: longitude)
    }
}
