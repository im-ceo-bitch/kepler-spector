import Foundation

@main
struct AtlasRoutingChecks {
    static func point(_ x: Double, _ y: Double) -> GeoPoint {
        GeoPoint(latitude: y, longitude: x)
    }

    static func metres(_ a: GeoPoint, _ b: GeoPoint) -> Double {
        let x = (a.longitude - b.longitude) * cos((a.latitude + b.latitude) * .pi / 360)
        return hypot(x, a.latitude - b.latitude) * 111_195
    }

    static func rejects(_ planner: AtlasRouting, _ region: AtlasCatalog.Region, _ start: GeoPoint, _ end: GeoPoint,
                        _ reason: AtlasRoutingError) async throws {
        do {
            _ = try await planner.plan(region: region, from: start, to: end)
            preconditionFailure("Unexpected successful route")
        } catch let error as AtlasRoutingError {
            precondition(error == reason, "Unexpected error \(error), expected \(reason)")
        }
    }

    static func main() async throws {
        // A route with a missing bend still has two valid endpoints. Never
        // let that chord masquerade as the longer road announced by Spector.
        let shape = [point(46.700, 24.7), point(46.700, 24.701), point(46.701, 24.701)]
        let road = metres(shape[0], shape[1]) + metres(shape[1], shape[2])
        precondition(SpectorRoadGeometry.accepts(shape, metres: road))
        precondition(!SpectorRoadGeometry.accepts(shape, complete: false))
        precondition(!SpectorRoadGeometry.accepts(shape, pointCount: shape.count + 1))
        precondition(SpectorRoadGeometry.accepts(shape, complete: true, pointCount: shape.count))
        precondition(!SpectorRoadGeometry.accepts([shape[0], shape[2]], metres: road))
        precondition(!SpectorRoadGeometry.accepts([shape[0], point(.nan, 24.7), shape[2]]))
        precondition(!SpectorRoadGeometry.accepts(shape, inside: { $0 != shape[1] }))
        precondition(!SpectorRoadGeometry.accepts([shape[0], shape[0]]))
        precondition(!SpectorRoadGeometry.accepts([]))
        precondition(!SpectorRoadGeometry.accepts(shape, metres: .infinity))
        let dense = (0..<50_000).map { point(46.7 + Double($0) / 1e7, 24.7) }
        precondition(SpectorRoadGeometry.accepts(dense, metres: metres(dense.first!, dense.last!)))
        precondition(!SpectorRoadGeometry.accepts(dense + [shape[0]]))
        print("PASS: incomplete bend, invalid points, bounds, degenerate line, full 50000-vertex path")
        let args = CommandLine.arguments
        let display = URL(fileURLWithPath: args.count > 4 ? args[4] : "Spector/Resources/SpectorVision/display.json")
        let json = try JSONSerialization.jsonObject(with: Data(contentsOf: display))
        guard let root = json as? [String: Any], let routeThemes = root["route"] as? [String: Any] else {
            throw AtlasFailure.style
        }
        for dark in [false, true] {
            let paint = SpectorRoadPaint(dark: dark)
            let values: [String: Any] = [
                "border": String(format: "#%06x", paint.border), "line": String(format: "#%06x", paint.line),
                "outerWidth": paint.outerWidth, "width": paint.width
            ]
            guard let theme = routeThemes[dark ? "night" : "day"] as? NSDictionary,
                  theme.isEqual(to: values) else { throw AtlasFailure.style }
        }
        print("PASS: both route palettes and zoom curves match display.json")
        let catalog = try AtlasCatalog(root: URL(fileURLWithPath: args[1], isDirectory: true))
        let dir = URL(fileURLWithPath: args[2], isDirectory: true)
        let planner = AtlasRouting(directory: dir)
        let uz = catalog.regions[0], sa = catalog.regions[1]
        // Use Rust's initial plans as an independent reference. The actor
        // receives just the requested coordinates and its binary graph.
        let fixture = URL(fileURLWithPath: args[3])
        var samples: [(AtlasCatalog.Region, NavigationReplay)] = []
        for region in [uz, sa] {
            let clips = try NavigationReplay.load(region: region, from: fixture)
            for id in [NavigationReplay.Scenario.airport, .city, .detour] {
                guard let clip = clips.first(where: { $0.id == id }) else { throw NavigationReplay.Failure.invalid }
                samples.append((region, clip))
            }
        }
        let oybek = samples[1].1.destination.point, olaya = samples[4].1.destination.point
        let cityUZ = samples[1].1.origin.point, citySA = samples[4].1.origin.point
        var results: [AtlasRoutePlan] = []
        for (region, clip) in samples {
            let from = clip.origin.point, to = clip.destination.point, reference = clip.routes[0]
            let t = Date()
            let route = try await planner.plan(region: region, from: from, to: to)
            print(region.id, clip.id.rawValue, route.path.count, "points", Int(route.metres), "m", Int(route.seconds), "s",
                  Int(route.startOffset), Int(route.endOffset), "m offsets", Int(Date().timeIntervalSince(t) * 1000), "ms")
            precondition(reference.geometry.count == route.path.count)
            precondition(zip(route.path, reference.geometry).allSatisfy { metres($0.0, $0.1.point) < 0.05 })
            precondition(abs(reference.distance_m - route.metres) < 0.5)
            precondition(abs(reference.duration_s - route.seconds) < 1)
            precondition(abs(reference.origin_offset_m - route.startOffset) < 0.05)
            precondition(abs(reference.destination_offset_m - route.endOffset) < 0.05)
            precondition(route.path.count > 10 && route.path.allSatisfy(region.contains))
            precondition(route.metres > 2000 && route.metres < 80_000 && route.seconds > 60 && route.seconds < 8000)
            precondition(route.startOffset <= 80 && route.endOffset <= 80)
            precondition(abs(metres(from, route.path.first!) - route.startOffset) < 0.02)
            precondition(abs(metres(to, route.path.last!) - route.endOffset) < 0.02)
            let distance = zip(route.path, route.path.dropFirst()).reduce(0.0) { $0 + metres($1.0, $1.1) }
            precondition(abs(distance - route.metres) / route.metres < 0.01)
            results.append(route)
        }
        precondition(results[1].path != results[2].path.reversed() && results[4].path != results[5].path.reversed())
        // Both pins lie strictly inside directed edge 440529. It terminates
        // without legal successors and has no other roads within snap slack.
        let a = point(46.704170155, 24.83880765), b = point(46.705009345, 24.83737695)
        let portion = try await planner.plan(region: sa, from: a, to: b)
        precondition(portion.path.count == 2 && abs(portion.metres - 179.7534) < 0.001)
        precondition(portion.startOffset < 0.001 && portion.endOffset < 0.001)
        try await rejects(planner, sa, b, a, .noRoute)
        try await rejects(planner, sa, point(46.45375, 24.45375), citySA, .noRoad)
        let again = try await planner.plan(region: uz, from: cityUZ, to: oybek)
        precondition(again.path == results[1].path && again.metres == results[1].metres)
        try await rejects(planner, catalog.regions[2], olaya, citySA, .outsideCoverage)
        try await rejects(planner, uz, oybek, citySA, .outsideCoverage)
        try await rejects(planner, uz, oybek, point(.nan, 41.3), .outsideCoverage)
        try await rejects(planner, uz, oybek, oybek, .noRoute)
        try await rejects(planner, uz, oybek, point(69.09875, 41.16375), .noRoad)
        // The cached graph cannot bypass a new region pin.
        let altered = AtlasCatalog.Region(id: uz.id, bounds: uz.bounds, center: uz.center, minzoom: uz.minzoom,
            maxzoom: uz.maxzoom, locales: uz.locales, attribution: uz.attribution,
            archive_sha256: uz.archive_sha256, mbtiles_sha256: uz.mbtiles_sha256, graph_sha256: sa.graph_sha256)
        try await rejects(planner, altered, oybek, cityUZ, .unavailable)
        let scratch = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: scratch, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: scratch) }
        let damaged = AtlasRouting(directory: scratch)
        try await rejects(damaged, uz, oybek, cityUZ, .unavailable)
        let file = uz.id + ".sgr"
        var bytes = try Data(contentsOf: dir.appendingPathComponent(file))
        bytes[bytes.count-1] ^= 1
        try bytes.write(to: scratch.appendingPathComponent(file))
        try await rejects(damaged, uz, oybek, cityUZ, .unavailable)
        let cancelled = Task {
            withUnsafeCurrentTask { $0?.cancel() }
            return try await planner.plan(region: uz, from: oybek, to: cityUZ)
        }
        do {
            _ = try await cancelled.value
            preconditionFailure("Cancelled route was returned")
        } catch is CancellationError {}
        print("PASS: six Rust reference paths, directed partial segment, coverage, pins and cancellation")
    }
}
