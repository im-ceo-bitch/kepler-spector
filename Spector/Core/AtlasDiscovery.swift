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
    static func hit(_ distances: [(Int, Double)]) -> Tap {
        let hits = distances.filter { $0.1 >= 0 && $0.1 <= 22 }
            .sorted { $0.1 == $1.1 ? $0.0 < $1.0 : $0.1 < $1.1 }
        guard let first = hits.first else { return .miss }
        let ambiguous = hits.filter { $0.1 - first.1 < 7 }.map(\.0)
        return ambiguous.count > 1 ? .choose(ambiguous) : .open(first.0)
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
