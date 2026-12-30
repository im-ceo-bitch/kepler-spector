import Foundation

#if !OFFLINE_CHECKS
@main
#endif
enum AtlasDriveChecks {
    typealias Fix = AtlasProgress.Fix

    static let epoch = Date(timeIntervalSince1970: 1_800_000_000)
    static func sample(_ point: GeoPoint, _ t: Int, _ speed: Double = 0, accuracy: Double = 4,
                       course: Double = -1) -> Fix {
        Fix(point: point, timestamp: epoch.addingTimeInterval(Double(t)), accuracy: accuracy, speed: speed, course: course)
    }
    static func hidden(_ display: AtlasDriveDisplay, state: AtlasDriveSession.State) {
        precondition(!display.active && display.state == state && display.estimate == nil)
        precondition(display.remaining.isEmpty && display.context.isEmpty && display.fraction == nil)
        precondition(display.traffic == nil && display.source == .base)
        precondition(display.next == nil && display.distance == nil && display.then == nil && display.matched == nil)
    }

    // Both arrays are alive for the entire comparison. Equal coordinates
    // alone wouldn't catch a new allocation on each clock or layout update.
    private static func sharesStorage<T>(_ a: [T], _ b: [T]) -> Bool {
        guard !a.isEmpty, a.count == b.count else { return false }
        return a.withUnsafeBufferPointer { lhs in
            b.withUnsafeBufferPointer { rhs in lhs.baseAddress == rhs.baseAddress }
        }
    }

    private static func checkProjection(_ trip: AtlasDriveSession, at now: Date) throws {
        let plan = trip.path!.plan
        let edge = plan.segments[trip.remainingVertex].edge
        let milliseconds = Int64(now.timeIntervalSince1970 * 1_000)
        func report(speed: Int) throws -> AtlasTrafficSnapshot {
            let item: [String: Any] = ["edge_id": edge, "distinct_vehicles": 4,
                "baseline_speed_kmh": 60, "effective_speed_kmh": speed, "speed_source": "fleet_probes"]
            let body: [String: Any] = ["schema_version": 1, "graph_edges": edge + 1,
                "region": trip.region.id, "graph_sha256": plan.graph!,
                "as_of_ms": milliseconds, "expires_at_ms": milliseconds + 4_000,
                "edges": [item], "closures": [Any]()]
            return try AtlasTrafficSnapshot(data: JSONSerialization.data(withJSONObject: body),
                region: trip.region, edgeCount: edge + 1, now: now, geometry: { _ in [] },
                acceptsSpeed: { id, baseline in id == edge && baseline == 60 })
        }
        let slow = try report(speed: 45)
        let heavy = try report(speed: 12)
        let first = UUID(), second = UUID()
        var cache = AtlasDriveProjection()
        let initial = trip.display(at: now, mapReady: true, report: slow, revision: first, cache: &cache)
        precondition(initial.speedKPH == 0 && initial.traffic?.spans.first?.kind == .slow)
        precondition(initial.traffic?.path == initial.remaining)
        let follow = trip.followPosition(at: now, mapReady: true)
        precondition(follow?.point == initial.matched && follow?.distance == initial.distance)
        let later = trip.display(at: now.addingTimeInterval(3), mapReady: true,
                                 report: slow, revision: first, cache: &cache)
        precondition(sharesStorage(initial.remaining, later.remaining))
        precondition(sharesStorage(initial.traffic!.spans, later.traffic!.spans))
        precondition(later.speedKPH == nil && later.matched == initial.matched)
        precondition(abs(later.estimate!.arrival.timeIntervalSince(initial.estimate!.arrival) - 3) < 0.001)

        // Same graph, times and geometry. A replacement must still repaint.
        let updated = trip.display(at: now.addingTimeInterval(3.1), mapReady: true,
                                   report: heavy, revision: second, cache: &cache)
        precondition(updated.traffic?.spans.first?.kind == .heavy)
        precondition(sharesStorage(updated.remaining, initial.remaining))
        let withdrawn = trip.display(at: now.addingTimeInterval(3.2), mapReady: true,
                                     report: nil, revision: second, cache: &cache)
        precondition(withdrawn.active && withdrawn.traffic == nil && cache.traffic == nil)
        let restored = trip.display(at: now.addingTimeInterval(3.9), mapReady: true,
                                    report: heavy, revision: second, cache: &cache)
        precondition(restored.traffic == updated.traffic)
        let expired = trip.display(at: heavy.expiresAt, mapReady: true,
                                   report: heavy, revision: second, cache: &cache)
        precondition(expired.active && expired.traffic == nil && cache.traffic == nil)
        precondition(sharesStorage(expired.remaining, initial.remaining))
        for (ready, age) in [(false, 0.0), (true, 8.01), (true, -0.1)] {
            let live = trip.display(at: now, mapReady: true, report: slow, revision: first, cache: &cache)
            precondition(live.traffic != nil)
            hidden(trip.display(at: now.addingTimeInterval(age), mapReady: ready,
                                report: slow, revision: first, cache: &cache), state: .uncertain)
            precondition(cache.remaining.isEmpty && cache.traffic == nil)
            precondition(trip.followPosition(at: now.addingTimeInterval(age), mapReady: ready) == nil)
        }
        print("PASS guidance projection: storage reuse, clock, map failure, replacement, expiry, withdrawal")
    }

