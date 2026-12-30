import Foundation

/// Filter only documented directory categories. No guesses from the business name.
enum AtlasDiscoveryKind: String, CaseIterable, Hashable, Sendable {
    case all, coffee, food, hotel, fuel, pharmacy, worship, shopping, health, transport, airport, bank, park

    var icon: String {
        switch self {
        case .all: return "square.grid.2x2"
        case .coffee: return "cup.and.saucer.fill"
        case .food: return "fork.knife"
        case .hotel: return "bed.double.fill"
        case .fuel: return "fuelpump.fill"
        case .pharmacy: return "pills.fill"
        case .worship: return "moon.stars.fill"
        case .shopping: return "bag.fill"
        case .health: return "cross.fill"
        case .transport: return "bus.fill"
        case .airport: return "airplane"
        case .bank: return "building.columns.fill"
        case .park: return "leaf.fill"
        }
    }

    var key: String { "near." + rawValue }

    func accepts(_ kind: String) -> Bool {
        switch self {
        case .all: return !["address","road","settlement","town","city","village","hamlet"].contains(kind)
        case .coffee: return kind == "coffee_shop" || kind == "cafe"
        case .food: return ["restaurant","casual_eatery","fast_food_restaurant"].contains(kind)
        case .hotel: return kind == "hotel"
        case .fuel: return kind == "gas_station"
        case .pharmacy: return kind == "pharmacy_and_drug_store"
        case .worship: return kind == "worship" || kind == "muslim_place_of_worship"
        case .shopping: return ["shopping","shopping_mall","convenience_store","fashion_and_apparel_store",
                                "hardware_home_and_garden_store","electronics_store"].contains(kind)
        case .health: return ["hospital","outpatient_care_facility","dental_clinic"].contains(kind)
        case .transport: return kind == "transport" || kind == "taxi_stand"
        case .airport: return kind == "airport"
        case .bank: return kind == "bank_or_credit_union"
        case .park: return kind == "park"
        }
    }

    /// A typed category offers a shortcut. The ordinary search still runs.
    static func shortcut(_ text: String) -> Self? {
        switch AtlasTerms.fold(text) {
        case "coffee","cafe","cafes","coffee shop","kofe","kofeynya","kafe","قهوة","مقهي","مقهى","كافيه": return .coffee
        case "food","restaurants","restaurant","eda","restoran","restorani","مطاعم","مطعم","اكل": return .food
        case "hotel","hotels","otel","oteli","gostinitsa","فندق","فنادق": return .hotel
        case "gas","gas station","fuel","petrol","azs","zapravka","وقود","بنزين","محطة وقود": return .fuel
        case "pharmacy","pharmacies","apteka","apteki","صيدلية","صيدليات": return .pharmacy
        case "mosque","mosques","mechet","مسجد","مساجد": return .worship
        case "shop","shopping","mall","magazin","magazini","تسوق","مول": return .shopping
        case "hospital","clinic","bolnitsa","klinika","مستشفي","مستشفى","عيادة": return .health
        case "airport","airports","aeroport","مطار": return .airport
        case "bus","transport","avtobus","محطة","حافلة": return .transport
        case "bank","banks","banki","بنك","بنوك": return .bank
        case "park","parks","parki","حديقة","حدائق": return .park
        default: return nil
        }
    }
}

extension GeoPoint {
    func atlasDistance(to point: GeoPoint) -> Double {
        let d = Double.pi / 180
        let a = pow(sin((latitude - point.latitude) * d / 2), 2) +
            cos(latitude * d) * cos(point.latitude * d) * pow(sin((longitude - point.longitude) * d / 2), 2)
        return 12_742_000 * asin(sqrt(min(1, a)))
    }
}

/// A single, immutable search origin. A location fix is used only on explicit request.
/// Its timestamp is retained so that returning to the list cannot imply a live GPS fix.
struct AtlasDiscoveryQuery: Equatable, Sendable {
    enum Anchor: Equatable, Sendable {
        case map
        case place(String)
        case fix(Date, Int)
    }
    static let radii = [1000, 3000, 10000]
    var center: GeoPoint
    var anchor: Anchor = .map
    var category: AtlasDiscoveryKind = .all
    var radius = 1000
    var text = ""
    var language = "en"

