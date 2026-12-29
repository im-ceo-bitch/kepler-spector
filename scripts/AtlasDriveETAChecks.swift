import Foundation

/// Exercises the actual local graph, matcher, driving state and arrival clock.
/// The positions are interpolated GPS observations, never expected ETA values.
@main
enum AtlasDriveETAChecks {
    typealias Fix = AtlasProgress.Fix

    static func checkClock(_ id: String, offset: Int) -> Date {
        let clock = AtlasArrivalClock(regionID: id)!
        let utc = TimeZone(secondsFromGMT: 0)!
        let midnight = Date(timeIntervalSince1970: 1_798_761_600 - Double(offset))
        let before = midnight.addingTimeInterval(-120)
        let after = midnight.addingTimeInterval(60)
        precondition(clock.timeZone.secondsFromGMT(for: before) == offset)
        for (language, tomorrow) in [("en_US", "Tomorrow"), ("ru_RU", "Завтра"), ("ar_SA", "غدًا")] {
            let locale = Locale(identifier: language)
            let sameDay = clock.label(before, from: before, locale: locale, deviceZone: clock.timeZone)
            precondition(sameDay == nil)
            precondition(clock.label(after, from: before, locale: locale, deviceZone: clock.timeZone) == tomorrow)
            let different = clock.label(after, from: before, locale: locale, deviceZone: utc)!
            precondition(different.hasPrefix(tomorrow + " · ") && !different.contains("guide."))
            let distant = clock.day(after.addingTimeInterval(86_400), from: before, locale: locale)!
            precondition(distant != tomorrow && !distant.isEmpty)
            let displayed = clock.time(after, locale: locale)
            precondition(!displayed.isEmpty && !displayed.contains("guide."))
            if language == "ru_RU" { precondition(displayed.contains("00:01") || displayed.contains("0:01")) }
            print("\(id) \(language) \(different) \(displayed)")
        }
        return before
    }

