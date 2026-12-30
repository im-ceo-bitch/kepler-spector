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

    static func checkMarkerRows(_ page: AtlasSearchPage, places: [AtlasPlace]) throws {
        try check(page.rows.map(\.place) == places, "list preserves the directory's ordering")
        let markers = page.markers
        try check(markers.count == min(12, places.count), "only the first twelve rows have map numbers")
        for (index, marker) in markers.enumerated() {
            try check(marker.number == index + 1 && marker.place == places[index] &&
                      page.markerRow(index + 1)?.place == marker.place, "map and list agree on the place")
        }
        for number in [Int.min, -1, 0, markers.count + 1, 13, Int.max] {
            try check(page.markerRow(number) == nil, "ignore invalid or unassigned map numbers")
        }
        let invalidSizes: [(Double, Double)] = [(0, 596), (390, -1), (.infinity, 596), (390, .nan)]
        for (width, height) in invalidSizes {
            try check(page.viewport(width: width, height: height) == nil, "ignore invalid layout size")
        }
    }

    // Reuse the real 1 km Riyadh coffee results once per pack. The thirteenth
    // place can be restored from the list without creating a thirteenth marker.
    static func checkSearchPages(_ coffee: AtlasDiscoveryResult, directory: AtlasDirectory) async throws {
        let region = directory.region
        let center = coffee.input.center
        let nearby = AtlasSearchPage(nearby: coffee)
        guard let unnumbered = coffee.rows.dropFirst(12).first,
              let fit = nearby.viewport(width: 390, height: 596) else {
            throw Failure.mismatch("missing Riyadh coffee list or viewport")
        }
        try checkMarkerRows(nearby, places: coffee.rows.map(\.place))
        try check(nearby.canMap(in: region) && nearby.markers == coffee.markers &&
                  fit.center == center && fit.zoom == coffee.zoom(width: 390, height: 596),
                  "nearby map fits the original circle and marker set")
        let chosen = nearby.selecting(unnumbered.place.id)
        try check(chosen.id == nearby.id && nearby.selectedID == nil && chosen.selecting(nil).selectedID == nil,
                  "selection updates a copy of the same page")
        let arabic = chosen.translated("ar")
        var expected = coffee.input
        expected.language = "ar"
        try check(arabic.nearby?.input == expected && arabic.selectedID == unnumbered.place.id &&
                  arabic.rows.map(\.distance) == coffee.rows.map(\.distance),
                  "language change retains nearby filters, distances and the list-only selection")
        try checkMarkerRows(arabic, places: coffee.rows.map { $0.place.localized("ar") })

        func page(_ query: AtlasAddressQuery) async throws -> AtlasSearchPage {
            let matches = try await directory.results(query, near: center)
            return AtlasSearchPage(query: query, origin: center, matches: matches, suggestions: [])
        }
        let districts = try await page(AtlasAddressQuery(scope: .areas))
        guard let matches = districts.address?.matches, matches.count > 12,
              let viewport = districts.viewport(width: 390, height: 596),
              let bounds = AtlasJourney.viewport(paths: [matches.prefix(12).map(\.place.point)],
                                                 width: 390, height: 596) else {
            throw Failure.mismatch("missing Riyadh districts or directory viewport")
        }
        try checkMarkerRows(districts, places: matches.map(\.place))
        try check(districts.canMap(in: region) && viewport.center == bounds.center &&
                  viewport.zoom == min(17.5, bounds.zoom), "only mapped directory rows affect framing")

        let area = try await page(AtlasAddressQuery(text: "Al Olaya", scope: .areas))
        guard let olaya = area.address?.matches.first(where: { $0.place.id == "node:1236703726" }) else {
            throw Failure.mismatch("missing Al Olaya district")
        }
        let translated = area.selecting(olaya.place.id).translated("ar")
        let selected = translated.rows.first { $0.place.id == translated.selectedID }
        try check(translated.selectedID == olaya.place.id && selected?.place.title == "العليا" &&
                  translated.address?.query.text == "Al Olaya" && translated.address?.query.language == "ar" &&
                  translated.origin == center, "restore a translated result by its raw place ID")

        let mixed = try await page(AtlasAddressQuery(scope: .cities))
        let regions = Set(mixed.address?.matches.map(\.regionID) ?? [])
        try check(regions.contains(region.id) && regions.contains("sa-national") && !mixed.canMap(in: region),
                  "a mixed-release city list cannot become map markers")
        let streets = try await page(AtlasAddressQuery(text: "Amr Bin Umaia", scope: .streets))
        try check(streets.rows.contains { $0.place.hasStreetNumber } && !streets.canMap(in: region),
                  "a street group is not a house pin")
        let houses = try await page(AtlasAddressQuery(scope: .houses, number: "7054",
                                                     streetName: "Amr Bin Umaia Azzamri Road"))
        try check(houses.canMap(in: region) && houses.markerRow(1)?.place.id == "way:330086856",
                  "an explicit house can be mapped")
        try checkMarkerRows(houses, places: houses.address?.matches.map(\.place) ?? [])
        let empty = AtlasSearchPage(query: AtlasAddressQuery(text: "Al Olaya"), origin: center,
                                    matches: [], suggestions: [])
        try checkMarkerRows(empty, places: [])
        try check(!empty.canMap(in: region) && empty.viewport(width: 390, height: 596) == nil,
                  "an empty directory page does not move the camera")
        for text in ["A", "ABCD1234", "7054/"] {
            let stale = AtlasSearchPage(query: AtlasAddressQuery(text: text), origin: center,
                                        matches: matches, suggestions: [])
            try check(!stale.canMap(in: region), "stale rows cannot make an invalid query mappable")
        }
    }

    static func checkRouteStroke() throws {
        let path = (0..<50_000).map { i in
            GeoPoint(latitude: 24.69 + Double(i % 7) / 1_000_000, longitude: 46.6 + Double(i) / 100_000)
        }
        for count in [0, 2, 255, 256, 257, 258, 259, 383, 384, 385, 386, 8193, 50_000] {
            let line = Array(path.prefix(count))
            let stroke = AtlasRouteStroke(validated: line)
            try check(Array(stroke.front) + Array(stroke.tail.dropFirst()) == line, "exact path at \(count)")
            if count <= 256 {
                try check(stroke.tail.isEmpty, "one short line")
            } else {
                try check((2...129).contains(stroke.front.count) && stroke.tail.count >= 2 &&
                          stroke.front.last == stroke.tail.first, "shared turn at \(count)")
            }
        }
        let original = Array(path.prefix(8_193))
        let start = AtlasRouteStroke(validated: original)
        var moved = original
        moved[0] = path[1]
        try check(!AtlasRouteStroke(validated: moved).replacesTail(start.tail), "moving only the anchor")
        moved[6_000] = path[6_001]
        try check(AtlasRouteStroke(validated: moved).replacesTail(start.tail), "same-size reroute")
        try check(AtlasRouteStroke(validated: []).replacesTail(start.tail), "clear both lines")
        var repeated = Array(path.prefix(258))
        repeated[0] = repeated[1]
        try check(AtlasRouteStroke(validated: repeated).tail.isEmpty, "stationary start")
        repeated = [path[0]] + Array(repeating: path[1], count: 257)
        try check(AtlasRouteStroke(validated: repeated).tail.isEmpty, "stationary suffix")

        var previous: ArraySlice<GeoPoint> = []
        var entire = 0, submitted = 0, writes = 0
        for index in 0..<1_024 {
            let route = Array(original[index...])
            let stroke = AtlasRouteStroke(validated: route)
            entire += route.count
            submitted += stroke.front.count
            if stroke.replacesTail(previous) {
                submitted += stroke.tail.count
                writes += 1
            }
            previous = stroke.tail
        }
        try check(writes == 8 && entire == 7_865_856 && submitted == 128_008, "bounded transfers during progress")
        print("Guidance coordinates: \(entire) -> \(submitted), \(writes) tail writes")
    }

    static func main() async throws {
        try checkRouteStroke()
        typealias Viewport = AtlasViewportMath
        try check(Viewport.normalized(-361) == 359 && Viewport.normalized(720) == 0 &&
                  Viewport.normalized(-1e-25) == 0 && Viewport.normalized(.nan) == 0 &&
                  Viewport.normalized(.infinity) == 0, "heading is finite and below 360")
        try check(Viewport.delta(from: 359, to: 1) == 2 && Viewport.delta(from: 1, to: 359) == -2 &&
                  Viewport.delta(from: -90, to: 270) == 0 &&
                  abs(Viewport.delta(from: 180, to: 0)) == 180, "shortest rotation across north")
        try check(Viewport.smoothedHeading(previous: 359, measured: 3, accuracy: 4).map { abs($0 - 1.2) < 0.00001 } == true &&
                  Viewport.smoothedHeading(previous: 1, measured: 357, accuracy: 25).map { abs($0 - 358.8) < 0.00001 } == true &&
                  Viewport.smoothedHeading(previous: 359, measured: 0, accuracy: 5) == 359,
                  "sensor smoothing crosses north without a full revolution")
        try check(Viewport.smoothedHeading(previous: nil, measured: 45, accuracy: -1) == nil &&
                  Viewport.smoothedHeading(previous: nil, measured: -1, accuracy: 3) == nil &&
                  Viewport.smoothedHeading(previous: 1, measured: 7, accuracy: 25.1) == nil &&
                  Viewport.smoothedHeading(previous: 1, measured: .nan, accuracy: 1) == nil,
                  "no stale sector for a missing or imprecise true heading")
        try check(!Viewport.acceptsMovement(seconds: 1, distance: 1, previous: 10, next: 10) &&
                  !Viewport.acceptsMovement(seconds: -1, distance: 21, previous: 5, next: 5) &&
                  !Viewport.acceptsMovement(seconds: 2, distance: 8, previous: 5, next: 51) &&
                  Viewport.acceptsMovement(seconds: 1, distance: 6, previous: 12, next: 14) &&
                  Viewport.acceptsMovement(seconds: 1, distance: 0, previous: 20, next: 8) &&
                  Viewport.acceptsMovement(seconds: 15, distance: 0, previous: 5, next: 5),
                  "stationary drift, late fixes, actual motion, accuracy and expiry renewal")
        try check(Viewport.clampedZoom(23, minimum: 5, overview: true) == 10 &&
                  Viewport.clampedZoom(21, minimum: 10, overview: false) == 20 &&
                  Viewport.clampedZoom(1, minimum: 10, overview: false) == 10 &&
                  Viewport.clampedZoom(.nan, minimum: 5, overview: false) == 5 &&
                  Viewport.clampedZoom(15.4, minimum: 10, overview: false) == 15.4,
                  "respect release zoom limits and fractional zoom")

        let origin = GeoPoint(latitude: 24.69065, longitude: 46.67533)
        let street = GeoPoint(latitude: 24.69065, longitude: 46.67633)
        let distant = GeoPoint(latitude: 21.5504432, longitude: 39.1742363)
        func duration(_ destination: GeoPoint, level: Double = 16, turn: Double = 0, reduced: Bool = false) -> Double {
            Viewport.transition(from: origin, zoom: 16, to: destination, targetZoom: level,
                                rotation: turn, reduceMotion: reduced)
        }
        try check(duration(origin) == 0 && duration(origin, turn: 360) == 0 &&
                  duration(distant, reduced: true) == 0 && duration(street, level: .nan) == 0,
                  "no motion for a stationary, invalid or reduced-motion command")
        try check((0.26...0.38).contains(duration(street)) && duration(street) < duration(distant) &&
                  duration(distant) <= 0.58 && duration(origin, level: 17) > 0 &&
                  duration(origin, turn: -2) == duration(origin, turn: 358) &&
                  duration(origin, turn: -2) < duration(origin, turn: 90), "adaptive native camera duration")
        let acrossDateLine = Viewport.transition(from: GeoPoint(latitude: 0, longitude: 179.9999), zoom: 16,
                                                 to: GeoPoint(latitude: 0, longitude: -179.9999), targetZoom: 16,
                                                 rotation: 0, reduceMotion: false)
        try check((0.26...0.38).contains(acrossDateLine), "short move across the antimeridian")

        let malformed: [Double] = [0, -1, .infinity, .nan, .leastNonzeroMagnitude]
        for value in malformed {
            try check(Viewport.scale(metersPerPoint: value, availableWidth: 120) == nil &&
                      Viewport.scale(metersPerPoint: 1, availableWidth: value) == nil, "invalid scale")
        }
        try check(Viewport.scale(metersPerPoint: .greatestFiniteMagnitude, availableWidth: 130) == nil,
                  "scale cannot overflow the integral metre budget")
        try check(Viewport.scale(metersPerPoint: 1, availableWidth: 130) ==
                  Viewport.Scale(step: 50, segments: 2, width: 100), "legible 100 metre ruler")
        for level in 0...20 {
            let ratio = 78271.51696 * cos(origin.latitude * .pi / 180) / exp2(Double(level))
            for width in [44.0, 88, 130, 390] {
                guard let ruler = Viewport.scale(metersPerPoint: ratio, availableWidth: width) else {
                    throw Failure.mismatch("missing metric ruler at a supported zoom")
                }
                var digit = ruler.step
                while digit > 0 && digit % 10 == 0 { digit /= 10 }
                try check([1, 2, 5].contains(digit) && (1...3).contains(ruler.segments) &&
                          ruler.width > 0 && ruler.width <= min(130, width) &&
                          abs(ruler.width * ratio - Double(ruler.step * ruler.segments)) < 1e-7,
                          "consistent metric intervals, size and labels")
            }
        }
        let data = try Data(contentsOf: URL(fileURLWithPath:"scripts/discovery_scenes.json"))
        let reference = try JSONDecoder().decode(Fixtures.self, from: data)
        try check(reference.radii == AtlasDiscoveryQuery.radii, "wrong radii")
        try check(AtlasDiscoveryKind.shortcut("قَهْوَة") == .coffee && AtlasDiscoveryKind.shortcut("Кофе") == .coffee &&
                  AtlasDiscoveryKind.shortcut("Coffee") == .coffee, "language shortcuts")
        let stacked = AtlasDiscoveryMarker.stacks([(1, 0, 0), (2, 0, 0), (3, 38, 0), (4, 45, 0), (5, 32, 0)])
        try check(stacked == [1: [1, 2, 3], 4: [4, 5]], "no chaining, nearest actual point")
        try check(AtlasDiscoveryMarker.hit([(1, 0)], stacks: stacked) == .choose([1, 2, 3]), "open a stack")
        try check(AtlasDiscoveryMarker.hit([(4, 21), (1, 19)], stacks: stacked) == .choose([1, 2, 3, 4, 5]),
                  "overlapping targets expose both groups")
        let separated = AtlasDiscoveryMarker.stacks([(1, 0, 0), (2, 40, 0)])
        try check(separated == [1: [1], 2: [2]], "standalone after zoom")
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
                        if key == "riyadh" && group == .coffee && radius == 1000 {
                            let directory = AtlasDirectory(catalog: catalog, region: region, index: index,
                                                           allowRegionChange: true)
                            try await checkSearchPages(result, directory: directory)
                        }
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
            print("PASS", checks, "discovery checks plus search pages, spelling, identity, pin overlaps, GPS restrictions, cancellation", path)
        }
    }
}