    var movedThreshold: Double { Double(radius) * 0.12 }
    func recentered(_ point: GeoPoint) -> Self {
        var next = self
        next.center = point
        next.anchor = .map
        return next
    }
    func usingFix(_ point: GeoPoint, accuracy: Double, timestamp: Date, now: Date,
                  region: AtlasCatalog.Region) -> Self? {
        let age = now.timeIntervalSince(timestamp)
        guard !region.overview, region.contains(point), age >= 0, age <= 60, accuracy.isFinite,
              (0...500).contains(accuracy) else { return nil }
        var next = self
        next.center = point
        next.anchor = .fix(timestamp, Int(accuracy.rounded(.up)))
        return next
    }
}

struct AtlasDiscoveryRow: Identifiable, Sendable {
    let place: AtlasPlace
    let distance: Double
    var id: String { place.id }
    var metres: Int { Int(distance.rounded()) }
}

struct AtlasDiscoveryResult: Sendable {
    let input: AtlasDiscoveryQuery
    let rows: [AtlasDiscoveryRow]
    let suggestions: [String]
    let clipped: Bool
    static let markerLimit = 12
    var markers: [AtlasDiscoveryMarker] {
        rows.prefix(Self.markerLimit).enumerated().map { AtlasDiscoveryMarker(number: $0.offset + 1, place: $0.element.place) }
    }
    // Fit the visible set of markers around the search anchor, including the
    // horizontal edges of a phone in portrait. The list retains the full set.
    func zoom(width: Double, height: Double) -> Double {
        let radius = max(140, rows.prefix(Self.markerLimit).last?.distance ?? Double(input.radius))
        let room = max(50, min(width * 0.41, height * 0.35))
        let pixelMetres = 78271.52 * cos(input.center.latitude * .pi / 180)
        return min(18.5, max(9, log2(pixelMetres * room / radius)))
    }
}

struct AtlasDiscoveryMarker: Equatable, Sendable {
    let number: Int
    let place: AtlasPlace
    enum Tap: Equatable { case miss, open(Int), choose([Int]) }
    /// Group overlapping discs at rest. The first result stays at its exact
    /// point and keeps its rank. Never let a chain of neighbours absorb a
    /// marker that could stand on its own, or create a selectable centroid.
    static func stacks(_ projected: [(number: Int, x: Double, y: Double)]) -> [Int: [Int]] {
        var groups: [Int: [Int]] = [:]
        for point in projected {
            var leader = point.number
            var nearest = 40.0
            for prior in projected where groups[prior.number] != nil {
                let distance = hypot(prior.x - point.x, prior.y - point.y)
                if distance < nearest {
                    nearest = distance
                    leader = prior.number
                }
            }
            groups[leader, default: []].append(point.number)
        }
        return groups
    }

    static func hit(_ distances: [(Int, Double)], stacks: [Int: [Int]] = [:]) -> Tap {
        let hits = distances.filter { $0.1 >= 0 && $0.1 <= 22 }
            .sorted { $0.1 == $1.1 ? $0.0 < $1.0 : $0.1 < $1.1 }
        guard let first = hits.first else { return .miss }
        let ambiguous = hits.filter { $0.1 - first.1 < 7 }.map(\.0)
        let numbers = ambiguous.flatMap { stacks[$0] ?? [$0] }
        return numbers.count > 1 ? .choose(numbers) : .open(first.0)
    }
}

