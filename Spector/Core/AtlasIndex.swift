import Foundation
import SQLite3

struct AtlasPlace: Sendable, Equatable, Identifiable {
    let id, kind: String
    var title: String
    let point: GeoPoint
    let source: String
    var street: String?
    var number: String?
    var phone: String?
    var website: String?
    var hours: String?
    var addressText: String?
    var aliases: [String] = []
    var address: String? {
        let components = [street, number].compactMap { $0 }.filter { !$0.isEmpty }
        return components.isEmpty ? addressText : components.joined(separator: ", ")
    }

    /// Keep the same translation order as the label expression in the vector style.
    /// Missing translations may fall back to a real local name, never a property key.
    static func tileTitle(_ attributes: [String: Any], language: String) -> String? {
        for field in ["name_" + language, "name", language == "en" ? "name_ar" : "name_en", "name_uz-Latn", "name_uz-Cyrl", "name_ru"] {
            if let value = attributes[field] as? String {
                let title = value.trimmingCharacters(in: .whitespacesAndNewlines)
                if !title.isEmpty { return title }
            }
        }
        return nil
    }
}

struct AtlasDoor: Sendable, Identifiable, Equatable {
    let siteID: String
    let id: String
    let point: GeoPoint
    let main, linked: Bool
}

struct AtlasNearby: Sendable, Identifiable {
    let place: AtlasPlace
    let metres: Int
    var id: String { place.id }
}

struct AtlasSelection: Sendable {
    let place: AtlasPlace
    let doors: [AtlasDoor]
    let nearby: [AtlasNearby]
    var nearbyArea: AtlasNearby? = nil
    var footprintBuilding: AtlasPlace? = nil
    var footprintPlaces: [AtlasPlace] = []
    var height: Double? = nil
    var indexed: Bool = true
}

enum AtlasTerms {
    static let alphabet: [Character: String] = [
        "а":"a", "б":"b", "в":"v", "г":"g", "д":"d", "е":"e", "ё":"yo", "ж":"j",
        "з":"z", "и":"i", "й":"y", "к":"k", "л":"l", "м":"m", "н":"n", "о":"o",
        "п":"p", "р":"r", "с":"s", "т":"t", "у":"u", "ф":"f", "х":"x", "ц":"ts",
        "ч":"ch", "ш":"sh", "ъ":"", "ы":"i", "ь":"", "э":"e", "ю":"yu", "я":"ya",
        "ў":"o", "ғ":"g", "қ":"q", "ҳ":"h"
    ]

    static func fold(_ input: String) -> String {
        let raw = input.prefix(180).lowercased().map { alphabet[$0] ?? String($0) }.joined()
        let scalars = Array(raw.decomposedStringWithCompatibilityMapping.unicodeScalars)
        var value = ""
        for (i, scalar) in scalars.enumerated() {
            if CharacterSet.nonBaseCharacters.contains(scalar) || "'‘’ʻʼ‛\u{0060}ـ".unicodeScalars.contains(scalar) { continue }
            if (0x660...0x669).contains(scalar.value) || (0x6F0...0x6F9).contains(scalar.value) {
                value += String(scalar.value & 15)
            } else if CharacterSet.alphanumerics.contains(scalar) {
                value.unicodeScalars.append(scalar)
            } else if (scalar == "/" || scalar == "-"), value.last?.isNumber == true,
                      i + 1 < scalars.count, CharacterSet.alphanumerics.contains(scalars[i+1]) {
                value.unicodeScalars.append(scalar)
            } else if !value.isEmpty, value.last != " " { value.append(" ") }
        }
        return value.trimmingCharacters(in: .whitespaces)
    }
}