    static func checkDisplay(_ trip: AtlasDriveSession, now: Date) {
        let display = trip.display(at: now, mapReady: true)
        precondition(display.speedKPH == trip.speedKPH(at: now))
        guard trip.state == .tracking else {
            hidden(display, state: trip.state)
            return
        }
        let plan = trip.path!.plan
        let frame = trip.frame!
        precondition(display.active && display.state == .tracking && display.matched == frame.matched)
        precondition(display.next == trip.next && display.distance == trip.distanceToNext)
        precondition(display.estimate?.arrival == trip.arrival(at: now)?.arrival)
        precondition(display.estimate?.remainingMetres == max(0, frame.remainingMetres))
        precondition(display.context == plan.path && (0...1).contains(display.fraction!))
        precondition(abs(display.fraction! * plan.metres - frame.along) < 0.001)
        let index = trip.remainingVertex
        if index + 1 < plan.path.count {
            let start = index == frame.vertex ? frame.matched : plan.path[index]
            precondition(display.remaining.first == start)
            precondition(display.remaining.dropFirst().elementsEqual(plan.path.dropFirst(index + 1)))
        } else {
            precondition(display.remaining.isEmpty)
        }
        if case .instruction(let cue) = trip.speech {
            precondition(cue.step == display.next && cue.then == display.then)
        }
        if let second = display.then {
            let step = display.next!
            precondition(second == trip.path!.directions.next(at: step.at) && second.kind != .arrive)
            precondition(second.id > step.id && second.at > step.at && second.at - step.at <= 80)
            precondition(display.distance! > 0 && display.distance! <= 180)
        }
    }

    static func feed(_ trip: inout AtlasDriveSession, _ fix: Fix) {
        trip.consume(fix, now: fix.timestamp)
        checkDisplay(trip, now: fix.timestamp)
        if trip.state != .tracking && trip.state != .arrived {
            precondition(trip.speech == nil && trip.next == nil)
        }
    }
    static func complete(_ trip: inout AtlasDriveSession, _ planner: AtlasRouting,
                         _ catalog: AtlasCatalog, expected: GeoPoint, checkExpiry: Bool = false) async throws {
        let request = trip.request!
        precondition(request.destination == expected && request.priority == trip.priority)
        let result = try await request.calculate(planner: planner, catalog: catalog, region: trip.region, language: "en")
        precondition(result.plan.source == .localCar && result.plan.connects(request.origin.point, expected))
        if checkExpiry {
            // Same graph, route and tracker. Only the lifetime of the traffic
            // report changes. Observe the exact boundary before the next tick.
            var priced = result
            priced.plan.trafficExpires = epoch.addingTimeInterval(15)
            var copy = trip
            copy.complete(request.id, result: .success(priced), now: request.origin.timestamp)
            for i in 1...14 { feed(&copy, sample(priced.plan.path[0], i)) }
            var cache = AtlasDriveProjection()
            let valid = copy.display(at: epoch.addingTimeInterval(14.99), mapReady: true,
                                     report: nil, revision: nil, cache: &cache)
            precondition(valid.active)
            hidden(copy.display(at: epoch.addingTimeInterval(15), mapReady: true,
                                report: nil, revision: nil, cache: &cache), state: .uncertain)
            precondition(cache.remaining.isEmpty)
            precondition(copy.followPosition(at: epoch.addingTimeInterval(15), mapReady: true) == nil)
            precondition(copy.state == .tracking && copy.path?.id == request.id)
        }
        trip.complete(UUID(), result: .success(result), now: request.origin.timestamp)
        precondition(trip.request?.id == request.id)
        trip.complete(request.id, result: .success(result), now: request.origin.timestamp)
        precondition(trip.request == nil && trip.path?.id == request.id)
        var paused = trip
        paused.suspend()
        paused.complete(request.id, result: .success(result), now: request.origin.timestamp)
        precondition(paused.state == .paused && paused.next == nil && paused.speech == nil)
        hidden(paused.display(at: request.origin.timestamp, mapReady: true), state: .paused)
    }

