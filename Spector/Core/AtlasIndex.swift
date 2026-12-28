import Foundation
import SQLite3

struct AtlasPlace: Sendable, Equatable, Identifiable {
    let id, kind, title: String
    let point: GeoPoint
    let source: String
    var street: String?
    var number: String?
    var phone: String?
    var website: String?
    var hours: String?
    var addressText: String?
    var address: String? {
        let components = [street, number].compactMap { $0 }.filter { !$0.isEmpty }
        return components.isEmpty ? addressText : components.joined(separator: ", ")
    }
}

struct AtlasDoor: Sendable, Identifiable {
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
    private let region: AtlasCatalog.Region

    init(catalog: AtlasCatalog, region: AtlasCatalog.Region) throws {
        self.region = region
        file = try catalog.database(region)
    }

    private func rows<T>(_ db: OpaquePointer, _ sql: String, _ params: [String],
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

    private func value(_ stmt: OpaquePointer, _ column: Int32) -> String? {
        guard let pointer = sqlite3_column_text(stmt, column) else { return nil }
        return String(cString: pointer)
    }
    private func text(_ stmt: OpaquePointer, _ column: Int32) throws -> String {
        guard let string = value(stmt, column) else { throw AtlasFailure.index }
        return string
    }

    private func withDatabase<T>(_ perform: (OpaquePointer) throws -> T) throws -> T {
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

    private func point(_ stmt: OpaquePointer, _ column: Int32) throws -> GeoPoint {
        let p = GeoPoint(latitude: sqlite3_column_double(stmt,column+1), longitude: sqlite3_column_double(stmt,column))
        guard region.contains(p) else { throw AtlasFailure.index }
        return p
    }
    private let columns = "c.id,c.kind,c.title,c.lon,c.lat,c.source,c.street,c.number,c.phone,c.website,c.hours,c.address_text"

    private func card(_ stmt: OpaquePointer) throws -> AtlasPlace {
        try AtlasPlace(id: text(stmt,0), kind: text(stmt,1), title: text(stmt,2), point: point(stmt,3),
                       source: text(stmt,5), street: value(stmt,6), number: value(stmt,7), phone: value(stmt,8),
                       website: value(stmt,9), hours: value(stmt,10), addressText: value(stmt,11))
    }

    func search(_ input: String) throws -> [AtlasPlace] {
        let term = AtlasTerms.fold(input)
        guard term.count >= 2 else { return [] }
        return try withDatabase { db in
            // Numeric suffixes are atomic, so a query ending in 37 never resolves to 37a.
            let number = term.split(separator: " ").last.map(String.init) ?? ""
            let strict = number.first?.isNumber == true
            let sql = "SELECT " + columns + """
                 FROM terms t JOIN cards c ON c.rowid=t.card
                 WHERE t.term>=?1 AND t.term<(?1||char(1114111))
                   AND (?2='' OR c.number IS NULL OR t.term=?1 OR t.term LIKE ?1||' %')
                 GROUP BY c.rowid ORDER BY min(t.term!=?1),length(c.title),c.id LIMIT 12
                """
            return try rows(db, sql, [term, strict ? number : ""], card)
        }
    }

    func inspect(_ candidate: AtlasPlace) throws -> AtlasSelection {
        guard region.contains(candidate.point) else { throw AtlasFailure.index }
        return try withDatabase { db in
            let result = try rows(db, "SELECT " + columns + " FROM cards c WHERE c.id=?1 LIMIT 1", [candidate.id], card)
            // Never copy a neighbour's address onto an unnamed polygon or a dropped pin.
            let place = result.first ?? candidate
            let doors: [AtlasDoor] = try rows(db, """
                SELECT id,lon,lat,kind,linked FROM doors WHERE site_id=?1
                ORDER BY kind='main_entrance' DESC,id LIMIT 12
                """, [place.id]) {
                try AtlasDoor(id: text($0,0), point: point($0,1), main: text($0,3) == "main_entrance",
                              linked: sqlite3_column_int($0,4) == 1)
            }
            let p = place.point
            let cosLat = cos(p.latitude * .pi / 180)
            let vicinity = try rows(db, "SELECT " + columns + """
                 FROM cards c WHERE c.lat BETWEEN ?1 AND ?2 AND c.lon BETWEEN ?3 AND ?4
                 AND c.id!=?5 AND c.kind!='road' LIMIT 256
                """, [String(p.latitude-0.0007),String(p.latitude+0.0007),String(p.longitude-0.001),
                      String(p.longitude+0.001),place.id],card)
            let nearby: [AtlasNearby] = vicinity.compactMap { other in
                let metres = hypot(other.point.latitude-p.latitude, (other.point.longitude-p.longitude)*cosLat)*111195
                return metres <= 75 ? AtlasNearby(place: other, metres: Int(metres.rounded())) : nil
            }
            return AtlasSelection(place: place, doors: doors, nearby: Array(nearby.sorted { $0.metres < $1.metres }.prefix(3)))
        }
    }
    func validate() throws { try withDatabase { _ in () } }
}