/// Queries run off the UI actor. Each read owns its SQLite handle and statements.
/// Nothing from the search field is interpolated into SQL.
actor AtlasIndex {
    private let file: URL
    private let pack: AtlasPackLease?
    let region: AtlasCatalog.Region
    private let footprintURL: URL
    private let atlasHash: String
    private let doorRules: AtlasDoorRules.Region?
    private var cachedFootprints: AtlasFootprints?
    private var attemptedFootprints = false

    // Optional and lazy. Never hold up first map display or geocoding.
    private func footprints() -> AtlasFootprints? {
        if !attemptedFootprints && !region.overview {
            attemptedFootprints = true
            if let data = try? Data(contentsOf: footprintURL) {
                cachedFootprints = AtlasFootprints(bytes: data, atlas: atlasHash, region: region)
            }
        }
        return cachedFootprints
    }

    init(catalog: AtlasCatalog, region: AtlasCatalog.Region) throws {
        self.region = region
        pack = catalog.installed(region) ? catalog.pack : nil
        footprintURL = catalog.root.deletingLastPathComponent().appendingPathComponent("SpectorPlaces/footprints.json")
        atlasHash = catalog.display.base_atlas_sha256
        doorRules = AtlasDoorRules.verified(region, atlas: catalog.display.base_atlas_sha256)
        file = try catalog.database(region)
    }

    func rows<T>(_ db: OpaquePointer, _ sql: String, _ params: [String],
                         _ read: (OpaquePointer) throws -> T) throws -> [T] {
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK, let stmt else { throw AtlasFailure.index }
        defer { sqlite3_finalize(stmt) }
        for (offset, value) in params.enumerated() {
            let status = value.withCString { sqlite3_bind_text(stmt, Int32(offset + 1), $0, -1,
                unsafeBitCast(-1, to: sqlite3_destructor_type.self)) }
            guard status == SQLITE_OK else { throw AtlasFailure.index }
        }
        var result: [T] = []
        while true {
            try Task.checkCancellation()
            switch sqlite3_step(stmt) {
            case SQLITE_ROW: result.append(try read(stmt))
            case SQLITE_DONE: return result
            default: throw AtlasFailure.index
            }
        }
    }

    func value(_ stmt: OpaquePointer, _ column: Int32) -> String? {
        guard let pointer = sqlite3_column_text(stmt, column) else { return nil }
        return String(cString: pointer)
    }
    func text(_ stmt: OpaquePointer, _ column: Int32) throws -> String {
        guard let string = value(stmt, column) else { throw AtlasFailure.index }
        return string
    }

    func withDatabase<T>(_ perform: (OpaquePointer) throws -> T) throws -> T {
        try Task.checkCancellation()
        var handle: OpaquePointer?
        let status = sqlite3_open_v2(file.path, &handle, SQLITE_OPEN_READONLY | SQLITE_OPEN_NOMUTEX, nil)
        defer { if let handle { sqlite3_close(handle) } }
        guard status == SQLITE_OK, let db = handle else { throw AtlasFailure.index }
        let metadata: [(String, String)] = try rows(db,
            "SELECT name,value FROM metadata WHERE name IN ('region','archive_sha256','graph_sha256')", []) {
                try (text($0,0), text($0,1))
            }
        let meta = Dictionary(metadata, uniquingKeysWith: { _,_ in "" })
        guard meta["region"] == region.id, meta["archive_sha256"] == region.archive_sha256,
              region.overview || meta["graph_sha256"] == region.graph_sha256 else { throw AtlasFailure.index }
        return try perform(db)
    }

    func point(_ stmt: OpaquePointer, _ column: Int32) throws -> GeoPoint {
        let p = GeoPoint(latitude: sqlite3_column_double(stmt,column+1), longitude: sqlite3_column_double(stmt,column))
        guard region.contains(p) else { throw AtlasFailure.index }
        return p
    }
    let columns = "c.id,c.kind,c.title,c.lon,c.lat,c.source,c.street,c.number,c.phone,c.website,c.hours,c.address_text,c.aliases"

    func card(_ stmt: OpaquePointer) throws -> AtlasPlace {
        try AtlasPlace(id: text(stmt,0), kind: text(stmt,1), title: text(stmt,2), point: point(stmt,3),
                       source: text(stmt,5), street: value(stmt,6), number: value(stmt,7), phone: value(stmt,8),
                       website: value(stmt,9), hours: value(stmt,10), addressText: value(stmt,11),
                       aliases: JSONDecoder().decode([String].self, from: Data(text(stmt,12).utf8)))
    }

    func search(_ input: String) throws -> [AtlasPlace] {
        try lookup(AtlasAddressQuery(text: input, limit: 12), near: region.anchor)
    }

    /// Network results may be enriched only when both sources agree on
    /// object identity, coordinate, geography and the routing release.
    func passengerCard(_ hit: RidePlace, release: SpectorMapRelease, language: String) throws -> AtlasSelection? {
        guard !region.overview, region.archive_sha256 == release.version,
              let id = hit.sourceID, !id.isEmpty, id.utf8.count <= 160,
              region.graph_sha256 == release.manifest.graph_sha256,
              hit.sourceGazetteer == release.manifest.gazetteer_sha256,
              release.manifest.region_policy.map({ $0.region_id == region.id }) ?? true,
              release.contains(hit.point), region.contains(hit.point) else { return nil }
        // Rust namespaces Overture keys. Only unwrap a canonical UUID, and
        // only if the exact regional row is actually attributed to Overture.
        let namespaced = id.hasPrefix("overture:")
        let localID = namespaced ? String(id.dropFirst("overture:".count)) : id
        guard !namespaced || UUID(uuidString: localID)?.uuidString.lowercased() == localID else { return nil }
        let place = try withDatabase { db in
            try rows(db, "SELECT " + columns + " FROM cards c WHERE c.id=?1", [localID], card).first
        }
        guard let place, place.point.represents(hit.point), !namespaced || place.source.contains("Overture") else { return nil }
        return try inspect(place, language: language)
    }

    func inspect(_ candidate: AtlasPlace, localizedTitle: String? = nil, language: String? = nil,
                 height: Double? = nil) throws -> AtlasSelection {
        guard region.contains(candidate.point) else { throw AtlasFailure.index }
        return try withDatabase { db in
            let anonymous = ["pin", "estimate"].contains(candidate.kind)
            let identity = anonymous ? "" : candidate.id
            let result = try rows(db, "SELECT " + columns + " FROM cards c WHERE c.id=?1 LIMIT 1", [identity], card)
            // Never copy a neighbour's address onto an unnamed polygon or a dropped pin.
            var place = result.first ?? candidate
            if anonymous {
                place = AtlasPlace(id: "", kind: candidate.kind, title: candidate.title,
                                   point: candidate.point, source: candidate.source)
            }
            // The index stores one default title. Keep the tapped label for this
            // presentation only. The identity, address and doors come from the index.
            if let language { place = place.localized(language) }
            if let localizedTitle, !localizedTitle.isEmpty, place.kind != "address" {
                place.title = localizedTitle
            }
            // Apply exclusions before badges, history, favorites and A/B.
            // Missing release evidence leaves the site itself selectable.
            let doors: [AtlasDoor] = result.isEmpty || doorRules == nil ? [] : try rows(db, """
                SELECT id,lon,lat,kind,linked FROM doors WHERE site_id=?1
                ORDER BY kind='main_entrance' DESC,id
                """, [place.id]) {
                try AtlasDoor(siteID: place.id, id: text($0,0), point: point($0,1), main: text($0,3) == "main_entrance",
                              linked: sqlite3_column_int($0,4) == 1)
            }.filter { doorRules?.allows(site: place.id, door: $0.id) == true }
            let links = identity.isEmpty ? nil : footprints()
            let buildingID = links?.building[identity] ?? identity
            var occupants: [AtlasPlace] = []
            var building: AtlasPlace?
            if let linked = links?.members[buildingID] {
                let ids = ([buildingID] + linked).filter { $0 != identity }
                if !ids.isEmpty {
                    let parameters = Array(repeating: "?", count: ids.count).joined(separator: ",")
                    let sql = "SELECT " + columns + " FROM cards c WHERE c.id IN (" + parameters + ") ORDER BY c.title,c.id"
                    for other in try rows(db, sql, ids, card) {
                        let label = language.map { other.localized($0) } ?? other
                        if other.id == buildingID { building = label } else { occupants.append(label) }
                    }
                }
            }
            let grouped = Set(occupants.map(\.id) + [buildingID])
            let p = place.point
            let cosLat = cos(p.latitude * .pi / 180)
            let area: AtlasNearby?
            if !region.overview && !place.isCity && !place.isArea {
                let query = AtlasAddressQuery(scope: .areas, limit: 1, language: language ?? "")
                let nearest = try lookup(query, near: p, in: db).first
                if let nearest, nearest.metres(from: p) <= 2500 {
                    area = AtlasNearby(place: nearest, metres: nearest.metres(from: p))
                } else { area = nil }
            } else { area = nil }
            let vicinity = try rows(db, "SELECT " + columns + """
                 FROM cards c WHERE c.lat BETWEEN ?1 AND ?2 AND c.lon BETWEEN ?3 AND ?4
                 AND c.id!=?5 AND c.kind NOT IN ('road','settlement') ORDER BY (c.lat-?6)*(c.lat-?6)+(c.lon-?7)*(c.lon-?7)*?8 LIMIT 12
                """, [String(p.latitude-0.0007),String(p.latitude+0.0007),String(p.longitude-0.001),
                      String(p.longitude+0.001),place.id,String(p.latitude),String(p.longitude),String(cosLat*cosLat)],card)
            let nearby: [AtlasNearby] = vicinity.compactMap { other in
                guard !grouped.contains(other.id) else { return nil }
                let metres = hypot(other.point.latitude-p.latitude, (other.point.longitude-p.longitude)*cosLat)*111195
                return metres <= 75 ? AtlasNearby(place: language.map { other.localized($0) } ?? other, metres: Int(metres.rounded())) : nil
            }
            let measured = height.flatMap { $0.isFinite && (0.1...2000).contains($0) && !anonymous ? $0 : nil }
            return AtlasSelection(place: place, doors: doors,
                nearby: Array(nearby.sorted { $0.metres < $1.metres }.prefix(3)), nearbyArea: area,
                footprintBuilding: building, footprintPlaces: occupants, height: measured, indexed: !result.isEmpty)
        }
    }
    func validate() throws { try withDatabase { _ in () } }

    enum Coverage: Equatable, Sendable {
        case local, missing, outside, onlineRequired
    }

    /// Check a single tile at the native data scale. This does not infer a
    /// routable street, an entrance, an operator zone or a permitted stop.
    func coverage(at location: GeoPoint, zoom: Double) throws -> Coverage {
        guard zoom.isFinite, region.contains(location) else { return .outside }
        let z = Int(min(Double(region.maxzoom), max(Double(region.minzoom), zoom.rounded(.down))))
        let total = 1 << z
        let y = asinh(tan(location.latitude * .pi / 180))
        let column = min(total - 1, max(0, Int((location.longitude + 180) * Double(total) / 360)))
        let row = min(total - 1, max(0, Int((1 - y / .pi) * Double(total) * 0.5)))
        return try withDatabase { db in
            let maps = try rows(db, "SELECT 1 FROM sqlite_master WHERE name='tiles' AND type IN ('table','view') LIMIT 1", []) { _ in true }
            guard !maps.isEmpty else { return .onlineRequired }
            let lengths = try rows(db, """
                SELECT length(tile_data) FROM tiles
                WHERE zoom_level=? AND tile_column=? AND tile_row=? LIMIT 2
                """, [String(z), String(column), String(total - 1 - row)]) { sqlite3_column_int64($0, 0) }
            guard lengths.count <= 1 else { throw AtlasFailure.index }
            return (lengths.first ?? 0) > 0 ? .local : .missing
        }
    }
}