    // Feed only GPS positions, never the recorded answers of the replay engine.
    // Interpolate samples along individual edges. No skipped turn or fake connector.
    static func drive(_ trip: inout AtlasDriveSession, clock: Int) {
        let plan = trip.path!.plan
        var projection = AtlasDriveProjection()
        var testedSuffix = false
        var t = clock, accepted = 0, spoken = 0, frames = 0
        var heard = Set<String>()
        var previous = 0.0
        for (index, edge) in plan.segments.enumerated() {
            let a = plan.path[index], b = plan.path[index+1]
            let passes = max(1, Int(ceil(edge.metres / 11)))
            for i in 1...passes {
                t += 1
                let ratio = Double(i) / Double(passes)
                let point = GeoPoint(latitude: a.latitude + ratio * (b.latitude - a.latitude),
                                     longitude: a.longitude + ratio * (b.longitude - a.longitude))
                feed(&trip, sample(point, t, edge.metres / Double(passes)))
                frames += 1
                if trip.state == .tracking {
                    accepted += 1
                    precondition(trip.speedKPH(at: epoch.addingTimeInterval(Double(t))) == Int((edge.metres / Double(passes) * 3.6).rounded()))
                    precondition(trip.frame!.along >= previous - 0.1)
                    previous = trip.frame!.along
                    precondition(trip.frame!.remainingSeconds >= -0.001 && trip.next != nil)
                    // Replay real GPS fixes through one shared projection,
                    // including movement within a single long segment.
                    let now = epoch.addingTimeInterval(Double(t))
                    let view = trip.display(at: now, mapReady: true, report: nil,
                                            revision: nil, cache: &projection)
                    let vertex = trip.remainingVertex
                    if vertex + 1 < plan.path.count {
                        let first = vertex == trip.frame!.vertex ? trip.frame!.matched : plan.path[vertex]
                        precondition(view.remaining.count == plan.path.count - vertex && view.remaining.first == first)
                        if !testedSuffix && vertex > 0 {
                            let tick = trip.display(at: now.addingTimeInterval(0.5), mapReady: true,
                                                    report: nil, revision: nil, cache: &projection)
                            precondition(sharesStorage(tick.remaining, view.remaining))
                            precondition(tick.remaining.dropFirst().elementsEqual(plan.path.dropFirst(vertex + 1)))
                            testedSuffix = true
                        }
                    }
                }
                if case .instruction(let cue) = trip.speech {
                    precondition(heard.insert("\(cue.step.id)/\(cue.phase.rawValue)").inserted)
                    spoken += 1
                    for language in ["ar", "ru", "en"] {
                        let words = AtlasGuideText(locale: Locale(identifier: language))
                        let line = words.spoken(.instruction(cue))
                        precondition(!line.isEmpty && !line.contains("{") && !line.contains("guide."))
                    }
                }
                precondition(trip.request == nil, "Unexpected deviation on a real edge at \(index)")
            }
        }
        let last = plan.path.last!
        for _ in 0..<3 where trip.state != .arrived { t += 1; feed(&trip, sample(last, t)) }
        print("car \(trip.region.id) \(trip.priority) \(accepted)/\(frames) tracking, \(spoken) cue events, \(trip.state)")
        precondition(trip.state == .arrived && trip.frame?.remainingMetres == 0 && accepted * 10 > frames * 9 && spoken > 0)
        precondition(testedSuffix)
        hidden(trip.display(at: epoch.addingTimeInterval(Double(t)), mapReady: true,
                            report: nil, revision: nil, cache: &projection), state: .arrived)
        precondition(projection.remaining.isEmpty)
        precondition(trip.speedKPH(at: epoch.addingTimeInterval(Double(t))) == nil)
        feed(&trip, sample(last, t+1))
        precondition(trip.speech == nil && trip.state == .arrived)
    }

