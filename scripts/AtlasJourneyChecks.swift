import Foundation

@main
struct AtlasJourneyChecks {
    static func main() async throws {
        let args = CommandLine.arguments
        let catalog = try AtlasCatalog(root: URL(fileURLWithPath: args[1], isDirectory: true))
        let planner = AtlasRouting(directory: URL(fileURLWithPath: args[2], isDirectory: true))
        var trip = AtlasJourney()
        var stops = [AtlasStop]()
        for city in catalog.regions where !city.overview {
            let uz = city.id == "uz-tashkent"
            let index = try AtlasIndex(catalog: catalog, region: city)
            let start = try await index.search(uz ? "Fidoiylar 29" : "Amr Bin Umaia Azzamri Road ٧٠٥٤")
            let end = try await index.search(uz ? "Tuzel 1 mavzesi 37a" : "Kingdom Tower Riyadh")
            guard let place = start.first, let target = end.first else { throw AtlasFailure.index }
            let a = try await index.inspect(place)
            let b = try await index.inspect(target)
            guard let door = a.doors.first, let origin = AtlasStop(a, door: door, region: city),
                  let dest = AtlasStop(b, door: nil, region: city) else { throw AtlasFailure.index }
            precondition(origin.doorID == door.id && origin.point == door.point && origin.point != a.place.point)
            precondition(AtlasStop(b, door: door, region: city) == nil)
            precondition(AtlasStop(a, door: nil, region: catalog.regions.first { $0.overview }!) == nil)
            stops.append(origin)
            trip.set(.start, origin)
            precondition(trip.end == nil && trip.route == nil && !trip.pending)
            trip.set(.end, origin)
            precondition(trip.problem == .tooClose && !trip.pending)
            trip.set(.end, dest)
            precondition(trip.pending)
            let previous = trip.revision
            trip.reverse()
            precondition(!trip.finish(.failure(AtlasRoutingError.budget), for: previous))
            precondition(trip.pending && trip.start == dest)
            trip.reverse()
            // Independent exhaustive snap + Dijkstra reference on the pinned releases.
            let timeMetres = uz ? [8447.224, 8649.556] : [13325.287, 8919.125]
            let shortMetres = uz ? [8178.523, 8310.397] : [10403.233, 8820.903]
            let shortSeconds = uz ? [1141.813, 1073.782] : [1045.422, 798.234]
            for direction in 0..<2 {
                let id = trip.revision
                let route = try await planner.plan(region: city, from: trip.start!.point, to: trip.end!.point)
                precondition(trip.finish(.success(route), for: id))
                precondition(!trip.pending && trip.route != nil)
                precondition(!trip.finish(.failure(AtlasRoutingError.noRoute), for: id))
                precondition(trip.frame(width: 0, height: 400) == nil)
                for (w,h) in [(320.0, 240.0), (393.0, 560.0)] {
                    let frame = trip.frame(width: w, height: h)!
                    let size = 512 * pow(2, frame.zoom)
                    precondition(city.contains(frame.center) && frame.zoom >= Double(city.minzoom))
                    for p in route.path + [origin.point, dest.point] {
                        let x = (p.longitude - frame.center.longitude) * size / 360
                        let y = (asinh(tan(p.latitude * .pi / 180)) - asinh(tan(frame.center.latitude * .pi / 180))) * size / (2 * .pi)
                        precondition(abs(x) < w / 2 && abs(y) < h / 2)
                    }
                }
                print(city.id, trip.start!.doorID == nil ? "return" : "outbound", place.id, target.id, Int(route.metres), "m")
                precondition(abs(route.metres - timeMetres[direction]) < 0.1)
                trip.prefer(.distance)
                precondition(trip.route == nil && trip.pending && trip.revision != id)
                precondition(!trip.finish(.success(route), for: id))
                let shorter = try await planner.plan(region: city, from: trip.start!.point, to: trip.end!.point,
                                                     priority: trip.priority)
                precondition(trip.finish(.success(shorter), for: trip.revision))
                precondition(abs(shorter.metres - shortMetres[direction]) < 0.1)
                precondition(abs(shorter.seconds - shortSeconds[direction]) < 0.1)
                precondition(shorter.metres <= route.metres && shorter.seconds > route.seconds)
                print("   distance mode", Int(shorter.metres), "m", Int(shorter.seconds), "s")
                trip.prefer(.time)
                trip.reverse()
                precondition(trip.route == nil)
            }
            let request = trip.revision
            let malformed = AtlasRoutePlan(path: [origin.point], metres: 100, seconds: 1, startOffset: 0, endOffset: 0)
            precondition(!trip.finish(.success(malformed), for: request) && trip.problem == .noRoute)
            trip.refresh()
            trip.finish(.failure(AtlasRoutingError.noRoad), for: trip.revision)
            precondition(trip.problem == .noRoad && trip.route == nil)
        }

        let removed = trip.revision
        trip = AtlasJourney()
        precondition(!trip.finish(.failure(AtlasRoutingError.noRoad), for: removed) && trip.empty)
        let json = """
        {"version":"pilot","manifest":{"schema_version":1,"graph_sha256":"stub","gazetteer_sha256":"fixture",
        "bounds":[46,24,47,25],"min_zoom":8,"max_zoom":16,"source":{"attribution":"fixture"}},
        "tilejson":"https://example.invalid/t","style_ar":"https://example.invalid/ar",
        "style_en":"https://example.invalid/en","labels_available":true}
        """
        let release = try JSONDecoder().decode(SpectorMapRelease.self, from: Data(json.utf8))
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let origin = try PassengerOrigin("https://example.invalid")
        func fixture(_ id: UUID, _ map: SpectorMapRelease) -> PassengerConnection {
            .init(origin: origin, code: "", sessionID: id, expires: now.addingTimeInterval(60),
                  fares: [.standard], driverSimulationEnabled: false, release: map)
        }
        let connection = fixture(UUID(), release)
        let scope = AtlasPassengerScope(connection)
        precondition(!scope.accepts(stops[0]) && scope.accepts(stops[1]))
        precondition(scope.current(connection, ready: true, now: now))
        precondition(!scope.current(nil, ready: true, now: now))
        precondition(!scope.current(connection, ready: false, now: now))
        precondition(!scope.current(connection, ready: true, now: connection.expires))
        precondition(!scope.current(fixture(UUID(), release), ready: true, now: now))
        var changed = connection
        changed.maps06 = PassengerConnection.directedVersion
        precondition(!scope.current(changed, ready: true, now: now))
        let other = try JSONDecoder().decode(SpectorMapRelease.self,
            from: Data(json.replacingOccurrences(of: "pilot", with: "changed").utf8))
        precondition(!scope.current(fixture(connection.sessionID, other), ready: true, now: now))
        print("PASS: search → entrance → route, reverse, fit, cancellation, invalidation and passenger scope.")
    }
}