extension AtlasIndex {
    /// An indexed bounding box is a prefilter. Compare the actual spherical
    /// distance before rounding, pagination or any name/category filtering.
    func discover(at center: GeoPoint, radius: Int) throws -> (rows: [AtlasDiscoveryRow], clipped: Bool) {
        guard !region.overview, region.contains(center), AtlasDiscoveryQuery.radii.contains(radius) else {
            throw AtlasFailure.index
        }
        let r = Double(radius) / 6_371_000
        let dy = r * 180 / .pi + 0.0000001
        let dx = asin(sin(r) / cos(center.latitude * .pi / 180)) * 180 / .pi + 0.0000001
        let bounds = [center.latitude - dy, center.latitude + dy, center.longitude - dx, center.longitude + dx]
        let clipped = bounds[0] < region.bounds[1] || bounds[1] > region.bounds[3] ||
                      bounds[2] < region.bounds[0] || bounds[3] > region.bounds[2]
        return try withDatabase { db in
            let sql = "SELECT " + columns + """
                 FROM cards c WHERE c.lat BETWEEN ?1 AND ?2 AND c.lon BETWEEN ?3 AND ?4
                 AND c.kind NOT IN ('address','road','settlement','town','city','village','hamlet')
                """
            let matches: [AtlasDiscoveryRow?] = try rows(db, sql, bounds.map { String($0) }) { row in
                let position = try point(row, 3)
                let distance = center.atlasDistance(to: position)
                guard distance <= Double(radius) else { return nil }
                return AtlasDiscoveryRow(place: try card(row), distance: distance)
            }
            try Task.checkCancellation()
            let ranked = matches.compactMap { $0 }.sorted {
                $0.distance == $1.distance ? $0.id < $1.id : $0.distance < $1.distance
            }
            return (ranked, clipped)
        }
    }
}

/// One cache per open sheet. Never store a location fix, search string or query
/// history on disk. Category changes reuse the same sorted, immutable circle.
actor AtlasDiscoverySearch {
    private struct Circle {
        let center: GeoPoint
        let radius: Int
        let rows: [AtlasDiscoveryRow]
        let clipped: Bool
    }
    private let index: AtlasIndex
    private var cached: Circle?
    init(index: AtlasIndex) { self.index = index }

    func search(_ query: AtlasDiscoveryQuery) async throws -> AtlasDiscoveryResult {
        try Task.checkCancellation()
        guard query.text.count <= 120 else { throw AtlasFailure.index }
        let circle: Circle
        if let cached, cached.center == query.center, cached.radius == query.radius {
            circle = cached
        } else {
            let found = try await index.discover(at: query.center, radius: query.radius)
            try Task.checkCancellation()
            circle = Circle(center: query.center, radius: query.radius, rows: found.rows, clipped: found.clipped)
            cached = circle
        }
        let words = AtlasTerms.fold(query.text).split(separator: " ")
        let blank = query.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        var result: [AtlasDiscoveryRow] = []
        var nearby: [AtlasPlace] = []
        for item in circle.rows where query.category.accepts(item.place.kind) {
            try Task.checkCancellation()
            let place = item.place.localized(query.language)
            if !blank {
                guard !words.isEmpty else { continue }
                if nearby.count < 240 { nearby.append(place) }
                let names = [place.title] + place.aliases
                guard names.contains(where: { name in
                    let tokens = AtlasTerms.fold(name).split(separator: " ")
                    return words.allSatisfy { word in
                        tokens.contains { word.first?.isNumber == true ? $0 == word : $0.hasPrefix(word) }
                    }
                }) else { continue }
            }
            result.append(AtlasDiscoveryRow(place: place, distance: item.distance))
        }
        let hints = try result.isEmpty && !nearby.isEmpty && !AtlasAddressQuery(text: query.text).resemblesSaudiCode
            ? AtlasIndex.suggestions(query.text, in: nearby) : []
        try Task.checkCancellation()
        return AtlasDiscoveryResult(input: query, rows: result, suggestions: hints, clipped: circle.clipped)
    }
}

/// A single, in-memory result page drives the list, map numbers and return
/// selection. Directory order is intentional and may differ from distance order.
struct AtlasSearchPage: Sendable {
    struct Address: Sendable {
        let query: AtlasAddressQuery
        let matches: [AtlasAddressResult]
        let suggestions: [String]
    }

    enum Source: Sendable {
        case address(Address)
        case nearby(AtlasDiscoveryResult)
    }

    let id = UUID()
    let source: Source
    let origin: GeoPoint
    let rows: [AtlasDiscoveryRow]
    var selectedID: String?

    init(query: AtlasAddressQuery, origin: GeoPoint, matches: [AtlasAddressResult], suggestions: [String]) {
        source = .address(Address(query: query, matches: matches, suggestions: suggestions))
        self.origin = origin
        let reference = query.area?.point ?? query.street?.point ?? origin
        rows = matches.map { AtlasDiscoveryRow(place: $0.place, distance: reference.atlasDistance(to: $0.place.point)) }
    }