    static func checkSpeed(region: AtlasCatalog.Region, start: GeoPoint, destination: GeoPoint) {
        let accepted = AtlasDriveSpeed.measured
        precondition(accepted(20, 0.2) == 20 && accepted(0, 1.5) == 0)
        for sample in [-Double.infinity, -1, Double.nan, .infinity, 65.01] {
            precondition(accepted(sample, 0.1) == nil)
        }
        for error in [-Double.infinity, -1, Double.nan, .infinity, 1.51] {
            precondition(accepted(12, error) == nil)
        }
        var session = AtlasDriveSession(region: region, destination: destination, priority: .time)
        precondition(session.speedKPH(at: epoch) == nil)
        func reading(_ t: Double) -> Int? { session.speedKPH(at: epoch.addingTimeInterval(t)) }
        feed(&session, sample(start, 1, 20))
        precondition(reading(1) == 72 && reading(3.99) == 72 && reading(4) == nil && reading(0.9) == nil)
        feed(&session, sample(start, 2, 40.4))
        precondition(reading(2) == 145)
        feed(&session, sample(start, 1, 3))
        precondition(reading(2) == 145, "Out-of-order fix replaced speed")
        feed(&session, sample(start, 3, 0))
        precondition(reading(3) == 0)
        feed(&session, sample(start, 4, accepted(10, 12) ?? -1))
        precondition(reading(4) == nil && session.current != nil && session.request != nil)
        feed(&session, sample(start, 5, 12, accuracy: 21))
        precondition(reading(5) == nil)
        feed(&session, sample(start, 6, 10))
        precondition(reading(6) == 36)
        session.suspend()
        precondition(reading(6) == nil)
        print("PASS GPS speed: accuracy, km/h, zero, missing, stale, out of order, pause")
    }

    static func main() async throws {
        let turn = AtlasManeuvers.Step(id: 7, at: 1_000, kind: .left, road: nil, isUTurn: false, isExit: false)
        let ru = AtlasGuideText(locale: Locale(identifier: "ru"))
        for (value, unit) in [(200, "метров"), (1000, "один километр"), (2000, "километра"),
                              (13700, "километра"), (11000, "километров"), (21000, "километр")] {
            let line = ru.instruction(turn, in: Double(value))
            precondition(line.contains("налево") && line.contains(unit))
        }
        let ar = AtlasGuideText(locale: Locale(identifier: "ar-SA"))
        precondition(ar.instruction(turn, in: 2_000).contains("كيلومترين"))
        let args = CommandLine.arguments
        let catalog = try AtlasCatalog(root: URL(fileURLWithPath: args[1], isDirectory: true))
        try await checkRoutes(catalog, routing: URL(fileURLWithPath: args[2], isDirectory: true))
    }