    static func checkRegion(_ region: AtlasCatalog.Region, catalog: AtlasCatalog,
                            planner: AtlasRouting, from a: GeoPoint, to b: GeoPoint) async throws {
        let clock = AtlasArrivalClock(regionID: region.id)!
        let start = checkClock(region.id, offset: region.id == "uz-tashkent" ? 18_000 : 10_800)
        func sample(_ p: GeoPoint, _ index: Int, speed: Double = 0, accuracy: Double = 4) -> Fix {
            Fix(point: p, timestamp: start.addingTimeInterval(Double(index)), accuracy: accuracy,
                speed: speed, course: -1)
        }
        var trip = AtlasDriveSession(region: region, destination: b, priority: .time)
        trip.consume(sample(a, 0), now: start)
        precondition(trip.arrival(at: start) == nil && trip.state == .calculating)
        let request = trip.request!
        let result = try await request.calculate(planner: planner, catalog: catalog, region: region, language: "en")
        trip.complete(request.id, result: .success(result), now: start)
        precondition(trip.arrival(at: start) == nil)
        let plan = result.plan
        let first = plan.path[0]
        var tick = 1
        let waiting = sample(first, tick)
        trip.consume(waiting, now: waiting.timestamp)
        let now = waiting.timestamp
        let initial = trip.arrival(at: now)!
        precondition(abs(initial.remainingSeconds - plan.seconds) < 0.1)
        precondition(initial.remainingSeconds == trip.arrival(at: now.addingTimeInterval(3))!.remainingSeconds)
        precondition(clock.day(initial.arrival, from: now, locale: Locale(identifier: "ru")) == "Завтра")
        precondition(trip.arrival(at: now.addingTimeInterval(8)) != nil)
        precondition(trip.arrival(at: now.addingTimeInterval(8.001)) == nil)
        precondition(trip.arrival(at: now.addingTimeInterval(-1)) == nil)
        var drift = trip
        let parked = sample(GeoPoint(latitude: first.latitude + 0.00001, longitude: first.longitude), 2)
        drift.consume(parked, now: parked.timestamp)
        precondition(drift.arrival(at: parked.timestamp)?.remainingMetres == initial.remainingMetres)
        drift.consume(waiting, now: parked.timestamp)
        precondition(drift.current?.timestamp == parked.timestamp)
        let bad = sample(first, 3, accuracy: 60)
        drift.consume(bad, now: bad.timestamp)
        precondition(drift.arrival(at: bad.timestamp) == nil && drift.next == nil)
        var expired = trip
        expired.expire(now: now.addingTimeInterval(9))
        precondition(expired.state == .uncertain && expired.arrival(at: now) == nil)
        for state in [AtlasDriveSession.State.paused, .denied, .outside, .uncertain] {
            var copy = trip
            copy.suspend(state)
            precondition(copy.arrival(at: now) == nil)
        }
        // Persistent GPS fixes far from this road lead to a new generation.
        // Neither the old ETA nor late completion of that route may surface.
        var detour = trip
        let away = GeoPoint(latitude: first.latitude + 0.001, longitude: first.longitude - 0.001)
        for index in 12...17 where detour.request == nil {
            let miss = sample(away, index)
            detour.consume(miss, now: miss.timestamp)
            precondition(detour.arrival(at: miss.timestamp) == nil && detour.speech == nil)
        }
        precondition(detour.state == .recalculating)
        let newer = detour.request!
        detour.complete(request.id, result: .success(result), now: newer.origin.timestamp)
        precondition(detour.request?.id == newer.id && detour.arrival(at: newer.origin.timestamp) == nil)

        var count = 0, finalMinute = false, weighted = false
        var previous = initial
        for (index, edge) in plan.segments.enumerated() {
            let a = plan.path[index], b = plan.path[index+1]
            let positions = max(1, Int(ceil(edge.metres / 11)))
            for part in 1...positions {
                let fraction = Double(part) / Double(positions)
                let point = GeoPoint(latitude: a.latitude + fraction * (b.latitude - a.latitude),
                                     longitude: a.longitude + fraction * (b.longitude - a.longitude))
                tick += 1
                let fix = sample(point, tick, speed: edge.metres / Double(positions))
                trip.consume(fix, now: fix.timestamp)
                guard let estimate = trip.arrival(at: fix.timestamp) else {
                    precondition(trip.state != .tracking)
                    continue
                }
                count += 1
                let frame = trip.frame!
                precondition(abs(estimate.remainingSeconds - frame.remainingSeconds) < 0.001)
                precondition(estimate.remainingSeconds <= previous.remainingSeconds + 0.001)
                precondition(estimate.remainingMetres <= previous.remainingMetres + 0.001)
                let uniform = plan.seconds * estimate.remainingMetres / plan.metres
                weighted = weighted || abs(uniform - estimate.remainingSeconds) > 5
                finalMinute = finalMinute || estimate.remainingSeconds < 60
                if fix.speed > 1 && estimate.remainingSeconds > 4 {
                    let later = trip.arrival(at: fix.timestamp.addingTimeInterval(4))!
                    precondition(abs(later.arrival.timeIntervalSince(estimate.arrival)) < 0.001)
                    precondition(abs(later.remainingSeconds + 4 - estimate.remainingSeconds) < 0.001)
                }
                previous = estimate
            }
        }
        for _ in 0..<3 where trip.state != .arrived {
            tick += 1
            let stop = sample(plan.path.last!, tick)
            trip.consume(stop, now: stop.timestamp)
        }
        precondition(count > 100 && weighted && finalMinute)
        precondition(trip.state == .arrived && trip.arrival(at: trip.current!.timestamp) == nil)
        print("\(region.id): \(count) matched ETA samples, \(Int(initial.remainingSeconds.rounded())) seconds to arrival")
    }

