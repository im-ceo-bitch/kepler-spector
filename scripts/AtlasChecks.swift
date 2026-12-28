import Foundation

/// Host test of the same Swift code and the same SQLite pages read by the app.
/// No network, signing credentials, simulated trips or location services.
@main
struct AtlasChecks {
    static func main() async throws {
        guard CommandLine.arguments.count == 2 else { throw AtlasFailure.unavailable }
        let root = URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true)
        let catalog = try AtlasCatalog(root: root)
        let cache = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: cache) }
        var styles = 0
        for region in catalog.regions {
            let index = try AtlasIndex(catalog: catalog, region: region)
            try await index.validate()
            for language in region.locales {
                for dark in [false, true] {
                    let file = try catalog.styleURL(for: region, language: language, dark: dark, cache: cache)
                    let style = try JSONSerialization.jsonObject(with: Data(contentsOf: file)) as? [String: Any]
                    let sources = style?["sources"] as? [String:[String:String]]
                    let url = sources?["spector"]?["url"] ?? ""
                    let glyphs = style?["glyphs"] as? String ?? ""
                    precondition(url.hasPrefix("mbtiles:///") && url.hasSuffix("/" + region.id + "/map.mbtiles"))
                    precondition(glyphs.hasPrefix("file:///") && glyphs.hasSuffix("/glyphs/{fontstack}/{range}.pbf"))
                    precondition(!url.contains("http") && sources?.count == 1)
                    styles += 1
                }
            }
            let injection = try await index.search("' UNION SELECT fake, invalid --")
            precondition(injection.isEmpty)
            let sample = region.id == "uz-tashkent" ? "Фидоийлар кўчаси 29" :
                (region.id == "sa-national" ? "Jeddah" : "Amr Bin Umaia Azzamri Road ٧٠٥٤")
            let hits = try await index.search(sample)
            guard let target = hits.first else { throw AtlasFailure.index }
            let selected = try await index.inspect(target)
            precondition(region.contains(selected.place.point))
            precondition(selected.nearby.allSatisfy { $0.metres <= 75 && $0.id != target.id })
            if region.id == "uz-tashkent" {
                precondition(target.id == "relation:13068899" && target.number == "29")
                precondition(selected.doors.first?.id == "node:8990335511" && selected.doors.first?.linked == true)
                precondition(!selected.nearby.isEmpty)
                let same = try await index.search("Fidoiylar ko‘chasi 29")
                let shortened = try await index.search("Fidoiylar 29")
                precondition(same.first?.id == target.id && shortened.first?.id == target.id)
                let missing = try await index.search("Tuzel 1 mavzesi 37")
                let exact = try await index.search("Tuzel 1 mavzesi 37a")
                precondition(!missing.contains { $0.id == "relation:10463661" } && exact.first?.id == "relation:10463661")
                let hotel = try await index.search("Safar Hotel")
                precondition(hotel.first?.phone != nil && hotel.first?.website != nil)
            } else if region.id == "sa-riyadh-ruh" {
                precondition(target.id == "way:330086856" && selected.doors.count == 2)
                let restaurant = try await index.search("Pampa Grill")
                precondition(restaurant.first?.addressText != nil)
                let prose = try await index.search("3135 Abdullah Alsahmi Street")
                precondition(prose.first?.id == "056a6f23-34a7-40b6-b7f6-b41f896f25cd")
            } else {
                precondition(target.kind == "city" && selected.doors.isEmpty)
            }
            let unlinked = AtlasPlace(id: "way:9223372036854775807", kind: "building", title: "?", point: target.point, source: "OSM")
            let dropped = try await index.inspect(unlinked)
            precondition(dropped.place.address == nil && dropped.doors.isEmpty && dropped.place.id == unlinked.id)
            var refused = false
            do {
                _ = try await index.inspect(AtlasPlace(id: target.id, kind: "", title: "",
                                                      point: GeoPoint(latitude: 0, longitude: 0), source: ""))
            } catch AtlasFailure.index { refused = true }
            precondition(refused)
            print(region.id, target.id, "doors", selected.doors.count, "nearby", selected.nearby.count, "PASS")
        }
        print(styles, "localized light/dark styles PASS")
    }
}
