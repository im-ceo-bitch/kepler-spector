import Foundation
import SQLite3

@main
struct AtlasAddressChecks {
    enum Failure: Error { case mismatch(String) }
    static func check(_ good: Bool, _ message: String) throws {
        if !good { throw Failure.mismatch(message) }
    }

    // Enumerate source rows independently of the query builder. Includes
    // businesses with a mapped house, repeated street/number pairs and Arabic.
    static func checkRiyadh(_ sa: AtlasDirectory) async throws {
        let file = try sa.catalog.database(sa.region)
        var db: OpaquePointer?
        guard sqlite3_open_v2(file.path, &db, SQLITE_OPEN_READONLY, nil) == SQLITE_OK else { throw Failure.mismatch("no data") }
        defer { sqlite3_close(db) }
        var statement: OpaquePointer?
        let sql = "SELECT id,street,number FROM cards WHERE length(street)>0 AND length(number)>0 ORDER BY id"
        guard sqlite3_prepare_v2(db, sql, -1, &statement, nil) == SQLITE_OK else { throw Failure.mismatch("address table") }
        defer { sqlite3_finalize(statement) }
        var count = 0
        var missed = [String]()
        while sqlite3_step(statement) == SQLITE_ROW {
            let id = String(cString: sqlite3_column_text(statement, 0))
            let street = String(cString: sqlite3_column_text(statement, 1))
            let number = String(cString: sqlite3_column_text(statement, 2))
            let query = AtlasAddressQuery(text: street, scope: .houses, number: number)
            let results = try await sa.index.lookup(query, near: sa.region.anchor)
            if !results.contains(where: { $0.id == id }) { missed.append(id + " " + street + " " + number) }
            count += 1
        }
        try check(missed.isEmpty && count == 253, "Riyadh recall: " + missed.joined(separator: ", "))
        print("PASS Riyadh street + number resolved", count, "of", count, "actual source rows")
    }

    @MainActor
    static func proposedReverseContract(_ region: AtlasCatalog.Region) throws {
        let coordinate = GeoPoint(latitude: 24.6771258, longitude: 46.6236055)
        let graph = region.graph_sha256!
        let gazetteer = String(repeating: "a", count: 64)
        let origin = try PassengerOrigin("https://passenger.invalid")
        let manifest = SpectorMapRelease.Manifest(schema_version: 1, graph_sha256: graph, gazetteer_sha256: gazetteer,
            bounds: region.bounds, min_zoom: 8, max_zoom: 16, source: .init(attribution: "Synthetic response"))
        let release = SpectorMapRelease(version: graph, manifest: manifest, tilejson: origin.endpoint("/tiles"),
            style_ar: origin.endpoint("/ar"), style_en: origin.endpoint("/en"), labels_available: false)
        func resolve(_ kind: String, pinned: Bool = true, complete: Bool = true) throws -> RidePlace {
            var address = ["street": "Amr Bin Umaia Azzamri Road", "city": "الرياض"]
            if complete { address["building_number"] = "7054" }
            var json: [String: Any] = [
                "graph_sha256": graph, "coordinate": ["lat": coordinate.latitude, "lon": coordinate.longitude],
                "label": "Different landmark", "nearby_distance_m": 17, "address_verified": false,
                "address_match": ["id": "way:330086856", "kind": kind, "address": address] as [String: Any]]
            if pinned { json["gazetteer_sha256"] = gazetteer }
            let data = try JSONSerialization.data(withJSONObject: json)
            let value = try JSONDecoder().decode(MobileMapService.ReverseResult.self, from: data)
            return try MobileMapService.checkedReverse(value, at: coordinate, release: release, language: "ar")
        }
        let mapped = try resolve("building_contains_pin")
        try check(mapped.name.contains("7054") && mapped.detail.contains("الرياض") && mapped.sourceID == nil &&
                  mapped.point == coordinate && mapped.addressVerified == false, "mapped pin without site or postal claim")
        for item in try [resolve("nearby"), resolve("address_point", pinned: false), resolve("address_point", complete: false)] {
            try check(item.detail == "Different landmark" && item.nearbyDistance == 17 && item.point == coordinate,
                      "incomplete or untrusted match")
        }
        print("PASS Debug only: proposed reverse contract using synthetic replies")
    }