    // Locally generated reports exercise the production graph checks and ETA
    // invalidation. Nothing is submitted to a server or bundled with the app.
    static func checkTraffic(_ region: AtlasCatalog.Region, catalog: AtlasCatalog, planner: AtlasRouting,
                             from a: GeoPoint, to b: GeoPoint) async throws {
        let initial = try await planner.carPlan(region: region, from: a, to: b, priority: .distance)
        let p = initial.plan.path[0]
        let start = Date()
        func feed(_ session: inout AtlasDriveSession, _ date: Date) {
            session.consume(Fix(point: p, timestamp: date, accuracy: 3, speed: 0, course: -1), now: date)
        }
        var trip = AtlasDriveSession(region: region, destination: b, priority: .distance)
        feed(&trip, start)
        let old = trip.request!
        let base = try await old.calculate(planner: planner, catalog: catalog, region: region, language: "en")
        trip.complete(old.id, result: .success(base), now: start)
        let now = start.addingTimeInterval(1)
        feed(&trip, now)
        let oldETA = trip.arrival(at: now)!
        let edge = base.plan.segments.dropFirst(3).max { $0.seconds < $1.seconds }!.edge
        let measured = base.plan.segments.first { $0.edge == edge }!
        let baseline = measured.metres * 3.6 / measured.seconds
        let routeEdges = Set(base.plan.segments.map(\.edge))
        let count = initial.policy.edgeCount
        let unrelated = (0..<count).first { !routeEdges.contains($0) }!
        func report(_ observed: [Int], seconds: Int, closed: [Int] = []) async throws -> AtlasTrafficSnapshot {
            let from = Int64(start.timeIntervalSince1970 * 1_000)
            let until = from + Int64(seconds * 1_000)
            let edges: [[String: Any]] = observed.map {
                ["edge_id": $0, "distinct_vehicles": 5, "baseline_speed_kmh": baseline,
                 "effective_speed_kmh": baseline/2, "speed_source": "fleet_probes"]
            }
            let closures: [[String: Any]] = closed.map {
                ["edge_id": $0, "source": "road_authority", "valid_from_ms": from, "valid_until_ms": until]
            }
            let object: [String: Any] = ["schema_version": 1, "graph_edges": count, "region": region.id,
                "graph_sha256": region.graph_sha256!, "as_of_ms": from, "expires_at_ms": until,
                "edges": edges, "closures": closures]
            let data = try JSONSerialization.data(withJSONObject: object)
            return try await planner.checkedTraffic(data, region: region, now: now)
        }
        let other = try await report([], seconds: 80, closed: [unrelated])
        precondition(!trip.updateTraffic(other, now: now) && trip.request == nil)
        let slow = try await report([edge], seconds: 90)
        precondition(trip.updateTraffic(slow, now: now))
        precondition(trip.state == .recalculating && trip.arrival(at: now) == nil)
        precondition(trip.path == nil && trip.next == nil && trip.speech == nil)
        let change = trip.request!
        trip.complete(old.id, result: .success(base), now: now)
        precondition(trip.request?.id == change.id)
        let updated = try await change.calculate(planner: planner, catalog: catalog, region: region,
                                                 language: "en", traffic: slow)
        trip.complete(change.id, result: .success(updated), now: now)
        let next = now.addingTimeInterval(1)
        feed(&trip, next)
        let slower = trip.arrival(at: next)!
        let delta = slower.remainingSeconds - oldETA.remainingSeconds
        precondition(updated.plan.trafficApplied && updated.plan.path == base.plan.path)
        precondition(delta > 0 && abs(delta - updated.plan.additionalSeconds) < 0.001)
        let renewed = try await report([edge], seconds: 110)
        precondition(!trip.updateTraffic(renewed, now: next))
        precondition(trip.trafficExpires == renewed.expiresAt && trip.path?.id == change.id)
        let overlay = renewed.overlay(for: updated.plan, from: 0, path: updated.plan.path, at: next)
        precondition(overlay?.drawing(for: updated.plan.path, now: next) != nil)
        precondition(overlay?.drawing(for: updated.plan.path, now: renewed.expiresAt) == nil)

        let blocked = base.plan.segments[base.plan.segments.count / 2].edge
        let closure = try await report([], seconds: 100, closed: [blocked])
        var closed = trip
        precondition(closed.updateTraffic(closure, now: next))
        precondition(closed.request?.destination == b && closed.arrival(at: next) == nil)
        precondition(closed.speech == nil && closed.next == nil && closed.path == nil)
        let detour = closed.request!
        var unsafe = closed
        unsafe.updateTraffic(nil, now: next)
        let crosses = try await detour.calculate(planner: planner, catalog: catalog, region: region, language: "en")
        unsafe.complete(detour.id, result: .success(crosses), now: next)
        precondition(unsafe.closuresUnverified && unsafe.state == .noRoute && unsafe.path == nil)
        precondition(unsafe.speech == nil && unsafe.arrival(at: next) == nil)
        var safe = closed
        let avoids = try await detour.calculate(planner: planner, catalog: catalog, region: region,
                                                language: "en", traffic: closure)
        safe.complete(detour.id, result: .success(avoids), now: next)
        precondition(!avoids.plan.segments.contains { $0.edge == blocked })
        for offset in [-3.0, -2.0, -1.0] { feed(&safe, closure.expiresAt.addingTimeInterval(offset)) }
        let oldStep = safe.next?.id
        let oldMatch = safe.frame?.matched
        precondition(!safe.updateTraffic(nil, now: closure.expiresAt))
        precondition(safe.closuresUnverified && safe.path?.plan.path == avoids.plan.path)
        precondition(safe.path?.id == detour.id && safe.next?.id == oldStep && safe.frame?.matched == oldMatch)
        precondition(safe.state == .tracking && safe.arrival(at: closure.expiresAt) != nil)
        let invalidated = closed.request!.id
        closed.replaceCalculation(invalidated, now: next)
        precondition(closed.request != nil && closed.request?.id != invalidated)
        closed.replaceCalculation(closed.request!.id, now: next.addingTimeInterval(9))
        precondition(closed.request == nil && closed.state == .uncertain)

        let expiry = renewed.expiresAt
        for offset in [-3.0, -2.0, -1.0] { feed(&trip, expiry.addingTimeInterval(offset)) }
        precondition(trip.arrival(at: expiry.addingTimeInterval(-1)) != nil)
        precondition(trip.arrival(at: expiry) == nil && !trip.updateTraffic(renewed, now: expiry))
        precondition(trip.request == nil && trip.path?.id == change.id && trip.state == .tracking)
        precondition(trip.trafficExpires == nil && !trip.path!.plan.trafficApplied && !trip.closuresUnverified)
        feed(&trip, expiry)
        precondition(abs(trip.arrival(at: expiry)!.remainingSeconds - oldETA.remainingSeconds) < 0.001)
        print("\(region.id) test traffic +\(Int(delta.rounded())) s, renewal, safe detour, stale closure protection and baseline recovery")
    }

