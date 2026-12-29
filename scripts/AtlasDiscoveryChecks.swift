import Foundation

@main
struct AtlasDiscoveryChecks {
    struct Fixtures: Decodable {
        struct Scene: Decodable {
            struct Group: Decodable {
                let id: String?
                let metres: Int?
                let counts: [Int]
            }
            let region: String
            let lat, lon: Double
            let groups: [String:Group]
        }
        let radii: [Int]
        let scenes: [String:Scene]
    }

    enum Failure: Error { case mismatch(String) }
    static func check(_ value: Bool, _ label: String) throws {
        if !value { throw Failure.mismatch(label) }
    }

    static func main() async throws {
        let data = try Data(contentsOf: URL(fileURLWithPath:"scripts/discovery_scenes.json"))
        let reference = try JSONDecoder().decode(Fixtures.self, from: data)
        try check(reference.radii == AtlasDiscoveryQuery.radii, "wrong radii")
        try check(AtlasDiscoveryKind.shortcut("قَهْوَة") == .coffee && AtlasDiscoveryKind.shortcut("Кофе") == .coffee &&
                  AtlasDiscoveryKind.shortcut("Coffee") == .coffee, "language shortcuts")
        try check(AtlasDiscoveryMarker.hit([(3,99)]) == .miss, "background")
        try check(AtlasDiscoveryMarker.hit([(12,4),(3,4),(4,30)]) == .choose([3,12]), "coincident points")
        try check(AtlasDiscoveryMarker.hit([(2,20),(1,10)]) == .open(1), "unique tap")
        for path in CommandLine.arguments.dropFirst() {
            let root = URL(fileURLWithPath: path, isDirectory: true)
            let catalog = try AtlasCatalog(root: root)
            var checks = 0
            for (key, scene) in reference.scenes.sorted(by: { $0.key < $1.key }) {
                let region = catalog.regions.first { $0.id == scene.region }!
                let index = try AtlasIndex(catalog: catalog, region: region)
                let search = AtlasDiscoverySearch(index: index)
                let center = GeoPoint(latitude: scene.lat, longitude: scene.lon)
                var input = AtlasDiscoveryQuery(center: center, language: region.language(for: "en"))
                let now = Date()
                func fix(_ age: TimeInterval, _ accuracy: Double, _ point: GeoPoint? = nil) -> AtlasDiscoveryQuery? {
                    input.usingFix(point ?? center, accuracy: accuracy, timestamp: now.addingTimeInterval(-age), now: now, region: region)
                }
                try check(fix(1,10) != nil && fix(60,500) != nil && fix(60.1,2) == nil && fix(-1,10) == nil &&
                          fix(1,-1) == nil && fix(0,.infinity) == nil && fix(0,501) == nil &&
                          fix(0,2,GeoPoint(latitude: 0, longitude: 0)) == nil, "fix limits")
                for (i, radius) in reference.radii.enumerated() {
                    input.radius = radius
                    for group in AtlasDiscoveryKind.allCases {
                        input.category = group
                        let start = Date()
                        let result = try await search.search(input)
                        let expected = scene.groups[group.rawValue]!
                        let count = expected.counts[i]
                        let label = "\(key) \(group) \(radius)"
                        try check(result.rows.count == count, "\(label) \(result.rows.count) vs \(count)")
                        try check(result.input == input && result.markers.count == min(12,count), label + " state")
                        if count > 0 {
                            try check(result.rows.first?.id == expected.id && result.rows.first?.metres == expected.metres, label + " nearest")
                        }
                        try check(Set(result.rows.map(\.id)).count == count, label + " duplicate ID")
                        try check(result.rows.allSatisfy { $0.distance <= Double(radius) && group.accepts($0.place.kind) }, label + " outside")
                        try check(zip(result.rows, result.rows.dropFirst()).allSatisfy { a,b in
                            a.distance == b.distance ? a.id < b.id : a.distance < b.distance
                        }, label + " ranking")
                        let zoom = result.zoom(width: 390, height: 596)
                        try check(zoom.isFinite && (9...18.5).contains(zoom), label + " zoom")
                        if group == .all {
                            print(key, radius, count, result.rows.first?.place.title ?? "none",
                                  "elapsed incl. checks (ms)", Int(Date().timeIntervalSince(start) * 1000))
                        }
                        checks += 1
                    }
                }
                if key == "ruh" {
                    input.category = .coffee
                    input.radius = 1000
                    input.text = "coffee costa"
                    let found = try await search.search(input)
                    try check(found.rows.first?.id == scene.groups["coffee"]?.id && found.rows.first?.metres == 141, "RUH words")
                    input.text = "Cotsa"
                    let typo = try await search.search(input)
                    try check(typo.rows.isEmpty && !typo.suggestions.isEmpty, "scoped suggestion")
                    input.text = typo.suggestions.first!
                    try check(try await search.search(input).rows.first?.id == scene.groups["coffee"]?.id, "repeat search")
                    input.text = "%_'"
                    try check(try await search.search(input).rows.isEmpty, "punctuation")
                    input.text = ""
                    input.category = .all
                    let a = try await search.search(input)
                    try check(a.rows[0].metres == 85 && a.rows[1].metres == 85 && a.rows[0].id == "way:80575197", "rounding before sort")
                    let card = try await index.inspect(a.rows[0].place)
                    try check(card.doors.isEmpty && card.place.title == "Terminal 1", "source identity")
                }
                if key == "riyadh" {
                    input.category = .food
                    input.radius = 3000
                    let result = try await search.search(input)
                    try check(result.rows.allSatisfy { $0.distance <= 3000 }, "rounded restaurant")
                    let edge = GeoPoint(latitude: region.bounds[1], longitude: region.bounds[0])
                    let next = input.recentered(edge)
                    try check(next.category == .food && next.radius == 3000 && next.anchor == .map, "search here")
                    try check(try await search.search(next).clipped, "edge")
                }
                for bad in [AtlasDiscoveryQuery(center: center, radius: 2),
                            AtlasDiscoveryQuery(center: .init(latitude: 0, longitude: 0)),
                            AtlasDiscoveryQuery(center: .init(latitude: .nan, longitude: scene.lon))] {
                    do { _ = try await search.search(bad); throw Failure.mismatch("invalid origin/radius") }
                    catch AtlasFailure.index {}
                }
                let cancel = Task { try await search.search(input) }
                cancel.cancel()
                do { _ = try await cancel.value; throw Failure.mismatch("cancellation") }
                catch is CancellationError {}
            }
            let overview = catalog.regions.first(where: \.overview)!
            let index = try AtlasIndex(catalog: catalog, region: overview)
            do { _ = try await index.discover(at: overview.anchor, radius: 1000); throw Failure.mismatch("overview") }
            catch AtlasFailure.index {}
            try check(checks == 156, "missing reference")
            print("PASS", checks, "discovery checks plus spelling, identity, pin overlaps, GPS restrictions, cancellation", path)
        }
    }
}