    static func checkRoutes(_ catalog: AtlasCatalog, routing: URL, only: String? = nil) async throws {
        let planner = AtlasRouting(directory: routing, pack: catalog.pack)
        func anchor(_ name: String) -> GeoPoint {
            let p = catalog.display.scenes.first { $0.id == name }!.center
            return GeoPoint(latitude: p[1], longitude: p[0])
        }
        for name in ["sa-riyadh-ruh", "uz-tashkent"] where only == nil || only == name {
            let region = catalog.regions.first { $0.id == name }!
            let a = anchor(name == "uz-tashkent" ? "tashkent" : "riyadh")
            let b = name == "uz-tashkent" ? GeoPoint(latitude: 41.2415535, longitude: 69.3619801) : anchor("ruh")
            checkSpeed(region: region, start: a, destination: b)
            for mode in [AtlasRoutePriority.time, .distance] {
                var trip = AtlasDriveSession(region: region, destination: b, priority: mode)
                feed(&trip, sample(a, 1, accuracy: 90))
                precondition(trip.request == nil && trip.state == .uncertain)
                feed(&trip, sample(a, 2))
                let old = trip.request!
                trip.suspend()
                trip.complete(old.id, result: .failure(AtlasRoutingError.noRoad), now: sample(a, 3).timestamp)
                precondition(trip.state == .paused)
                trip.resume()
                feed(&trip, sample(a, 4))
                trip.expire(now: sample(a, 13).timestamp)
                precondition(trip.state == .uncertain && trip.request == nil)
                feed(&trip, sample(a, 14))
                try await complete(&trip, planner, catalog, expected: b)
                var stale = trip
                stale.expire(now: sample(a, 23).timestamp)
                precondition(stale.state == .uncertain && stale.next == nil && stale.current == nil)
                stale.suspend(.denied)
                feed(&stale, sample(a, 24))
                precondition(stale.state == .denied && stale.request == nil)
                stale.resume()
                feed(&stale, sample(GeoPoint(latitude: 0, longitude: 0), 25))
                precondition(stale.state == .outside && stale.request == nil)
                var poor = trip
                feed(&poor, sample(a, 15, accuracy: 21))
                precondition(poor.state == .uncertain && poor.current == nil)
                let route = trip.path!.plan
                let start = route.path[0], end = route.path[1]
                let x = (end.longitude-start.longitude) * cos(start.latitude * .pi / 180)
                let course = (360 + atan2(x, end.latitude-start.latitude) * 180 / .pi).truncatingRemainder(dividingBy: 360)
                let headingPath = try await planner.carPlan(region: region, from: start, to: b, priority: mode, course: course).plan
                let u = headingPath.path[0], v = headingPath.path[1]
                let angle = atan2((v.longitude-u.longitude) * cos(u.latitude * .pi / 180), v.latitude-u.latitude)
                precondition(cos(angle - course * .pi / 180) > 0.24)
                drive(&trip, clock: 14)
            }

            // Choose an actual nearby road not on the first path. Follow three
            // reliable samples there and require a new path to the original B.
            var detour = AtlasDriveSession(region: region, destination: b, priority: .time)
            feed(&detour, sample(a, 0))
            try await complete(&detour, planner, catalog, expected: b, checkExpiry: true)
            let plan = detour.path!.plan
            let start = plan.path[0]
            for i in 1...14 { feed(&detour, sample(start, i)) }
            precondition(detour.state == .tracking)
            let last = detour.current!.timestamp
            try checkProjection(detour, at: last)
            var cached = AtlasDriveProjection()
            let original = detour.display(at: last, mapReady: true, report: nil, revision: nil, cache: &cached)
            let loading = detour.display(at: last, mapReady: false)
            hidden(loading, state: .uncertain)
            precondition(loading.speedKPH == nil)
            let fresh = detour.display(at: last.addingTimeInterval(8), mapReady: true)
            precondition(fresh.active && fresh.speedKPH == nil)
            for age in [-0.1, 8.01] {
                let stale = detour.display(at: last.addingTimeInterval(age), mapReady: true)
                hidden(stale, state: .uncertain)
                precondition(stale.speedKPH == nil)
            }
            for state in [AtlasDriveSession.State.paused, .denied, .outside, .uncertain] {
                var copy = detour
                copy.suspend(state)
                hidden(copy.display(at: last, mapReady: true), state: state)
                copy.resume()
                hidden(copy.display(at: last, mapReady: true), state: .locating)
            }
            precondition(detour.display(at: last, mapReady: true).active)
            var side: GeoPoint?
            for d in [0.0007, -0.0007, 0.001, -0.001] {
                let candidate = GeoPoint(latitude: start.latitude + d, longitude: start.longitude - d)
                if let result = try? await planner.carPlan(region: region, from: candidate, to: b),
                   let point = result.plan.path.first, AtlasRoutePlan.separation(start, point) < 165,
                   plan.path.allSatisfy({ AtlasRoutePlan.separation($0, point) > 40 }) {
                    side = point
                    break
                }
            }
            guard let side else { throw AtlasRoutingError.noRoad }
            for i in 17...23 where detour.request == nil { feed(&detour, sample(side, i)) }
            precondition(detour.state == .recalculating && detour.request?.origin.point == side)
            var failed = detour
            let id = failed.request!.id
            let now = failed.request!.origin.timestamp
            failed.complete(id, result: .failure(AtlasRoutingError.noRoad), now: now)
            precondition(failed.state == .noRoad && failed.speech == nil && failed.next == nil)
            hidden(failed.display(at: now, mapReady: true), state: .noRoad)
            feed(&failed, sample(side, Int(now.timeIntervalSince(epoch)) + 1))
            precondition(failed.request == nil)
            try await complete(&detour, planner, catalog, expected: b)
            precondition(detour.revisions == 2 && detour.path!.plan.path != plan.path)
            feed(&detour, sample(side, Int(now.timeIntervalSince(epoch)) + 1))
            precondition(detour.state == .tracking)
            let resumedAt = detour.current!.timestamp
            let rerouted = detour.display(at: resumedAt, mapReady: true, report: nil, revision: nil, cache: &cached)
            precondition(rerouted.remaining != original.remaining)
            precondition(rerouted.remaining == detour.display(at: resumedAt, mapReady: true).remaining)
            print("Reroute \(name): \(plan.path.count) → \(detour.path!.plan.path.count) points, same destination")
        }
        print("PASS: private-car guidance, stale requests, denied, silence, arrival, real-road reroutes")
    }
}