    static func main() async throws {
        precondition(AtlasArrivalClock(regionID: "unknown") == nil)
        precondition(AtlasArrivalClock(regionID: "sa-national")?.timeZone == AtlasArrivalClock(regionID: "sa-riyadh-ruh")?.timeZone)
        let args = CommandLine.arguments
        let catalog = try AtlasCatalog(root: URL(fileURLWithPath: args[1], isDirectory: true))
        let planner = AtlasRouting(directory: URL(fileURLWithPath: args[2], isDirectory: true))
        func anchor(_ name: String) -> GeoPoint {
            let point = catalog.display.scenes.first { $0.id == name }!.center
            return GeoPoint(latitude: point[1], longitude: point[0])
        }
        for region in catalog.regions where !region.overview {
            let tashkent = region.id == "uz-tashkent"
            let from = anchor(tashkent ? "tashkent" : "riyadh")
            let to = tashkent ? GeoPoint(latitude: 41.2415535, longitude: 69.3619801) : anchor("ruh")
            try await checkRegion(region, catalog: catalog, planner: planner, from: from, to: to)
            try await checkTraffic(region, catalog: catalog, planner: planner, from: from, to: to)
        }
        print("PASS: destination clocks, edge-weighted ETA, stale GPS, stopped car, detour and arrival")
    }
}

