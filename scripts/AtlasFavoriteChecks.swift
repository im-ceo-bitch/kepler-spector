import Foundation

@main
struct AtlasFavoriteChecks {
    enum Failure: Error { case check(String) }

    static func check(_ ok: Bool, _ message: String) throws {
        if !ok { throw Failure.check(message) }
    }
    static func expect(_ error: AtlasFavoriteError, _ work: () async throws -> Void) async throws {
        do {
            try await work()
            throw Failure.check("Expected \(error)")
        } catch let actual as AtlasFavoriteError {
            try check(actual == error, "Expected \(error), got \(actual)")
        }
    }

    static func main() async throws {
        let arguments = CommandLine.arguments.dropFirst()
        guard arguments.count >= 2, arguments.last == "-isolatedUnpairedUITest" else { throw Failure.check("paths") }
        for root in arguments.dropLast() {
            let catalog = try AtlasCatalog(root: URL(fileURLWithPath: root, isDirectory: true))
            try await verify(catalog)
            print("PASS Product 04 favorites: exact doors, pins, regions, restart, concurrent writes, rename, undo, stale maps, damaged archive", root)
        }
    }

    static func verify(_ catalog: AtlasCatalog) async throws {
        let sa = catalog.regions.first { $0.id == "sa-riyadh-ruh" }!
        let uz = catalog.regions.first { $0.id == "uz-tashkent" }!
        let index = try AtlasIndex(catalog: catalog, region: sa)
        let tashkent = try AtlasIndex(catalog: catalog, region: uz)
        func card(_ id: String, inUz: Bool = false) async throws -> AtlasSelection {
            let seed = AtlasPlace(id: id, kind: "building", title: "tap", point: inUz ? uz.anchor : sa.anchor, source: "test")
            return try await (inUz ? tashkent : index).inspect(seed, language: "en")
        }
        let house = try await card("way:330086856")
        try await checkRevisedDoors(try await card("way:380080481"), region: sa, index: index)
        let site = AtlasFavorite(selection: house, door: nil, region: sa)!
        let a = AtlasFavorite(selection: house, door: house.doors[0], region: sa)!
        let b = AtlasFavorite(selection: house, door: house.doors[1], region: sa)!
        try check(Set([site.id, a.id, b.id]).count == 3, "site versus entrances")
        try check(a.point == house.doors[0].point && b.point == house.doors[1].point &&
                  a.doorNumber == 1 && b.doorNumber == 2 && a.point != b.point, "numbered coordinates")
        try check(AtlasFavorite(selection: house, door: nil, region: uz) == nil, "wrong region")
        let aRU = AtlasFavorite(selection: house.translated("ru"), door: house.doors[0], region: sa)!
        try check(aRU.id == a.id, "identity independent of language")
        let fido = try await card("relation:13068899", inUz: true)
        let f = AtlasFavorite(selection: fido, door: fido.doors.first, region: uz)!
        try check(f.matches("Фидоийлар ٢٩") && !f.matches("Фидоийлар 30"), "transliterated filtering")
        try check(!f.matches("Fidoiylar 2") && !f.matches("Fidoiylar ٢٩/") && !a.matches("705") && a.matches("٧٠٥٤"),
                  "partial or malformed numbers must not select favorites")
        let owner = try await card("relation:8721742", inUz: true)
        let other = try await card("way:144067242", inUz: true)
        let shared = owner.doors.first { $0.id == "node:5919410873" }!
        let sharedOther = other.doors.first { $0.id == shared.id }!
        try check(AtlasFavorite(selection: other, door: shared, region: uz) == nil, "foreign doorway")
        let first = AtlasFavorite(selection: owner, door: shared, region: uz)!
        let second = AtlasFavorite(selection: other, door: sharedOther, region: uz)!
        try check(first.id != second.id, "same entrance at different sites remains distinct")
        let orphan = try await card("way:330157670")
        let pin = AtlasFavorite(selection: orphan, door: nil, region: sa, pinTitle: "Map point")!
        try check(pin.kind == "pin" && pin.name == "Map point" && pin.doorID == nil, "unindexed tap is a pin")
        let result = try await index.resolveFavorite(pin, language: "ar", pinTitle: "نقطة على الخريطة")
        try check(result.selection.place.title == "نقطة على الخريطة" && result.selection.place.id.isEmpty &&
                  result.selection.place.point == pin.point && result.door == nil, "localized pin without inherited ID")

        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        let file = folder.appendingPathComponent("bookmarks/places.json")
        defer { try? FileManager.default.removeItem(at: folder) }
        let store = AtlasFavorites(testFile: file)
        try check(try await store.list().isEmpty, "first launch")
        try await store.save(site, index: index)
        try await store.save(a, index: index)
        try await store.save(b, index: index)
        try await store.save(f, index: tashkent)
        try await store.save(pin, index: index)
        try check(try await store.list() == [pin, f, b, a, site], "newest first")
        try check(try await store.list(region: sa) == [pin, b, a, site], "regional selection")
        try check(try await store.list(region: uz) == [f], "restricted region")
        let relaunched = AtlasFavorites(testFile: file)
        try check(try await relaunched.list() == [pin, f, b, a, site], "persistent ordering")
        let restored = try await index.resolveFavorite(a, language: "ar")
        try check(restored.selection.place.id == house.place.id && restored.door == house.doors[0], "exact door on restore")
        try await expect(.stale) { _ = try await index.resolveFavorite(f, language: "en") }
        try await expect(.stale) { try await store.save(a, index: tashkent) }
        try await staleCases(a, index: index)

        try await store.rename(a, label: "  Дом ٩ 🏡  ")
        try await store.save(aRU, index: index)
        let renamed = try await store.list().first { $0.id == a.id }!
        try check(renamed.title == "Дом ٩ 🏡" && renamed.matches("дом 9") && renamed.matches("7054") && renamed.matches("🏡"),
                  "rename, search and duplicate save")
        try await expect(.conflict) { try await store.remove(a) }
        for invalid in ["A\nB", "x\u{202E}y", String(repeating: "Z", count: 65)] {
            try await expect(.invalidLabel) { try await store.rename(renamed, label: invalid) }
        }
        try await store.remove(renamed)
        try await expect(.conflict) { try await store.undo(b) }
        try await store.undo(renamed)
        try check(try await store.list() == [pin, f, b, renamed, site], "undo restores position and label")
        try await expect(.conflict) { try await store.undo(renamed) }
        try await store.rename(renamed, label: "  ")
        try check(try await store.list() == [pin, f, b, a, site], "blank resets label")
        try await store.remove(f)
        try await store.save(f, index: tashkent)
        try await expect(.conflict) { try await store.undo(f) }

        try await withThrowingTaskGroup(of: Void.self) { group in
            for item in [first, second, first, second, f] {
                group.addTask { try await store.save(item, index: tashkent) }
            }
            try await group.waitForAll()
        }
        try check(try await store.list().count == 7, "serialized saves across scenes")
        let hotel = try await card("way:334204107")
        try check(hotel.place.phone != nil && hotel.place.website != nil, "real contact sample")
        let hit = AtlasFavorite(selection: hotel, door: nil, region: sa)!
        try await store.save(hit, index: index)
        try await damagedCases(file, store: store, item: hit, index: index)

        let isolated = AtlasFavorites.shared
        try check(try await isolated.list().isEmpty, "debug session isolated from stored bookmarks")
        try await isolated.save(pin, index: index)
        try await isolated.remove(pin)
        try await limitCases(catalog)
    }

