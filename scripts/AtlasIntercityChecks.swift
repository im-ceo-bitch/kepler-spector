import Foundation
#if os(Linux)
import FoundationNetworking
#endif

@main
struct AtlasIntercityChecks {
    struct TestFailure: Error { let message: String }
    static func check(_ condition: Bool, _ message: String) throws {
        guard condition else { throw TestFailure(message: message) }
    }

    static func main() async throws {
        let root = URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true)
        let catalog = try AtlasCatalog(root: root)
        let planner = AtlasRouting(directory: URL(fileURLWithPath: CommandLine.arguments[2], isDirectory: true))
        let country = catalog.regions.first(where: \.overview)!
        let city = catalog.regions.first { $0.id == "sa-riyadh-ruh" }!
        let uz = catalog.regions.first { $0.id == "uz-tashkent" }!
        // Even a stale, unfiltered KAFD selection cannot seed a trip via an emergency exit.
        let site = AtlasPlace(id: "way:380080481", kind: "building", title: "KAFD", point: city.anchor, source: "test")
        for id in ["node:14074434138", "node:14074434140", "node:14085145726"] {
            let door = AtlasDoor(siteID: site.id, id: id, point: city.anchor, main: false, linked: true)
            let oldCard = AtlasSelection(place: site, doors: [door], nearby: [])
            try check((AtlasStop(oldCard, door: door, region: city) != nil) == (id == "node:14085145726"), "KAFD stale selection")
        }
        let sa = try AtlasIndex(catalog: catalog, region: country)
        let local = try AtlasIndex(catalog: catalog, region: city)
        let towns = AtlasDirectory(catalog: catalog, region: country, index: sa,
                                   allowRegionChange: false, includeSaudiTowns: true)
        let main = AtlasDirectory(catalog: catalog, region: city, index: local,
                                  allowRegionChange: false, includeSaudiTowns: true)
        func stop(_ query: String, _ id: String, _ dir: AtlasDirectory) async throws -> AtlasStop {
            let hits = try await dir.results(AtlasAddressQuery(text: query), near: dir.region.anchor)
            guard let hit = hits.first(where: { $0.place.id == id }) else {
                throw TestFailure(message: "missing \(id) \(query) \(hits.prefix(3).map(\.id))")
            }
            let index = hit.regionID == country.id ? sa : local
            let selection = try await index.inspect(hit.place)
            guard let stop = AtlasStop(selection, door: nil, region: index.region) else { throw AtlasFailure.index }
            return stop
        }
        let capital = try await stop("Riyadh", "n315358390", towns)
        let other = try await stop("Diriyah", "n1236703790", towns)
        let localCapital = try await stop("الرياض", "node:315358390", main)
        let localOther = try await stop("Эд-Диръия", "node:1236703790", main)
        for name in ["Эд-Диръия", "Diriyah", "الدرعية"] {
            for scope in [AtlasScope.cities, .all] {
                let ranked = try await main.results(AtlasAddressQuery(text: name, scope: scope), near: city.anchor)
                try check(ranked.first?.place.id == "node:1236703790" &&
                          ranked.contains(where: { $0.place.id == "n747667488" }) &&
                          !ranked.contains(where: { $0.place.id == "n1236703790" }), "town and village: " + name)
            }
        }
        let jeddah = try await stop("Jeddah", "n1933393717", main)
        try check(other.point == localOther.point && capital.point == localCapital.point, "two map releases")
        let passenger = AtlasDirectory(catalog: catalog, region: city, index: local, allowRegionChange: false)
        let excluded = try await passenger.results(AtlasAddressQuery(text:"Jeddah"), near: city.anchor)
        try check(excluded.allSatisfy { $0.regionID == city.id }, "no passenger escape")
        var trip = AtlasJourney()
        trip.set(.start, localCapital)
        trip.set(.end, other)
        try check(trip.start == localCapital && trip.end == other && trip.roadRegion(in: catalog) == city, "regional routing")
        let fast = try await planner.plan(region: city, from: capital.point, to: other.point)
        let short = try await planner.plan(region: city, from: capital.point, to: other.point, priority: .distance)
        try check(abs(fast.metres - 23440.240) < 0.01 && abs(short.metres - 21896.034) < 0.01, "reference")
        try await verifySections(fast, catalog: catalog)
        try await verifySections(short, catalog: catalog)
        let central = try await planner.plan(region: uz, from: uz.anchor, to: GeoPoint(latitude: 41.2415535, longitude: 69.3619801))
        try await verifySections(central, catalog: catalog)
        let revision = trip.revision
        try check(trip.finish(.success(fast), for: revision), "valid plan")
        try check(trip.beginComparison(for: revision), "prefetch")
        trip.prefer(.distance)
        try check(trip.route?.path == fast.path && trip.priority == .time, "wait for comparison")
        var cancelled = trip
        cancelled.compare(nil, for: revision)
        cancelled.retryComparison()
        try check(cancelled.revision != revision && cancelled.route?.path == fast.path &&
                  cancelled.beginComparison(for: cancelled.revision), "retry preserves primary")
        cancelled.compare(short, for: revision)
        try check(cancelled.alternative == nil && cancelled.comparing, "old retry ignored")
        cancelled.compare(short, for: cancelled.revision)
        try check(cancelled.alternative?.path == short.path && !cancelled.comparing, "retry completed")
        trip.compare(short, for: revision)
        try check(trip.alternative?.path == short.path && !trip.comparing, "both plans")
        trip.prefer(.distance)
        try check(trip.route?.path == short.path && trip.alternative?.path == fast.path && trip.revision == revision, "instant change")
        trip.prefer(.time)
        trip.reverse()
        try check(trip.alternative == nil && trip.route == nil && trip.pending, "no stale comparison")
        trip.compare(short, for: revision)
        try check(trip.alternative == nil && !trip.finish(.success(fast), for: trip.revision), "reversed geometry rejected")
        trip.reverse()
        try check(trip.finish(.success(fast), for: trip.revision), "retry")
        try check(trip.beginComparison(for: trip.revision), "retry comparison")
        trip.compare(fast, for: trip.revision)
        try check(trip.sameRoads && trip.alternative == nil, "no duplicate overlay")
        trip.remove(.end)
        try check(trip.start == localCapital && trip.route == nil && !trip.sameRoads, "removal")
        trip.set(.end, jeddah)
        try check(trip.fits(in: country) && !trip.fits(in: city) && !trip.fits(in: uz) &&
                  trip.roadRegion(in: catalog) == nil, "country not a road graph")
        trip.finish(.failure(AtlasRoutingError.outsideCoverage), for: trip.revision)
        try check(trip.route == nil && trip.problem == .outsideCoverage && trip.start == localCapital &&
                  trip.end == jeddah && trip.frame(width: 360, height: 420, includePinsOnly: true) != nil, "preserve unsnapped endpoints")
        try check(trip.frame(width: 360, height: 420) == nil, "no invented path")
        trip.set(.end, other)
        let now = Date()
        for (age, accuracy, valid) in [(0.0, 2.0, true), (60, 50, true), (61, 1, false), (-1, 2, false), (0, 51, false), (0, -1, false)] {
            let fix = AtlasStop(fix: localCapital.point, accuracy: accuracy, timestamp: now.addingTimeInterval(-age),
                                now: now, region: city, title: "GPS")
            try check((fix != nil) == valid, "location threshold")
        }
        try check(AtlasStop(fix: jeddah.point, accuracy: 5, timestamp: now, now: now, region: city, title:"GPS") == nil, "GPS region")
        try testPreview(trip, country: country, plan: fast)
        print("PASS Riyadh → Diriyah \(fast.metres)m \(fast.path.count) points / \(short.metres)m \(short.path.count) points")
        print("PASS national→detail, protected taxi scope, Jeddah unavailable, option cache, reversal, location, preview wire (synthetic)")
    }

    static func verifySections(_ plan: AtlasRoutePlan, catalog: AtlasCatalog) async throws {
        var invalid = plan
        invalid.graph = String(repeating:"0", count:64)
        do {
            _ = try await AtlasRoadLabels.sections(for: invalid, catalog: catalog, language:"en")
            throw TestFailure(message:"wrong label graph")
        } catch is AtlasFailure {}
        for code in ["en","ar","ru"] {
            let parts = try await AtlasRoadLabels.sections(for: plan, catalog: catalog, language: code)
            try check(parts.first?.id == 0 && parts.last?.lastVertex == plan.path.count - 1 && parts.contains { $0.name != nil },
                      "missing section endpoints")
            var merged = [GeoPoint]()
            for item in parts {
                let shape = item.path(in: plan)
                try check(shape.count >= 2 && item.metres > 0 && item.id == merged.count, "discontinuity")
                try check(AtlasJourney.viewport(paths: [shape], width: 350, height: 525) != nil, "section bounds")
                merged.append(contentsOf: shape.dropLast())
            }
            merged.append(plan.path.last!)
            try check(merged == plan.path && abs(parts.reduce(0) { $0 + $1.metres } - plan.metres) < 0.01, "section coverage")
            print("Sections", code, parts.count, parts.compactMap(\.name).prefix(3))
        }
    }

    static func testPreview(_ trip: AtlasJourney, country: AtlasCatalog.Region, plan: AtlasRoutePlan) throws {
        let pin = String(repeating: "1", count: 64)
        func client(_ base: String, _ digest: String) -> AtlasMotorcarPreview? {
            AtlasMotorcarPreview(environment: ["SPECTOR_CAR_ORIGIN": base, "SPECTOR_CAR_GRAPH_SHA256": digest])
        }
        let origin = "https://fixture.invalid"
        for base in ["http://fixture.invalid", origin+"/path", origin+"?auth=abc", "https://user@fixture.invalid"] {
            try check(client(base, pin) == nil, "unsafe origin")
        }
        try check(client(origin, "xyz") == nil && AtlasMotorcarPreview(environment: [:]) == nil, "test opt-in")
        let service = client(origin, pin)!
        let query = try service.request(for: trip, country: country)
        let wire = try service.prepare(query)
        let body = try JSONSerialization.jsonObject(with: wire.httpBody!) as! [String:Any]
        try check(Set(body.keys) == ["request_id","graph_sha256","profile","from","to","priority"] &&
                  wire.value(forHTTPHeaderField:"Authorization") == nil && wire.httpMethod == "POST" &&
                  wire.url?.absoluteString == origin + "/v1/maps/motorcar/route", "anonymous body")
        let segments = zip(plan.path, plan.path.dropFirst()).map { Int((AtlasRoutePlan.separation($0.0,$0.1) * 1000).rounded()) }
        let points = plan.path.map { ["lat":$0.latitude, "lon":$0.longitude] }
        // This exercises the decoder using the real shape under a synthetic
        // envelope. No claim about motorcar access is derived from this test.
        let row: [String:Any] = ["profile":query.profile, "request_id":query.request_id, "status":"ok",
            "graph_sha256":pin, "priority":query.priority, "geometry_complete":true,
            "geometry":points, "geometry_point_count":points.count, "segment_distance_mm":segments,
            "distance_m":Double(segments.reduce(0,+))/1000, "driving_seconds":plan.seconds]
        func decode(_ object: [String:Any]) throws -> AtlasRoutePlan {
            try service.decode(JSONSerialization.data(withJSONObject: object), for: query, country: country)
        }
        let success = try decode(row)
        var journey = trip
        try check(success.path == plan.path && success.source == .testMotorcar, "full path")
        try check(!journey.acceptTest(success, request: UUID(), preference: .time), "stale test")
        try check(journey.acceptTest(success, request: journey.revision, preference: .time), "test selection")
        try check(!journey.beginComparison(for: journey.revision), "never mix profiles")
        for key in row.keys {
            var bad = row
            bad[key] = nil
            do { _ = try decode(bad); throw TestFailure(message: "accepted missing " + key) }
            catch is AtlasRoutingError {}
        }
        let changes: [(String,Any)] = [
            ("graph_sha256",String(repeating:"0",count:64)), ("profile","regional-taxi-mapped-v2"), ("priority","distance"),
            ("request_id","wrong"), ("geometry_complete",false), ("geometry_point_count",points.count-1),
            ("segment_distance_mm",Array(segments.dropLast())), ("geometry",Array(points.reversed())),
            ("distance_m",20), ("driving_seconds",0), ("geometry",Array(points.dropFirst())),
            ("geometry",[points.first!,points.last!]), ("status","no_route"), ("status","outside_coverage")]
        for (key, value) in changes {
            var bad = row
            bad[key] = value
            do { _ = try decode(bad); throw TestFailure(message: "accepted invalid " + key) }
            catch is AtlasRoutingError {}
        }
        var gap = row
        var broken = points
        broken.remove(at: 16)
        gap["geometry"] = broken
        gap["geometry_point_count"] = broken.count
        var missing = segments
        missing.remove(at: 16)
        gap["segment_distance_mm"] = missing
        do { _ = try decode(gap); throw TestFailure(message: "accepted a missing bend") }
        catch is AtlasRoutingError {}
    }
}
