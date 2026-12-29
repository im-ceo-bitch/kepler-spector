import Foundation

/// Artificial reports exercise the real installed graphs without a server,
/// vehicle identifiers, user locations or traffic data in the app bundle.
@main struct AtlasTrafficChecks {
    typealias Object = [String: Any]
    static func data(_ report: Object) throws -> Data {
        try JSONSerialization.data(withJSONObject: report, options: [.sortedKeys])
    }
    @MainActor static func main() async throws {
        let args = CommandLine.arguments
        let catalog = try AtlasCatalog(root: URL(fileURLWithPath: args[1], isDirectory: true))
        let planner = AtlasRouting(directory: URL(fileURLWithPath: args[2], isDirectory: true))
        let folder = URL(fileURLWithPath: args[3], isDirectory: true)
        let example = try Data(contentsOf: folder.appendingPathComponent("report.json"))
        let exampleCity = catalog.regions.first { $0.id == "sa-riyadh-ruh" }!
        let exampleTime = Date(timeIntervalSince1970: 1_800_000_001)
        let parsed = try await planner.checkedTraffic(example, region: exampleCity, now: exampleTime)
        precondition(parsed.closures[443805]?.count == 2 && parsed.speeds[34952]?.factor == 2)
        let eta = try JSONDecoder().decode(PassengerETA.self,
            from: Data(contentsOf: folder.appendingPathComponent("arrival.json")))
        precondition(eta.live_leg == "pickup" && eta.live_basis == "mixed" && eta.live_valid_until_ms == 1_800_000_007_000)
        print("PASS: product 08 examples decoded by real regional and passenger models")
        for bad in ["", "http://maps.invalid", "https://user@maps.invalid", "https://maps.invalid/private",
                    "https://maps.invalid?token=1", "https://maps.invalid#secret"] {
            precondition(AtlasTrafficPreview(environment: ["SPECTOR_TRAFFIC_ORIGIN": bad]) == nil)
        }
        let client = AtlasTrafficPreview(environment: ["SPECTOR_TRAFFIC_ORIGIN": "https://maps.invalid"])!
        let scenes = catalog.display.scenes
        func point(_ name: String) -> GeoPoint {
            let pair = scenes.first { $0.id == name }!.center
            return GeoPoint(latitude: pair[1], longitude: pair[0])
        }
        for (regionID, origin, destination, count) in [
            ("sa-riyadh-ruh", "riyadh", "ruh", 779231), ("uz-tashkent", "tashkent", "house", 543844)
        ] {
            let city = catalog.regions.first { $0.id == regionID }!
            let a = point(origin), b = point(destination)
            if FileManager.default.fileExists(atPath: folder.appendingPathComponent("maps08").path) {
                try await replay08(folder, planner: planner, city: city, a: a, b: b)
            }
            let wire = try client.request(for: city)
            precondition(wire.url?.absoluteString == "https://maps.invalid/v1/maps/traffic/\(regionID)/\(city.graph_sha256!).json")
            precondition(wire.httpMethod == "GET" && wire.httpBody == nil && !wire.httpShouldHandleCookies)
            precondition(wire.value(forHTTPHeaderField: "Authorization") == nil && wire.url?.query == nil)
            let base = try await planner.carPlan(region: city, from: a, to: b, priority: .distance).plan
            let fast = try await planner.carPlan(region: city, from: a, to: b).plan
            let now = Date()
            let stamp = Int64(now.timeIntervalSince1970 * 1000) - 1_000
            func sample(_ id: Int, _ speed: Int) -> Object {
                let segment = base.segments.first { $0.edge == id } ?? fast.segments.first { $0.edge == id }
                let speedLimit = segment.map { $0.metres * 3.6 / $0.seconds } ?? 60
                return ["edge_id": id, "distinct_vehicles": 3, "speed_source": "fleet_probes",
                        "baseline_speed_kmh": speedLimit,
                        "effective_speed_kmh": speedLimit * (Double(speed) / 60)]
            }
            func closure(_ id: Int) -> Object {
                ["edge_id": id, "source": "road_authority",
                 "valid_from_ms": stamp - 100, "valid_until_ms": stamp + 180_000]
            }
            let ids = base.segments.map(\.edge)
            let samples = [sample(ids[0], 60), sample(ids[2], 30), sample(ids[3], 30), sample(ids[6], 10)]
            let header: Object = ["region": regionID, "schema_version": 1, "graph_sha256": city.graph_sha256!,
                                  "graph_edges": count, "as_of_ms": stamp, "expires_at_ms": stamp + 120_000,
                                  "edges": samples, "closures": [Object]()]
            func report(_ extra: Object = [:]) -> Object { header.merging(extra) { _, new in new } }
            let value = try await planner.checkedTraffic(data(header), region: city, now: now)
            let weighted = try await planner.carPlan(region: city, from: a, to: b, priority: .distance, traffic: value).plan
            let extra = base.segments[2].seconds + base.segments[3].seconds + 5 * base.segments[6].seconds
            precondition(base.path == weighted.path && weighted.trafficApplied && !weighted.trafficClosures)
            precondition(abs(weighted.seconds - base.seconds - extra) < 0.00001)
            precondition(abs(weighted.additionalSeconds - extra) < 0.00001 && weighted.observedMetres < base.metres)
            precondition(value.affects(base, from: 0) && !value.affects(base, from: 7) && !value.affects(weighted, from: 0))
            let paint = value.overlay(for: weighted, from: 0, path: base.path, at: now)!
            precondition(paint.spans.map(\.kind) == [.flowing, .slow, .heavy] && paint.spans[1].last == 4)
            var tail = Array(base.path.dropFirst(2))
            tail[0] = .init(latitude: (tail[0].latitude + tail[1].latitude)/2,
                            longitude: (tail[0].longitude + tail[1].longitude)/2)
            let cut = value.overlay(for: weighted, from: 2, path: tail, at: now)!
            precondition(cut.spans.first == .init(first: 0, last: 2, kind: .slow))
            tail[0] = b
            precondition(value.overlay(for: weighted, from: 2, path: tail, at: now) == nil)
            precondition(value.overlay(for: weighted, from: 0, path: base.path, at: value.expiresAt) == nil)
            let blockedID = fast.segments[fast.segments.count/2].edge
            let blocked = report(["edges": [Object](), "closures": [closure(blockedID)]])
            let closed = try await planner.checkedTraffic(data(blocked), region: city, now: now)
            precondition(closed.affects(fast, from: 0) && closed.closureLines.count == 1)
            let detour = try await planner.carPlan(region: city, from: a, to: b, traffic: closed).plan
            precondition(detour.path != fast.path && detour.connects(a,b) && detour.trafficClosures)
            precondition(!detour.segments.contains { $0.edge == blockedID } && !detour.trafficApplied)
            let distanceDetour = try await planner.carPlan(region: city, from: a, to: b, priority: .distance, traffic: closed).plan
            precondition(!distanceDetour.segments.contains { $0.edge == blockedID })
            let opposite = try await planner.checkedTraffic(data(report(["edges": [Object](),
                "closures": [closure(ids[0] - 1)]])), region: city)
            precondition(!opposite.affects(base, from: 0))
            precondition(opposite.overlay(for: base, from: 0, path: base.path, at: now) == nil)
            let heavy = try await planner.checkedTraffic(data(report(["edges": [sample(blockedID, 2)]])), region: city)
            let adjusted = try await planner.carPlan(region: city, from: a, to: b, traffic: heavy).plan
            precondition(adjusted.path != fast.path || adjusted.seconds > fast.seconds)
            let unmodified = try await planner.carPlan(region: city, from: a, to: b).plan
            precondition(fast.path == unmodified.path && fast.seconds == unmodified.seconds)
            print(regionID, "static", fast.seconds, "avoiding", blockedID, detour.seconds,
                  "first observed", ids[0], "distance-mode delay", extra)
            var bad = [Object]()
            for changes: Object in [["schema_version": 2], ["region": "elsewhere"], ["graph_sha256": "stale"],
                                    ["graph_edges": count - 1], ["as_of_ms": stamp + 2000],
                                    ["expires_at_ms": stamp + 1000], ["expires_at_ms": stamp + 120_001],
                                    ["closures": [closure(ids[0])]], ["closures": [closure(count)]],
                                    ["edges": [samples[0], samples[0]]], ["edges": [sample(-1, 10)]],
                                    ["edges": [sample(count, 10)]], ["edges": [sample(1, 61)]],
                                    ["edges": [sample(1, 0)]], ["edges": Array(repeating: samples[0], count: 10001)]] {
                bad.append(report(changes))
            }
            for (key, invalid) in [("valid_from_ms", stamp + 1 as Any), ("valid_until_ms", stamp), ("source", "fleet_probes")] {
                var item = closure(blockedID)
                item[key] = invalid
                bad.append(report(["closures": [item]]))
            }
            for (key, invalid) in [("distinct_vehicles", 2 as Any), ("speed_source", "static_baseline"), ("baseline_speed_kmh", 150)] {
                var item = samples[0]
                item[key] = invalid
                bad.append(report(["edges": [samples[1], item]]))
            }
            for invalid in bad {
                do {
                    _ = try await planner.checkedTraffic(data(invalid), region: city, now: now)
                    fatalError("Accepted invalid report")
                } catch AtlasRoutingError.testFailed {}
            }
            let past = try await planner.checkedTraffic(data(report(["as_of_ms": stamp - 150_000,
                  "expires_at_ms": stamp - 60_000])), region: city, now: now.addingTimeInterval(-80))
            do {
                _ = try await planner.carPlan(region: city, from: a, to: b, traffic: past)
                fatalError("Used expired data")
            } catch AtlasRoutingError.testFailed {}
            var journey = AtlasJourney()
            journey.set(.start, AtlasStop(fix: a, accuracy: 1, timestamp: now, now: now, region: city, title: origin)!)
            journey.set(.end, AtlasStop(fix: b, accuracy: 1, timestamp: now, now: now, region: city, title: destination)!)
            let old = journey.revision
            precondition(journey.finish(.success(fast), for: old))
            precondition(journey.beginComparison(for: old))
            journey.compare(base, for: old)
            journey.refreshTimes(using: value)
            precondition(journey.refreshingTimes && journey.route?.path == fast.path)
            precondition(!journey.finish(.success(fast), for: old))
            journey.refreshTimes(using: closed)
            precondition(journey.route == nil && journey.pending)
            precondition(journey.finish(.success(detour), for: journey.revision))
            journey.retainDetour()
            precondition(journey.route?.path == detour.path && journey.route?.trafficExpires == nil)
            precondition(journey.start?.point == a && journey.end?.point == b)
            let store = AtlasTrafficStore()
            let newStamp = Int64(Date().timeIntervalSince1970 * 1000) - 5
            let short = try data(report(["as_of_ms": newStamp, "expires_at_ms": newStamp + 1_200,
                                         "edges": [Object](), "closures": [closure(blockedID)]]))
            let original = store.revision
            store.start(city, planner: planner) { short }
            for _ in 0..<60 where store.snapshot == nil { try await Task.sleep(nanoseconds: 10_000_000) }
            precondition(store.snapshot != nil && original != store.revision)
            let loaded = store.revision
            try await Task.sleep(nanoseconds: 1_350_000_000)
            precondition(store.snapshot == nil && store.revision != loaded && store.unavailable && store.withdrawn)
            store.start(city, planner: planner) { try? await Task.sleep(nanoseconds: 50_000_000); return short }
            store.stop()
            try await Task.sleep(nanoseconds: 100_000_000)
            precondition(store.snapshot == nil && store.regionID == nil && !store.unavailable && !store.withdrawn)
        }
        print("PASS: anonymous requests, weighted paths, exact closure detours, 21 rejection cases per city, clipping, expiry and stop")
    }
}