extension AtlasIndex {
    /// All fields use the signed-in-app release's own index. The same SQL runs
    /// against the tile-free test pack. It needs no geocoder login or network.
    func lookup(_ query: AtlasAddressQuery, near origin: GeoPoint) throws -> [AtlasPlace] {
        try withDatabase { try lookup(query, near: origin, in: $0) }
    }

    func lookup(_ query: AtlasAddressQuery, near origin: GeoPoint, in db: OpaquePointer) throws -> [AtlasPlace] {
        let plan = query.plan(for: region.id)
        guard !plan.invalid, origin.isValid, (1...240).contains(query.limit) else { return [] }
        if region.overview && ![.cities, .all].contains(query.scope) { return [] }
        if let area = query.area, !area.isArea || !region.contains(area.point) { return [] }
        if let street = query.street, street.kind != "road" || !region.contains(street.point) { return [] }
        let reference = query.area?.point ?? query.street?.point ?? origin
        let cosine = cos(reference.latitude * .pi / 180)
        let order = "(c.lat-?1)*(c.lat-?1)+(c.lon-?2)*(c.lon-?2)*?3"
        var condition: String
        switch query.scope {
        case .all: condition = "1"
        case .cities:
            condition = region.overview ? "c.kind IN ('city','town','village','hamlet')" :
                "c.id IN ('node:315358390','node:1236703790','node:27524773')"
        case .areas: condition = "c.kind='settlement' AND c.id NOT IN ('node:315358390','node:1236703790','node:27524773')"
        case .streets: condition = "c.kind='road'"
        case .houses: condition = "c.number IS NOT NULL AND c.street IS NOT NULL AND c.street != ''"
        }
        if query.area != nil {
            condition += " AND c.lat BETWEEN ?1-0.028 AND ?1+0.028 AND (" + order + ")<=0.00074"
        }
        var keys = plan.terms
        // Resolve aliases on a street before looking for its houses, e.g.
        // Фидойлар улица -> Fidoiylar ko'chasi. A road record isn't a house.
        if !plan.exactStreet && (query.scope == .houses || (query.scope == .all && plan.house != nil)) {
            let suffix = plan.house.map { " " + $0 } ?? ""
            for term in plan.terms {
                var name = term
                if !suffix.isEmpty {
                    if name.hasSuffix(suffix) { name.removeLast(suffix.count) }
                    else if query.scope == .all { continue }
                }
                guard name.count >= 2 else { continue }
                let roads = try rows(db, "SELECT " + columns + """
                     FROM terms t JOIN cards c ON t.card=c.rid WHERE t.term>=?1 AND t.term<(?1||char(1114111))
                     AND c.kind='road' AND (t.term=?1 OR t.term LIKE ?1||' %') ORDER BY length(t.term),c.id LIMIT 24
                    """, [name], card)
                for road in roads where ([road.title] + road.aliases).contains(where: { AtlasAddressQuery.streetStem($0) == name }) {
                    let stem = AtlasAddressQuery.streetStem(road.title)
                    let key = stem + (query.scope == .all ? suffix : "")
                    if !stem.isEmpty && !keys.contains(key) && keys.count < 16 { keys.append(key) }
                }
            }
        }
        let stems = Set(keys.map(AtlasAddressQuery.streetStem))
        let maxRows = max(32, query.limit)
        let arguments = [String(reference.latitude), String(reference.longitude), String(cosine*cosine)]
        var matches: [String: (place: AtlasPlace, rank: Int, metres: Int)] = [:]
        for term in keys.isEmpty ? [""] : keys {
            try Task.checkCancellation()
            var params = arguments
            var filter = condition
            var source = " FROM cards c "
            var rank = "0"
            if !term.isEmpty {
                source = " FROM terms t JOIN cards c ON c.rid=t.card "
                filter += " AND t.term>=?4 AND t.term<(?4||char(1114111))"
                params.append(term)
                if term.split(separator: " ").last?.first?.isNumber == true {
                    filter += " AND (t.term=?4 OR t.term LIKE ?4||' %')"
                }
                rank = "min(t.term!=?4)"
            }
            if let name = query.streetName {
                params.append(name)
                filter += " AND c.street=?\(params.count)"
            }
            if query.scope == .houses, let house = plan.house {
                // SQLite's built-in lower() is ASCII-only. Match the numeric head
                // as a prefilter and compare the entire normalized number in Swift.
                let digits = String(house.prefix(while: { $0.isNumber }))
                params.append(digits)
                if digits == house {
                    filter += " AND (c.number=?\(params.count) OR c.number GLOB '[^0-9]*')"
                } else {
                    filter += " AND (c.number LIKE ?\(params.count)||'%' OR c.number GLOB '[^0-9]*')"
                }
            }
            let cityFirst = query.scope == .cities || region.overview ? "CASE c.kind WHEN 'city' THEN 0 WHEN 'town' THEN 1 ELSE 2 END," : ""
            let sql = "SELECT " + columns + "," + rank + " AS priority" + source + " WHERE " + filter +
                (term.isEmpty ? "" : " GROUP BY c.rid") + " ORDER BY priority," + cityFirst + order + ",c.id LIMIT " +
                String(query.scope == .houses && (plan.exactStreet || plan.house != nil) ? 2048 : maxRows)
            let found: [(AtlasPlace,Int)] = try rows(db, sql, params) {
                (try card($0), Int(sqlite3_column_int($0,13)))
            }
            for (item, priority) in found {
                try Task.checkCancellation()
                if let house = plan.house, let number = item.number, AtlasAddressQuery.houseKey(number) != house { continue }
                if plan.exactStreet || (query.scope == .houses && plan.house != nil && !keys.isEmpty), !stems.contains(AtlasAddressQuery.streetStem(item.street ?? "")) { continue }
                let metres = item.metres(from: reference)
                if query.area != nil && Double(metres) > AtlasAddressQuery.radius { continue }
                var rank = priority * 4
                if query.scope == .cities || region.overview {
                    rank += item.kind == "city" ? 0 : (item.kind == "town" ? 1 : 2)
                } else if query.scope == .all && plan.house != nil && priority == 0 && item.hasStreetNumber {
                    rank -= 1
                }
                if let old = matches[item.id], old.rank <= rank { continue }
                matches[item.id] = (item, rank, metres)
            }
        }
        let sorted = matches.values.sorted {
            if $0.rank != $1.rank { return $0.rank < $1.rank }
            if $0.metres != $1.metres { return $0.metres < $1.metres }
            return $0.place.id < $1.place.id
        }
        return sorted.prefix(query.limit).map { $0.place.localized(query.language) }
    }
}

extension AtlasCatalog {
    /// Preparing a compressed secondary city and validating SQLite may take
    /// time on a cold device. Never perform this work on the view's actor.
    nonisolated func openIndex(_ region: Region) async throws -> AtlasIndex {
        try Task.checkCancellation()
        let index = try AtlasIndex(catalog: self, region: region)
        try await index.validate()
        try Task.checkCancellation()
        return index
    }
}