    init(nearby result: AtlasDiscoveryResult) {
        source = .nearby(result)
        origin = result.input.center
        rows = result.rows
    }

    var address: Address? {
        if case .address(let page) = source { return page }
        return nil
    }

    var nearby: AtlasDiscoveryResult? {
        if case .nearby(let value) = source { return value }
        return nil
    }

    func selecting(_ placeID: String?) -> Self {
        var page = self
        page.selectedID = placeID
        return page
    }

    func translated(_ language: String) -> Self {
        if let result = nearby, result.input.language != language {
            var query = result.input
            query.language = language
            let localized = result.rows.map {
                AtlasDiscoveryRow(place: $0.place.localized(language), distance: $0.distance)
            }
            return Self(nearby: AtlasDiscoveryResult(input: query, rows: localized,
                suggestions: result.suggestions, clipped: result.clipped)).selecting(selectedID)
        }
        guard let address, address.query.language != language else { return self }
        var query = address.query
        query.language = language
        let localized = address.matches.map {
            AtlasAddressResult(regionID: $0.regionID, place: $0.place.localized(language))
        }
        return Self(query: query, origin: origin, matches: localized,
                    suggestions: address.suggestions).selecting(selectedID)
    }

    // A synthetic street group has no coordinate. Mixed-region results stay
    // in the directory so that a different release is always chosen explicitly.
    func canMap(in region: AtlasCatalog.Region) -> Bool {
        guard !rows.isEmpty, region.contains(origin) else { return false }
        guard let address else { return !region.overview }
        guard address.query.ready, !address.query.plan(for: region.id).invalid else { return false }
        return address.matches.allSatisfy { match in
            match.regionID == region.id && region.contains(match.place.point) &&
            !(address.query.scope == .streets && match.place.hasStreetNumber)
        }
    }

    var markers: [AtlasDiscoveryMarker] {
        rows.prefix(AtlasDiscoveryResult.markerLimit).enumerated().map {
            AtlasDiscoveryMarker(number: $0.offset + 1, place: $0.element.place)
        }
    }

    func markerRow(_ number: Int) -> AtlasDiscoveryRow? {
        guard number > 0, number <= AtlasDiscoveryResult.markerLimit,
              rows.indices.contains(number - 1) else { return nil }
        return rows[number - 1]
    }

    func viewport(width: Double, height: Double) -> (center: GeoPoint, zoom: Double)? {
        guard width.isFinite, height.isFinite, width > 0, height > 0 else { return nil }
        if let nearby { return (origin, nearby.zoom(width: width, height: height)) }
        let points = rows.prefix(AtlasDiscoveryResult.markerLimit).map { $0.place.point }
        guard let fit = AtlasJourney.viewport(paths: [points], width: width, height: height) else { return nil }
        return (fit.center, min(17.5, fit.zoom))
    }
}

/// Renderer-independent camera policy for the map explorer. Distances printed
/// on the scale refer to a horizontal line at the sampled map coordinate.
enum AtlasViewportMath {
    struct Scale: Equatable, Sendable {
        let step: Int       // metres per segment
        let segments: Int
        let width: Double   // total length in screen points
    }

    static func normalized(_ degrees: Double) -> Double {
        guard degrees.isFinite else { return 0 }
        let remainder = degrees.truncatingRemainder(dividingBy: 360)
        let angle = remainder < 0 ? remainder + 360 : remainder
        // A sub-ulp negative remainder can round up to exactly 360.
        return angle > 0 && angle < 360 ? angle : 0
    }

    static func delta(from: Double, to: Double) -> Double {
        guard from.isFinite, to.isFinite else { return 0 }
        let difference = normalized(to) - normalized(from)
        if difference > 180 { return difference - 360 }
        if difference < -180 { return difference + 360 }
        return difference
    }

    /// Suppress minor sensor drift without changing timestamps or coordinates.
    static func acceptsMovement(seconds: Double, distance: Double, previous: Double, next: Double) -> Bool {
        guard seconds.isFinite, seconds >= 0.5, distance.isFinite, distance >= 0,
              (0...50).contains(previous), (0...50).contains(next) else { return false }
        let margin = min(5, max(1.5, min(previous, next) * 0.2))
        return seconds >= 15 || distance >= margin || next + 4 < previous
    }