    static func main() async throws {
        let catalog = try AtlasCatalog(root: URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true))
        func directory(_ key: String, _ cross: Bool = true) throws -> AtlasDirectory {
            let region = catalog.regions.first { $0.id == key }!
            return AtlasDirectory(catalog: catalog, region: region, index: try AtlasIndex(catalog: catalog, region: region),
                                  allowRegionChange: cross)
        }
        let sa = try directory("sa-riyadh-ruh"), uz = try directory("uz-tashkent"), ksa = try directory("sa-national")
        func items(_ dir: AtlasDirectory, _ query: AtlasAddressQuery) async throws -> [AtlasPlace] {
            try await dir.results(query, near: dir.region.anchor).map(\.place)
        }
        func expect(_ dir: AtlasDirectory, _ text: String, _ identity: String, _ scope: AtlasScope = .all,
                    _ number: String = "", _ lang: String = "en") async throws -> AtlasPlace {
            let rows = try await items(dir, AtlasAddressQuery(text: text, scope: scope, number: number, language: lang))
            guard let item = rows.first(where: { $0.id == identity }) else {
                throw Failure.mismatch("\(text) \(scope) \(number) expected \(identity) got \(rows.prefix(4).map { $0.title })")
            }
            return item
        }
        let start = Date()
        let home = "relation:13068899"
        for text in ["Ташкент, ул. Фидоийлар, д. 29", "29 Fidoiylar", "Fidoiylar ۲۹", "Фидойлар ٢٩",
                     "Toshkent Fidoiylar ko‘chasi 29", "Fidoiylar 29, Tashkent"] {
            _ = try await expect(uz, text, home)
        }
        let found = try await expect(uz, "Fidoiylar", home, .houses, "۲۹")
        let report = try await uz.index.inspect(found, language: "ru")
        try check(report.doors.first?.id == "node:8990335511" && report.nearbyArea?.place.isArea == true, "identity and area hint")
        try check(report.place.address == found.address && report.place.point == found.point, "never copy nearby street")
        let drop = AtlasPlace(id: "", kind: "pin", title: "Point", point: found.point, source: "Spector")
        let dropped = try await uz.index.inspect(drop)
        try check(dropped.place.address == nil && dropped.doors.isEmpty && dropped.place.point == found.point, "pin stays a pin")
        let street = try await expect(uz, "ул. Фидойлар", "local:road:9711", .streets, "", "ru")
        let houses = try await items(uz, AtlasAddressQuery(scope: .houses, number: "29", street: street))
        try check(houses.contains { $0.id == home } && houses.allSatisfy { $0.number == "29" }, "street -> house")
        for malformed in ["Fidoiylar 29/", "Fidoiylar 29-", "29/ Fidoiylar", "Fidoiylar 29//1"] {
            let output = try await items(uz, AtlasAddressQuery(text: malformed))
            try check(output.isEmpty, "malformed free-text house")
        }
        let partial = try await items(uz, AtlasAddressQuery(text: "Fidoiylar 2"))
        try check(!partial.isEmpty && !partial.contains { $0.id == home }, "atomic house")
        _ = try await expect(uz, "Qushbegi", "node:11052615606", .houses, "5a/1")
        _ = try await expect(uz, "Qushbegi 5a/1", "node:11052615606")
        _ = try await expect(sa, "شارع الكاف", "way:1274945518", .houses, "٩٤ ب")
        _ = try await expect(sa, "الكاف ٩٤ ب", "way:1274945518")
        for nearby in ["5a", "5a-1", "5a 1", "5a1", "5"] {
            let list = try await items(uz, AtlasAddressQuery(text: "Qushbegi", scope: .houses, number: nearby))
            try check(!list.contains { $0.id == "node:11052615606" }, "number punctuation changed")
        }
        let suffix = try await expect(uz, "Tuzel 1 mavzesi", "relation:10463661", .houses, "37А")
        for bad in ["37","37-1","37/1","37 A","37.","37%","37'","37а/","37 — 1"] {
            let rows = try await items(uz, AtlasAddressQuery(text: "Tuzel 1 mavzesi", scope: .houses, number: bad))
            try check(!rows.contains { $0.id == suffix.id }, "bad suffix \(bad)")
        }
        _ = try await expect(uz, "Заравшан", "way:44865278", .houses, "24")
        _ = try await expect(uz, "Чиланзарский район", "node:309372675", .areas)
        _ = try await expect(uz, "Ташкент", "node:27524773", .cities)
        _ = try await expect(sa, "الرياض", "node:315358390", .cities)
        _ = try await expect(sa, "اليرموك", "node:3856672158", .areas)
        let area = try await expect(sa, "Al Olaya", "node:1236703726", .areas, "", "ar")
        try check(area.title == "العليا", "Arabic label")
        let roads = try await items(sa, AtlasAddressQuery(scope: .streets, area: area))
        try check(!roads.isEmpty && roads.allSatisfy { $0.kind == "road" && $0.metres(from: area.point) <= 3000 }, "area radius")
        let outside = try await items(uz, AtlasAddressQuery(scope: .streets, area: area))
        try check(outside.isEmpty, "foreign region")
        let districtRoad = try await expect(sa, "العليا", "local:road:2552", .streets)
        try check(!districtRoad.isArea && districtRoad.id != area.id, "same name different kind")
        _ = try await expect(sa, "المازني", "local:road:8768", .streets)
        _ = try await expect(sa, "RUH", "way:471667957")
        _ = try await expect(sa, "RUH Terminal 1", "way:80575197")
        _ = try await expect(sa, "الصالة ١", "way:80575197")
        _ = try await expect(sa, "Riyadh, Amr Bin Umaia Azzamri Road ٧٠٥٤", "way:330086856")
        _ = try await expect(sa, "7054 Amr Bin Umaia Azzamri Road", "way:330086856")
        _ = try await expect(sa, "Amr Bin Umaia Azzamri", "way:330086856", .houses, "٧٠٥٤")
        let addressOnly = try await items(sa, AtlasAddressQuery(text: "Amr Bin Umaia", scope: .streets))
        let mappedName = addressOnly.compactMap(\.street).first
        try check(mappedName == "Amr Bin Umaia Azzamri Road", "street known only through addresses")
        let byName = try await items(sa, AtlasAddressQuery(scope: .houses, number: "7054", streetName: mappedName))
        try check(byName.first?.id == "way:330086856" && byName.allSatisfy { $0.street == mappedName }, "house group")
        let prose = try await expect(sa, "3135 Abdullah Alsahmi Street", "056a6f23-34a7-40b6-b7f6-b41f896f25cd")
        try check(!prose.hasStreetNumber && prose.addressText != nil, "unverified directory address")
        for (query, target) in [("Джедда","n1933393717"),("مكة","n4308338842"),("Medina","n4571693347")] {
            _ = try await expect(sa, query, target, .cities)
        }
        for (name, id) in [("Джедда", "n1933393717"), ("Makkah", "n4308338842"), ("مكة", "n4308338842")] {
            let output = try await items(sa, AtlasAddressQuery(text: name))
            try check(output.first?.id == id, "city before local streets for " + name)
        }
        let redirected = try await ksa.results(AtlasAddressQuery(text: "Riyadh", scope: .cities), near: ksa.region.anchor)
        try check(redirected.first?.regionID == sa.region.id && redirected.first?.place.id == "node:315358390", "city jump")
        let blocked = try await items(directory("sa-riyadh-ruh", false), AtlasAddressQuery(text: "Jeddah", scope: .cities))
        try check(blocked.isEmpty, "passenger can never switch by name")
        for scope in [AtlasScope.streets, .areas, .houses] {
            let list = try await items(ksa, AtlasAddressQuery(scope: scope))
            try check(list.isEmpty, "no addresses in overview")
        }
        for scope in AtlasScope.allCases {
            let list = try await items(uz, AtlasAddressQuery(text: "' OR 1=1 --", scope: scope))
            try check(list.isEmpty, "bound fields only")
        }
        let cancelled = Task { try await items(uz, AtlasAddressQuery(scope: .houses)) }
        cancelled.cancel()
        do { _ = try await cancelled.value; throw Failure.mismatch("cancel") }
        catch is CancellationError {}
        try proposedReverseContract(sa.region)
        try await checkRiyadh(sa)
        print("PASS Product 02: cities, areas, roads, houses, Arabic, Russian, English, release isolation, pin, directory, cancellation", Date().timeIntervalSince(start), "s")
    }
}
