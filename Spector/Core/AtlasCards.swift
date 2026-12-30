import Foundation

/// Maps Vision 03, doors/constraints.json. Embed the exact signed-in-app
/// bytes (including the final LF) so the slim index and full pack cannot
/// accidentally ship different rules. The overview has no door inventory.
enum AtlasDoorRules {
    static let bytes = Data((#"{"atlas_sha256":"302f21035014c927a72983bf93f0eb67e103ac32e5b20eea44f827ecf1c1f22c","regions":{"sa-riyadh-ruh":{"access_sha256":"eb553bada4555cc52e8be53e661894dc8a061c5a4e0f96cf75c1371765c4bdb6","archive_sha256":"8ff872233a23b891e6bf8b3be53de795547af44fd1b14ebaa3a99fbfde9f27b8","blocked":[{"door_id":"node:14074434138","evidence":"osm_ref_conflicts_with_entrance","reason":"possible_emergency_exit","site_id":"way:380080481"},{"door_id":"node:14074434140","evidence":"osm_ref_conflicts_with_entrance","reason":"possible_emergency_exit","site_id":"way:380080481"}],"graph_sha256":"e148581274859491ed9ca6551e1ecaf5532656a6e75eb8b1a4df27aa644e6acf","mbtiles_sha256":"7e2b7d578c8852d7fff3f8982eb38f395e24868eaecd316736abd233913a50de","osm_sha256":"a6da77ec90ae645bf52b0c7a49029d62f4a657a2ab763367823c741dfb03fe46"},"uz-tashkent":{"access_sha256":"dbaf339dfb851dac2138e38ee15f3fd48afb03322002637120ceb92e10453b7c","archive_sha256":"e4520538a3dc5a7df777d7569eec3ae62997f8f66bb5ec06bf20865673779572","blocked":[],"graph_sha256":"70978b574c66fba295e2d2534b69e75627d67199b0e70ca040497f9423702e80","mbtiles_sha256":"e72b869960e8748d011665dedef58af584710db6dc8ed1a3dff6ecf3f718deae","osm_sha256":"ee9d9c3f2ff20d2eeba9e13af18578542103a15594b4215c88a2e49934b95e64"}},"schema":"spector.maps.door-constraints.v1"}"# + "\n").utf8)
    private static let digest = "bf219ab4f399c58da4984f13d3975e2cd67871cee4ed8fbf5e78de6eb8d1793c"

    struct Region: Decodable, Sendable {
        struct Exclusion: Decodable, Sendable {
            let site_id, door_id: String
        }
        let archive_sha256, graph_sha256, mbtiles_sha256, access_sha256: String
        let blocked: [Exclusion]

        func allows(site: String, door: String) -> Bool {
            !blocked.contains { $0.site_id == site && $0.door_id == door }
        }
    }

    private struct Document: Decodable, Sendable {
        let schema, atlas_sha256: String
        let regions: [String: Region]
    }

    private static func decode(_ data: Data) -> Document? {
        guard data.count == 1299, PassengerDigest.hex(data) == digest,
              let document = try? JSONDecoder().decode(Document.self, from: data),
              document.schema == "spector.maps.door-constraints.v1" else { return nil }
        return document
    }

    private static let document = decode(bytes)

    // The catalog authenticates atlas.json before supplying the source hashes.
    // A tile-free Debug database has different bytes, but the same source pin.
    static func verified(_ region: AtlasCatalog.Region, atlas: String,
                         data: Data? = nil) -> Region? {
        let manifest = data.map { decode($0) } ?? document
        guard let manifest, manifest.atlas_sha256 == atlas, !region.overview,
              let item = manifest.regions[region.id],
              item.archive_sha256 == region.archive_sha256,
              item.graph_sha256 == region.graph_sha256,
              item.mbtiles_sha256 == region.mbtiles_sha256 else { return nil }
        return item
    }

    static func current(_ region: AtlasCatalog.Region) -> Region? {
        guard let document else { return nil }
        return verified(region, atlas: document.atlas_sha256)
    }

    // A previously saved KAFD entrance survives the removal of original
    // badges 3 and 4. Only this exact source record moved from 5 to 3.
    static func badgeNumber(region: String, archive: String, site: String,
                            door: String, stored: Int) -> Int? {
        guard let item = document?.regions[region], item.archive_sha256 == archive,
              item.allows(site: site, door: door) else { return nil }
        if region == "sa-riyadh-ruh", site == "way:380080481",
           door == "node:14085145726", stored == 5 { return 3 }
        return stored
    }
}

/// Exact IDs come from the regional pack. A point in a polygon is a separate
/// visual clue, never the source of an address, phone, permission or entrance.
struct AtlasFootprints: Sendable {
    private struct Document: Decodable {
        struct Region: Decodable {
            let archive: String
            let groups: [String: [String]]
        }
        let schema: Int
        let atlas: String
        let regions: [String: Region]
    }
    static let digest = "6e64d8ce5e29053b695de279ff001d89ba15d42bc2802248a4cd0024e1f4ee08"
    let members: [String: [String]]
    let building: [String: String]

    init?(bytes: Data, atlas: String, region: AtlasCatalog.Region) {
        guard !region.overview, bytes.count < 524288, PassengerDigest.hex(bytes) == Self.digest,
              let doc = try? JSONDecoder().decode(Document.self, from: bytes),
              doc.schema == 1, doc.atlas == atlas, let version = doc.regions[region.id],
              version.archive == region.archive_sha256 else { return nil }
        var reverse = [String: String]()
        for (parent, ids) in version.groups {
            guard !parent.isEmpty, (1...64).contains(ids.count) else { return nil }
            for id in ids {
                guard id != parent, !id.isEmpty, reverse[id] == nil, version.groups[id] == nil else { return nil }
                reverse[id] = parent
            }
        }
        members = version.groups
        building = reverse
    }
}

/// Separate rule from MapLibre to test overlaps without an Apple SDK.
struct AtlasHit {
    let id: String?
    let kind: String
    let title: String?
    let point: GeoPoint
    var number: String?
    var source: String = "OpenStreetMap"
    var height: Double?
    // Only a rendering hint. Never substitute a tile category for a card's
    // kind, identifier, validated entrance or route endpoint.
    var tileClass: String? = nil

    var symbolHint: String? {
        guard let tileClass else { return nil }
        let symbol = AtlasPlace.mapSymbol(tileClass)
        return symbol == "mappin" ? nil : symbol
    }

    static func pick(address: AtlasHit?, named: AtlasHit?, footprint: AtlasHit?,
                     road: AtlasHit?, at point: GeoPoint) -> AtlasHit {
        if let address, let id = address.id, !id.isEmpty,
           footprint == nil || (footprint?.kind == "building" && footprint?.id == id) { return address }
        if let named, named.title != nil { return named }
        if let footprint { return footprint }
        if let road { return road }
        return AtlasHit(id: nil, kind: "pin", title: nil, point: point, source: "Spector")
    }

    func candidate(fallback: String) -> AtlasPlace {
        let anonymous = kind == "estimate" || kind == "pin"
        return AtlasPlace(id: anonymous ? "" : id ?? "", kind: kind, title: title ?? fallback,
                          point: point, source: source, number: kind == "address" ? number : nil)
    }
}

extension AtlasPlace {
    var supportsEntrances: Bool {
        !isCity && !isArea && !["road", "town", "village", "hamlet", "pin", "estimate", "taxi_stand", "park"].contains(kind)
    }

    var categoryIcon: String { Self.mapSymbol(kind) }

    var usesSiteOutline: Bool { ["building", "address", "estimate", "place"].contains(kind) }

    func selectedSymbol(hint: String?) -> String {
        let symbol = categoryIcon
        return usesSiteOutline || symbol == "mappin" ? (hint ?? symbol) : symbol
    }

    /// Apply the map-label preference to an unambiguous bilingual pair only.
    /// The original directory string is retained for sharing and route identity.
    func cardTitles(language: String) -> [String] {
        let parts = title.components(separatedBy: "|").map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
        guard parts.count == 2, parts.allSatisfy({ !$0.isEmpty }) else { return [title] }
        func arabic(_ s: String) -> Bool {
            s.unicodeScalars.contains { (0x0600...0x06ff).contains($0.value) && CharacterSet.letters.contains($0) }
        }
        let first = arabic(parts[0])
        guard first != arabic(parts[1]) else { return [title] }
        return first == (language == "ar") ? parts : Array(parts.reversed())
    }

    static func mapSymbol(_ kind: String) -> String {
        switch kind {
        case "hotel", "lodging", "apartments_hotel": return "bed.double.fill"
        case "cafe", "coffee_shop", "bakery": return "cup.and.saucer.fill"
        case "restaurant", "casual_eatery", "fast_food_restaurant", "fast_food", "food": return "fork.knife"
        case "pharmacy", "pharmacy_and_drug_store": return "pills.fill"
        case "hospital", "clinic", "dentist", "dental_clinic", "outpatient_care_facility": return "cross.fill"
        case "airport": return "airplane"
        case "taxi_stand", "mapped_taxi_stand": return "car.fill"
        case "mall", "shopping_mall", "supermarket": return "cart.fill"
        case "shopping", "clothes", "retail", "furniture", "convenience_store", "fashion_and_apparel_store": return "bag.fill"
        case "gas_station", "fuel": return "fuelpump.fill"
        case "automotive_service": return "wrench.and.screwdriver.fill"
        case "bank", "bank_or_credit_union": return "banknote.fill"
        case "museum", "civic", "public": return "building.columns.fill"
        case "parking": return "parkingsign"
        case "transport", "transportation": return "bus.fill"
        case "gym": return "dumbbell.fill"
        case "library": return "books.vertical.fill"
        case "place_of_learning", "school", "university", "kindergarten": return "graduationcap.fill"
        case "electronics_store", "electronics": return "desktopcomputer"
        case "fire_station": return "flame.fill"
        case "police_station": return "shield.fill"
        case "shipping_or_delivery_service": return "shippingbox.fill"
        case "hardware_home_and_garden_store": return "hammer.fill"
        case "personal_or_beauty_service", "hairdresser": return "scissors"
        case "road": return "road.lanes"
        case "house", "residential": return "house.fill"
        case "office", "commercial": return "building.fill"
        case "building", "estimate", "address", "apartments": return "building.2.fill"
        case "park", "garden", "recreation_ground": return "leaf.fill"
        case "worship", "mosque", "muslim_place_of_worship": return "moon.stars.fill"
        case "settlement", "city", "town": return "building.columns.fill"
        default: return "mappin"
        }
    }
}

extension AtlasSelection {
    /// All actions consume the same validated site/entrance pair. A stale door
    /// from another card cannot silently turn into its building centre.
    func target(_ door: AtlasDoor?) -> GeoPoint? {
        guard let door else { return place.point }
        guard door.siteID == place.id, doors.contains(door) else { return nil }
        return door.point
    }

    func translated(_ code: String) -> AtlasSelection {
        func nearbyItem(_ item: AtlasNearby) -> AtlasNearby {
            AtlasNearby(place: item.place.localized(code), metres: item.metres)
        }
        return AtlasSelection(place: place.localized(code), doors: doors,
            nearby: nearby.map(nearbyItem), nearbyArea: nearbyArea.map(nearbyItem),
            footprintBuilding: footprintBuilding?.localized(code),
            footprintPlaces: footprintPlaces.map { $0.localized(code) }, height: height, indexed: indexed)
    }

    func badges(selected: AtlasDoor?) -> [AtlasDoorBadge] {
        doors.enumerated().map { index, door in
            AtlasDoorBadge(door: door, number: index + 1, selected: door == selected)
        }
    }
}

struct AtlasDoorBadge: Sendable, Equatable {
    let door: AtlasDoor
    let number: Int
    let selected: Bool
    enum Tap: Equatable { case miss, select(AtlasDoor), choose }

    static func hit(_ distances: [(AtlasDoor, Double)]) -> Tap {
        let close = distances.filter { $0.1.isFinite && $0.1 >= 0 && $0.1 <= 22 }.sorted { $0.1 < $1.1 }
        guard let first = close.first else { return .miss }
        // Coincident targets at this zoom need an explicit choice in the list.
        if close.count > 1 && close[1].1 - first.1 < 6 { return .choose }
        return .select(first.0)
    }
}

struct AtlasCardHistory {
    // A stable row survives changes to language, text size and viewport.
    // A raw scroll offset cannot guarantee the same link remains visible.
    struct Reading: Equatable {
        var row: String? = nil
        var allOccupants = false
        var expanded = false
    }

    struct Frame {
        let selection: AtlasSelection
        let door: AtlasDoor?
        let center: GeoPoint
        let zoom: Double
        var symbolHint: String? = nil
        var reading = Reading()
        var bearing = 0.0
        var pitch = 0.0
    }
    private var frames: [Frame] = []
    var canGoBack: Bool { !frames.isEmpty }

    mutating func remember(_ frame: Frame) {
        guard frame.selection.target(frame.door) != nil, frame.center.isValid, frame.zoom.isFinite else { return }
        if frames.count == 12 { frames.removeFirst() }
        frames.append(frame)
    }

    mutating func back() -> Frame? { frames.popLast() }
    mutating func reset() { frames.removeAll() }
}