    static func smoothedHeading(previous: Double?, measured: Double, accuracy: Double) -> Double? {
        guard (0..<360).contains(measured), (0...25).contains(accuracy) else { return nil }
        guard let previous, previous.isFinite else { return measured }
        let turn = delta(from: previous, to: measured)
        guard abs(turn) >= 2 else { return normalized(previous) }
        let gain = abs(turn) < 20 ? 0.55 : 0.85
        return normalized(previous + gain * turn)
    }

    static func clampedZoom(_ value: Double, minimum: Double, overview: Bool) -> Double {
        let upper = overview ? 10.0 : 20.0
        let lower = minimum.isFinite ? min(upper, max(0, minimum)) : 0
        return value.isFinite ? min(upper, max(lower, value)) : lower
    }

    /// Duration in seconds. Measure displacement at the wider of the two
    /// views, so zooming out from a doorway does not imply a cross-city pan.
    static func transition(from: GeoPoint, zoom: Double, to: GeoPoint, targetZoom: Double,
                           rotation: Double, reduceMotion: Bool) -> Double {
        guard !reduceMotion, from.isValid, to.isValid, zoom.isFinite, targetZoom.isFinite,
              rotation.isFinite else { return 0 }
        let level = clampedZoom(min(zoom, targetZoom), minimum: 0, overview: false)
        let latitude = min(85.051129, abs(from.latitude + to.latitude) / 2)
        let metresPerPoint = 78271.51696 * cos(latitude * .pi / 180) / exp2(level)
        let points = from.atlasDistance(to: to) / metresPerPoint
        let levels = min(8, abs(targetZoom - zoom))
        let turn = abs(delta(from: 0, to: rotation))
        guard points >= 0.5 || levels >= 0.001 || turn >= 0.1 else { return 0 }
        let travel = 0.062 * log2(1 + points / 130)
        let change = hypot(travel, hypot(levels * 0.044, turn * 0.00075))
        return min(0.58, 0.26 + change)
    }

    /// Only consider integral metre steps from the 1–2–5 series. Prefer two
    /// or three intervals when both ends of the ruler have enough room.
    static func scale(metersPerPoint: Double, availableWidth: Double) -> Scale? {
        guard metersPerPoint.isFinite, metersPerPoint > 0,
              availableWidth.isFinite, availableWidth > 0 else { return nil }
        let limit = min(130, availableWidth)
        let budget = metersPerPoint * limit
        guard budget >= 1, budget < Double(Int.max) else { return nil }
        let metres = Int(budget)
        let ideal = min(limit, 110)
        var best: Scale?
        var cost = Double.infinity
        var power = 1
        while true {
            for factor in [1, 2, 5] where power <= metres / factor {
                let step = power * factor
                for count in 1...3 where step <= metres / count {
                    let width = Double(step * count) / metersPerPoint
                    guard width <= limit else { continue }
                    let score = abs(width - ideal) + (count == 1 ? 6 : 0)
                    if score < cost {
                        cost = score
                        best = Scale(step: step, segments: count, width: width)
                    }
                }
            }
            guard power <= metres / 10 else { return best }
            power *= 10
        }
    }
}

/// Split only the validated, untravelled guidance line. Anchor the join to
/// the destination so advancing the first point does not shift every vertex
/// in the second shape. Slices borrow the same storage as the current route.
struct AtlasRouteStroke: Sendable {
    let front: ArraySlice<GeoPoint>
    let tail: ArraySlice<GeoPoint>

    init(validated points: [GeoPoint]) {
        let stride = 128
        if points.count > stride * 2 {
            let join = 1 + (points.count - 2) % stride
            let start = points[...join]
            let rest = points[join...]
            // A round cap on either side of the exact same coordinate keeps
            // turns closed. Never submit a single-position line to the renderer.
            if start.contains(where: { $0 != points[join] }),
               rest.contains(where: { $0 != points[join] }) {
                front = start
                tail = rest
                return
            }
        }
        front = points[...]
        tail = []
    }

    func replacesTail(_ previous: ArraySlice<GeoPoint>) -> Bool {
        tail.count != previous.count || !tail.elementsEqual(previous)
    }
}
