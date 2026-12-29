import Foundation

// Read-only reference scenes. No routing output or simulated report is copied
// to the app. Compare every vertex, directed edge, span and closure symbol.
extension AtlasTrafficChecks {
    private struct Point: Decodable {
        let lat, lon: Double
        var point: GeoPoint { GeoPoint(latitude: lat, longitude: lon) }
    }
    private struct Scene: Decodable {
        struct Span: Decodable { let first, last: Int; let kind: String }
        struct Closure: Decodable { let geometry: [Point] }
        let origin, destination: Point
        let distance_m, driving_seconds, observed_m, additional_seconds: Double
        let edge_ids: [Int]
        let geometry, signs: [Point]
        let closures: [Closure]
        let spans: [Span]

        func check(_ plan: AtlasRoutePlan, _ paint: SpectorTrafficOverlay?, at now: Date) {
            func compare(_ actual: [GeoPoint], _ expected: [Point]) {
                precondition(actual.count == expected.count)
                for (a, b) in zip(actual, expected) {
                    precondition(AtlasRoutePlan.separation(a, b.point) < 0.001)
                }
            }
            precondition(plan.segments.map(\.edge) == edge_ids)
            compare(plan.path, geometry)
            precondition(abs(plan.seconds - driving_seconds) < 0.001 && abs(plan.metres - distance_m) < 0.001)
            precondition(abs(plan.observedMetres - observed_m) < 0.001 && abs(plan.additionalSeconds - additional_seconds) < 0.001)
            let lines = paint?.closures ?? []
            let colours = paint?.spans ?? []
            precondition(lines.count == closures.count && colours.count == spans.count)
            for (line, expected) in zip(lines, closures) { compare(line, expected.geometry) }
            for (span, expected) in zip(colours, spans) {
                precondition(span.first == expected.first && span.last == expected.last && span.kind.rawValue == expected.kind)
            }
            compare(paint?.drawing(for: plan.path, now: now)?.signs ?? [], signs)
        }
    }

    // Verify the original bytes with their own clock. Shift the entire time
    // window together for carPlan, which checks device time independently.
    static func replay08(_ directory: URL, planner: AtlasRouting, city: AtlasCatalog.Region,
                         a: GeoPoint, b: GeoPoint) async throws {
        let decoder = JSONDecoder()
        func load(_ name: String) throws -> Data {
            try Data(contentsOf: directory.appendingPathComponent(city.id + "-" + name + ".json"))
        }
        for name in ["base", "empty", "speeds", "opposite", "closed", "combined", "sealed"] {
            var report: AtlasTrafficSnapshot?
            let now = Date()
            if name != "base" {
                let raw = try load(name)
                var object = try JSONSerialization.jsonObject(with: raw) as! Object
                let start = object["as_of_ms"] as! Int64
                let fixed = Date(timeIntervalSince1970: Double(start) / 1000 + 1)
                let original = try await planner.checkedTraffic(raw, region: city, now: fixed)
                let delta = Int64(now.timeIntervalSince1970 * 1000) - 1_000 - start
                func shift(_ input: Object, _ keys: [String]) -> Object {
                    var output = input
                    for key in keys { output[key] = (input[key] as! Int64) + delta }
                    return output
                }
                object = shift(object, ["as_of_ms", "expires_at_ms"])
                object["closures"] = (object["closures"] as! [Object]).map { shift($0, ["valid_from_ms", "valid_until_ms"]) }
                let shifted = try await planner.checkedTraffic(data(object), region: city, now: now)
                precondition(shifted.closures == original.closures && shifted.speeds == original.speeds)
                report = shifted
            }
            for priority in [AtlasRoutePriority.time, .distance] {
                let plan: AtlasRoutePlan
                do {
                    plan = try await planner.carPlan(region: city, from: a, to: b, priority: priority, traffic: report).plan
                } catch AtlasRoutingError.noRoute where name == "sealed" { continue }
                precondition(name != "sealed" && plan.connects(a, b))
                func check(_ which: String, _ plan: AtlasRoutePlan, _ time: Date) throws {
                    let scene = try decoder.decode(Scene.self, from: load(which + "-" + priority.rawValue))
                    precondition(scene.origin.point == a && scene.destination.point == b)
                    scene.check(plan, report?.overlay(for: plan, from: 0, path: plan.path, at: time), at: time)
                }
                try check(name, plan, now)
                if name == "combined", let report {
                    try check("expired", plan.restoringBaseline(), report.expiresAt)
                }
            }
        }
        print("PASS Maps 08", city.id, "14 full scenes, both route priorities blocked when all exits close")
    }
}