    static func checkRevisedDoors(_ site: AtlasSelection, region: AtlasCatalog.Region, index: AtlasIndex) async throws {
        guard let door = site.doors.last, door.id == "node:14085145726",
              let bookmark = AtlasFavorite(selection: site, door: door, region: region) else {
            throw Failure.check("current KAFD entry")
        }
        try check(bookmark.doorNumber == 3, "KAFD marker after exclusions")
        let original = try JSONSerialization.jsonObject(with: JSONEncoder().encode(bookmark)) as! [String: Any]
        func prior(_ id: String, _ number: Int, _ point: GeoPoint) throws -> AtlasFavorite {
            var row = original
            let p = try JSONSerialization.jsonObject(with: JSONEncoder().encode(point))
            row["entrance"] = ["id": id, "number": number, "point": p] as [String: Any]
            return try JSONDecoder().decode(AtlasFavorite.self, from: JSONSerialization.data(withJSONObject: row))
        }
        let legacy = try prior(door.id, 5, door.point)
        let restored = try await index.resolveFavorite(legacy, language: "ar")
        try check(legacy.doorNumber == 3 && restored.door == door && legacy.id == bookmark.id,
                  "old badge 5 restores only the original door, now badge 3")
        for stale in [
            try prior("node:14074434138", 3, .init(latitude: 24.7666262, longitude: 46.6432736)),
            try prior("node:14074434140", 4, .init(latitude: 24.7667282, longitude: 46.6435628))
        ] {
            try check(!stale.isCurrent(in: region) && stale.doorNumber == nil, "excluded door unavailable")
            try await expect(.stale) { _ = try await index.resolveFavorite(stale, language: "en") }
            try await expect(.stale) { try await AtlasFavorites(testFile: nil).save(stale, index: index) }
        }
        for stale in [try prior(door.id, 5, site.place.point), try prior(door.id, 4, door.point)] {
            try await expect(.stale) { _ = try await index.resolveFavorite(stale, language: "en") }
        }
    }

