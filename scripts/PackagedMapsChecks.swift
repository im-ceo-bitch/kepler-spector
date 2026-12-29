import Foundation

@main
struct PackagedMapsChecks {
    static func main() async throws {
        let app = URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true)
        let root = app.appendingPathComponent("SpectorAtlas")
        let cache = URL(fileURLWithPath: CommandLine.arguments[2], isDirectory: true)
        let catalog = try AtlasCatalog(root: root)
        let sa = catalog.regions.first { $0.id == "sa-riyadh-ruh" }!
        let uz = catalog.regions.first { $0.id == "uz-tashkent" }!
        let t = GeoPoint(latitude: 41.2415535, longitude: 69.3619801)
        let r = GeoPoint(latitude: 24.69065, longitude: 46.67533)
        let b = GeoPoint(latitude: 24.9628409, longitude: 46.7005984)

        func assertLink(_ target: MapHandoff, _ path: String, _ entries: [String:String], unified: Bool = true) {
            let url = target.appleURL(unified: unified)!
            let request = URLComponents(url: url, resolvingAgainstBaseURL: false)!
            precondition(request.scheme == "https" && request.host == "maps.apple.com" && request.path == path)
            precondition(request.user == nil && request.password == nil && request.fragment == nil && request.port == nil)
            let actual = Dictionary(uniqueKeysWithValues: (request.queryItems ?? []).map { ($0.name, $0.value!) })
            precondition(actual == entries)
        }
        let door = MapHandoff.target(selected: t, from: r, to: b, center: sa.anchor, zoom: 17)
        let trip = MapHandoff.target(from: r, to: b, center: sa.anchor, zoom: 15)
        let camera = MapHandoff.target(center: r, zoom: 33)
        let gps = MapHandoff.directions(nil, b)
        let rText = "24.6906500,46.6753300", bText = "24.9628409,46.7005984", tText = "41.2415535,69.3619801"
        assertLink(.browse, "/", [:])
        assertLink(door, "/place", ["coordinate":tText])
        assertLink(trip, "/directions", ["source":rText,"destination":bText,"mode":"driving"])
        assertLink(gps, "/directions", ["destination":bText,"mode":"driving"])
        assertLink(camera, "/frame", ["center":rText,"span":"0.0002000,0.0002000"])
        assertLink(.browse, "/", [:], unified: false)
        assertLink(door, "/", ["ll":tText,"q":tText], unified: false)
        assertLink(trip, "/", ["saddr":rText,"daddr":bText,"dirflg":"d"], unified: false)
        assertLink(gps, "/", ["daddr":bText,"dirflg":"d"], unified: false)
        assertLink(camera, "/", ["ll":rText,"z":"21"], unified: false)
        let badPoint = GeoPoint(latitude: 91, longitude: 0)
        for item in [MapHandoff.camera(t,.infinity), .camera(badPoint,13), .pin(badPoint),
                     .directions(.init(latitude: .nan, longitude: 0), b), .directions(r, badPoint)] {
            precondition(!item.isValid && item.url == nil && item.appleURL(unified: false) == nil)
        }
        precondition(MapHandoff.target(from:r, to:r, center:t, zoom:3) == .pin(r))
        precondition(MapHandoff.target(to:b, center:t, zoom:3) == .pin(b))
        precondition(MapHandoff.span(zoom: 14) > MapHandoff.span(zoom: 14.5))
        print("PASS Apple Maps, new and legacy links, entrance, A/B, bounds, no GPS or extra parameters")

        let saIndex = try await catalog.openIndex(sa)
        let visible = try await saIndex.coverage(at: r, zoom: 15)
        let saFile = try catalog.database(sa)
        precondition(visible == .local && saFile.path.hasPrefix(root.path))
        let archive = root.appendingPathComponent("uz-tashkent/map.sdz")
        let first = AtlasBundledCity()
        let file = try first.database(archive: archive, expected: uz.mbtiles_sha256, caches: cache)
        let hash = try AtlasPackArchive.digest(file)
        precondition(hash == uz.mbtiles_sha256)
        let bad = cache.appendingPathComponent("damaged.sdz")
        try Data([1, 2, 3]).write(to: bad)
        let other = cache.appendingPathComponent("fresh")
        do {
            _ = try first.database(archive: bad, expected: uz.mbtiles_sha256, caches: other)
            preconditionFailure("bad input activated")
        } catch {}
        try Data("broken cache".utf8).write(to: file)
        let restored = try AtlasBundledCity().database(archive: archive, expected: uz.mbtiles_sha256, caches: cache)
        let reloadHash = try AtlasPackArchive.digest(restored)
        precondition(reloadHash == uz.mbtiles_sha256)
        try FileManager.default.removeItem(at: restored.deletingLastPathComponent())
        let again = try first.database(archive: archive, expected: uz.mbtiles_sha256, caches: cache)
        precondition(again == file)
        let files = PreparedResourceCache(base: cache)
        let occupied = await files.usage()
        precondition(occupied[.tashkent] == 87_824_384)
        for (selected, guiding) in [("uz-tashkent", nil), ("sa-national", "uz-tashkent")] as [(String, String?)] {
            do {
                try await files.clear(.tashkent, selected: selected, guiding: guiding)
                preconditionFailure("removed active map")
            } catch {}
        }
        try await files.clear(.tashkent, selected: "sa-national", guiding: nil)
        let clean = await files.usage()
        precondition(clean.isEmpty && !FileManager.default.fileExists(atPath: again.path))
        let game = cache.appendingPathComponent("SpectorDrivePacked/" + DrivePackedAssets.manifestSHA256)
        try FileManager.default.createDirectory(at: game, withIntermediateDirectories: true)
        try Data([1,2,3]).write(to: game.appendingPathComponent("horn.wav"))
        let active = await files.usage()
        precondition(active[.drive] == 3)
        try await files.clear(.drive, selected: "sa-national", guiding: nil)
        let empty = await files.usage()
        precondition(empty.isEmpty && FileManager.default.fileExists(atPath: bad.path))
        print("PASS protected map use and scoped cache removal")
        print("PASS secondary city, stale data recovery, cache eviction and damaged package")

        let index = try await catalog.openIndex(uz)
        let coverage = try await index.coverage(at: t, zoom: 18)
        let houses = try await index.search("Fidoiylar 29")
        precondition(coverage == .local && houses.contains { $0.id == "relation:13068899" })
        var count = 0
        for city in catalog.regions {
            let db = try catalog.database(city)
            for language in city.locales {
                for drive in city.overview ? [false] : [false,true] {
                    for dark in [false,true] {
                        let url = try catalog.styleURL(for: city, language: language, dark: dark, driving: drive, cache: cache)
                        let object = try JSONSerialization.jsonObject(with: Data(contentsOf: url)) as! [String:Any]
                        let sources = object["sources"] as! [String:Any]
                        let vector = sources["spector"] as! [String:Any]
                        let mbtiles = vector["url"] as! String
                        let glyphs = object["glyphs"] as! String
                        precondition(mbtiles == db.absoluteString.replacingOccurrences(of: "file://", with: "mbtiles://", options:.anchored))
                        precondition(glyphs.contains("/SpectorAtlas/" + city.id + "/glyphs/"))
                        count += 1
                    }
                }
            }
        }
        precondition(count == 28)
        print("PASS Riyadh ready in place, local Tashkent address search, 28 styles using verified files")
    }
}
