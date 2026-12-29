import Foundation

/// Host test of the same Swift code and the same SQLite pages read by the app.
/// No network, signing credentials, simulated trips or location services.
@main
struct AtlasChecks {
    static func main() async throws {
        guard [2, 4].contains(CommandLine.arguments.count) else { throw AtlasFailure.unavailable }
        let root = URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true)
        let catalog = try AtlasCatalog(root: root)
        let cache = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: cache) }
        var styles = 0
        for region in catalog.regions {
            let index = try AtlasIndex(catalog: catalog, region: region)
            try await index.validate()
            let outside = try await index.coverage(at: GeoPoint(latitude: 0, longitude: 0), zoom: 15)
            let badZoom = try await index.coverage(at: region.anchor, zoom: .nan)
            precondition(outside == .outside && badZoom == .outside)
            for scene in catalog.display.scenes where scene.region == region.id {
                let target = GeoPoint(latitude: scene.center[1], longitude: scene.center[0])
                let result = try await index.coverage(at: target, zoom: scene.zoom)
                precondition(result == .local, scene.id)
            }
            for language in region.locales {
                for driving in region.overview ? [false] : [false, true] {
                for dark in [false, true] {
                    let file = try catalog.styleURL(for: region, language: language, dark: dark, driving: driving, cache: cache)
                    guard let style = try JSONSerialization.jsonObject(with: Data(contentsOf: file)) as? [String: Any],
                          let sources = style["sources"] as? [String:[String:Any]] else { throw AtlasFailure.style }
                    let url = sources["spector"]?["url"] as? String ?? ""
                    let glyphs = style["glyphs"] as? String ?? ""
                    precondition(url.hasPrefix("mbtiles:///") && url.hasSuffix("/" + region.id + "/map.mbtiles"))
                    precondition(glyphs.hasPrefix("file:///") && glyphs.hasSuffix("/glyphs/{fontstack}/{range}.pbf"))
                    precondition(!url.contains("http") && sources.count == (region.overview ? 1 : 2))
                    let template = try catalog.template(for: region, language: language, dark: dark, driving: driving)
                    precondition(file.lastPathComponent == template.name)
                    let folder = try verifyDetail(catalog, region, file, style, driving)
                    precondition(folder.lastPathComponent == PassengerDigest.hex(template.data))
                    if CommandLine.arguments.count == 4 {
                        try await checkOnline(catalog, region, language, dark, driving, cache)
                    }
                    styles += 1
                }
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
        precondition(styles == 28)
        try fallbackChecks(catalog, cache)
        try checkPassenger(catalog)
        print(styles, "Vision styles (24 enhanced city + 4 base overview), fallback, cache and passenger sources PASS")
        if CommandLine.arguments.count == 4 { print("28 staged online styles and rejection tests PASS") }
    }

    static func verifyDetail(_ catalog: AtlasCatalog, _ region: AtlasCatalog.Region, _ url: URL,
                             _ style: [String:Any], _ drive: Bool) throws -> URL {
        let folder = url.deletingLastPathComponent()
        guard let layers = style["layers"] as? [[String:Any]],
              let sources = style["sources"] as? [String:[String:Any]] else { throw AtlasFailure.style }
        let ids = layers.compactMap { $0["id"] as? String }
        precondition(ids.count == layers.count && Set(ids).count == ids.count)
        precondition(layers.allSatisfy { layer in
            guard let source = layer["source"] as? String else { return layer["type"] as? String == "background" }
            return sources[source] != nil
        })
        if region.overview {
            precondition(Set(sources.keys) == ["spector"] && !ids.contains("destination-labels"))
            return folder
        }
        let dir = catalog.vision.appendingPathComponent("extension")
        let hash = PassengerDigest.hex(try Data(contentsOf: dir.appendingPathComponent("extension.json")))
        precondition(folder.lastPathComponent == hash)
        precondition(style["sprite"] as? String == dir.appendingPathComponent("icons/sprite").absoluteString)
        precondition(Set(sources.keys) == ["spector", "spector-footprints-v1"])
        precondition(sources["spector-footprints-v1"]?["type"] as? String == "geojson")
        precondition(ids.contains("destination-labels") && ids.contains("house-numbers"))
        precondition(ids.contains("local-hotel-labels") == !drive && ids.contains("overture-labels") == !drive)
        precondition(ids.firstIndex(of: "spector-footprints-v1")! < ids.firstIndex(where: { $0.hasPrefix("road-") })!)
        let raw = try Data(contentsOf: dir.appendingPathComponent(region.id + ".json"))
        guard let doc = try JSONSerialization.jsonObject(with: raw) as? [String: Any],
              let profile = (doc["profiles"] as? [String:[String:Any]])?[url.lastPathComponent],
              let changed = profile["changed"] as? [String:NSDictionary] else { throw AtlasFailure.style }
        precondition(ids == profile["order"] as? [String])
        for (id, layer) in zip(ids, layers) {
            if let expected = changed[id] { precondition(expected.isEqual(to: layer)) }
        }
        return folder.deletingLastPathComponent()
    }

    static func fallbackChecks(_ catalog: AtlasCatalog, _ cache: URL) throws {
        // Deliberately corrupt a private copy. The base style must remain usable.
        let fm = FileManager.default
        let root = cache.appendingPathComponent("SpectorAtlas")
        let vision = cache.appendingPathComponent("SpectorVision")
        let region = catalog.regions.first { $0.id == "sa-riyadh-ruh" }!
        let folder = root.appendingPathComponent(region.id)
        try fm.createDirectory(at: folder, withIntermediateDirectories: true)
        try fm.copyItem(at: catalog.vision, to: vision)
        try fm.copyItem(at: catalog.root.appendingPathComponent("atlas.json"), to: root.appendingPathComponent("atlas.json"))
        // Only the path is needed here. Actual database reads are exercised above.
        try Data().write(to: folder.appendingPathComponent("map.mbtiles"))
        let isolated = try AtlasCatalog(root: root)
        let template = try isolated.template(for: region, language: "ar", dark: false, driving: false)
        let detail = vision.appendingPathComponent("extension")
        let paths = ["icons/sprite.json", "icons/sprite.png", "icons/sprite@2x.png", "icons/sprite@2x.json",
                     "sa-riyadh-ruh.json", "uz-tashkent.json", "extension.json"]
        for path in paths {
            let target = detail.appendingPathComponent(path)
            let old = try Data(contentsOf: target)
            try (old + Data([0])).write(to: target)
            let file = try isolated.styleURL(for: region, language: "ar", dark: false, cache: cache)
            let doc = try JSONSerialization.jsonObject(with: Data(contentsOf: file)) as! [String:Any]
            let sources = doc["sources"] as! [String:[String:Any]]
            precondition(file.deletingLastPathComponent().lastPathComponent == PassengerDigest.hex(template.data))
            precondition(doc["sprite"] as? String == folder.appendingPathComponent("sprite").absoluteString)
            precondition(Set(sources.keys) == ["spector"])
            try old.write(to: target)
        }
        // Even a valid local detail must not decorate a different online catalog.
        let doc = try JSONSerialization.jsonObject(with: template.data) as! [String:Any]
        let file = try isolated.writeAtlasStyle(doc, for: region, template: template.name,
                                               templateHash: PassengerDigest.hex(template.data), folder: cache,
                                               network: (String(repeating: "0", count: 64), template.data))
        let fallback = try Data(contentsOf: file)
        precondition(fallback == template.data)
    }

    static func checkOnline(_ catalog: AtlasCatalog, _ region: AtlasCatalog.Region, _ language: String,
                            _ dark: Bool, _ driving: Bool, _ cache: URL) async throws {
        let site = URL(fileURLWithPath: CommandLine.arguments[2], isDirectory: true)
        let base = CommandLine.arguments[3]
        let pin = PassengerDigest.hex(try Data(contentsOf: site.appendingPathComponent("online.json")))
        let stand = VisionStand(base: base, sha256: pin)
        var requests = [String]()
        func fetch(_ url: URL) throws -> Data {
            guard url.absoluteString.hasPrefix(base) else { throw AtlasFailure.style }
            let relative = String(url.absoluteString.dropFirst(base.count))
            requests.append(relative)
            return try Data(contentsOf: site.appendingPathComponent(relative))
        }
        let file = try await stand.style(catalog: catalog, region: region, language: language, dark: dark,
                                         driving: driving, cache: cache, fetch: fetch)
        precondition(requests.count == 3 && requests[0] == "online.json" && requests[1] == "catalog.json")
        precondition(requests[2].hasPrefix("styles/") && !requests.contains(where: { $0.contains("offline") }))
        let bytes = try Data(contentsOf: file)
        let downloaded = try Data(contentsOf: site.appendingPathComponent(requests[2]))
        precondition(requests[2] == "styles/" + PassengerDigest.hex(downloaded) + ".json")
        guard let original = try JSONSerialization.jsonObject(with: downloaded) as? [String:Any],
              let rendered = try JSONSerialization.jsonObject(with: bytes) as? [String:Any],
              let onlineSource = original["sources"] as? [String:NSDictionary],
              let resultSource = rendered["sources"] as? [String:NSDictionary] else { throw AtlasFailure.style }
        precondition(onlineSource["spector"] == resultSource["spector"])
        precondition(original["glyphs"] as? String == rendered["glyphs"] as? String)
        let directory = try verifyDetail(catalog, region, file, rendered, driving)
        precondition(directory.lastPathComponent == PassengerDigest.hex(downloaded))
        if region.overview { precondition(bytes == downloaded) }
        if language != "en" || driving || dark { return }
        for i in 0...4 {
            requests.removeAll()
            let subject = i == 3 ? VisionStand(base: base, sha256: String(repeating: "0", count: 64)) :
                (i == 4 ? VisionStand(base: "http://maps.invalid/", sha256: pin) : stand)
            do {
                _ = try await subject.style(catalog: catalog, region: region, language: language, dark: dark,
                                            driving: driving, cache: cache) { url in
                    var data = try fetch(url)
                    if requests.count == i + 1 { data.append(32) }
                    return data
                }
                preconditionFailure("modified bytes, invalid pin or HTTP accepted")
            } catch AtlasFailure.style { }
            if i == 4 { precondition(requests.isEmpty) }
        }
    }

    static func checkPassenger(_ catalog: AtlasCatalog) throws {
        let origin = try PassengerOrigin("https://passenger.invalid")
        let region = catalog.regions.first { $0.id == "sa-riyadh-ruh" }!
        let version = String(repeating: "a", count: 64)
        let manifest = SpectorMapRelease.Manifest(schema_version: 1, graph_sha256: version, gazetteer_sha256: version,
            bounds: region.bounds, min_zoom: 8, max_zoom: 16, source: .init(attribution: "Spector"))
        func url(_ name: String) -> URL { origin.endpoint("/maps/" + version + "/" + name + ".json") }
        let release = SpectorMapRelease(version: version, manifest: manifest, tilejson: url("tilejson"),
            style_ar: url("style-ar"), style_en: url("style-en"), labels_available: false,
            style_ar_dark: url("style-ar-dark"), style_en_dark: url("style-en-dark"))
        try release.validate(origin: origin)
        let background: [String: Any] = ["id": "background", "type": "background"]
        let road: [String: Any] = ["id": "road-major", "type": "line", "source": "spector", "source-layer": "roads"]
        var raw: [String: Any] = ["version": 8, "layers": [background, road],
            "sources": ["spector": ["type": "vector", "url": release.tilejson.absoluteString]]]
        var variants = Set<Data>()
        for dark in [false,true] {
            for driving in [false,true] {
                let input = try JSONSerialization.data(withJSONObject: raw)
                let output = try release.painted(data: input, url: release.style(language: "ar", dark: dark),
                    origin: origin, catalog: catalog, language: "ar", dark: dark, driving: driving)
                variants.insert(output)
                let doc = try JSONSerialization.jsonObject(with: output) as! [String: Any]
                let sources = doc["sources"] as! [String: [String: Any]]
                precondition(sources["spector"]?["tiles"] as? [String] ==
                    [origin.url.absoluteString + "/maps/" + version + "/tiles/{z}/{x}/{y}.pbf"])
                precondition(doc["glyphs"] == nil && doc["sprite"] == nil)
            }
        }
        precondition(variants.count == 4)
        raw["sources"] = ["foreign": ["type": "vector", "url": "https://other.invalid"]]
        do {
            _ = try release.painted(data: JSONSerialization.data(withJSONObject: raw), url: release.style_ar,
                                    origin: origin, catalog: catalog, language: "ar", dark: false, driving: true)
            preconditionFailure("foreign source accepted")
        } catch RideError.serviceUnavailable {}
    }
}