    static func staleCases(_ item: AtlasFavorite, index: AtlasIndex) async throws {
        let bytes = try JSONEncoder().encode(item)
        let original = try JSONSerialization.jsonObject(with: bytes) as! [String: Any]
        for variant in 0...6 {
            var edited = original
            var entrance = original["entrance"] as! [String: Any]
            switch variant {
            case 0: edited["release"] = String(repeating: "a", count: 64)
            case 1: edited["siteID"] = "way:99999999999999999"
            case 2: edited["sitePoint"] = entrance["point"]
            case 3: entrance["point"] = original["sitePoint"]
            case 4: entrance["number"] = 2
            case 5: entrance["id"] = "node:99999999999999999"
            default: edited["kind"] = "hotel"
            }
            edited["entrance"] = entrance
            let stale = try JSONDecoder().decode(AtlasFavorite.self, from: JSONSerialization.data(withJSONObject: edited))
            try await expect(.stale) { _ = try await index.resolveFavorite(stale, language: "en") }
        }
    }

    static func damagedCases(_ file: URL, store: AtlasFavorites, item: AtlasFavorite, index: AtlasIndex) async throws {
        let bytes = try Data(contentsOf: file)
        var original = try JSONSerialization.jsonObject(with: bytes) as! [String: Any]
        let data = Data(base64Encoded: original["payload"] as! String)!
        let rows = try JSONSerialization.jsonObject(with: data) as! [[String: Any]]
        let allowed = Set(["kind","name","label","sitePoint","siteID","regionID","release","entrance"])
        try check(rows.allSatisfy { Set($0.keys).isSubset(of: allowed) }, "no contact, route or passenger records")
        original["checksum"] = String(repeating: "0", count: 64)
        for corrupt in [Data(), Data("{}".utf8), try JSONSerialization.data(withJSONObject: original),
                        Data(repeating: 0, count: 1_500_001)] {
            try corrupt.write(to: file)
            try await expect(.unavailable) { _ = try await store.list() }
            try await expect(.unavailable) { try await store.save(item, index: index) }
            try check(try Data(contentsOf: file) == corrupt, "preserve unreadable data")
        }
        let sibling = file.deletingLastPathComponent().appendingPathComponent("other")
        try bytes.write(to: sibling)
        try FileManager.default.removeItem(at: file)
        try FileManager.default.createSymbolicLink(at: file, withDestinationURL: sibling)
        try await expect(.unavailable) { try await store.remove(item) }
        try check(try Data(contentsOf: sibling) == bytes, "symlink must not redirect bookmark operations")
    }

    static func limitCases(_ catalog: AtlasCatalog) async throws {
        let country = catalog.regions.first { $0.overview }!
        let index = try AtlasIndex(catalog: catalog, region: country)
        let store = AtlasFavorites(testFile: nil)
        func pin(_ number: Int) -> AtlasFavorite {
            let point = GeoPoint(latitude: country.anchor.latitude, longitude: country.anchor.longitude + 0.000001 * Double(number))
            let place = AtlasPlace(id: "", kind: "pin", title: "Map pin", point: point, source: "Spector")
            return AtlasFavorite(selection: .init(place: place, doors: [], nearby: [], indexed: false),
                                 door: nil, region: country)!
        }
        for number in 0..<AtlasFavorites.limit {
            try await store.save(pin(number), index: index)
        }
        try await expect(.full) { try await store.save(pin(AtlasFavorites.limit), index: index) }
        try check(try await store.list().last == pin(0), "no silent eviction")
    }
}
