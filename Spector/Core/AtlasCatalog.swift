import Foundation

enum AtlasFailure: Error {
    case catalog, style, index, unavailable
}

/// Read-only, app-bundled pilot. Never reuses a passenger token or an ordering session.
struct AtlasCatalog: Sendable {
    struct Region: Decodable, Hashable, Identifiable, Sendable {
        let id: String
        let bounds, center: [Double]
        let minzoom, maxzoom: Int
        let locales: [String]
        let attribution, archive_sha256, mbtiles_sha256: String
        let graph_sha256: String?
        var overview: Bool { id == "sa-national" }
        var anchor: GeoPoint { GeoPoint(latitude: center[1], longitude: center[0]) }

        func contains(_ point: GeoPoint) -> Bool {
            bounds.count == 4 && point.isValid && bounds[0] <= point.longitude && point.longitude <= bounds[2]
                && bounds[1] <= point.latitude && point.latitude <= bounds[3]
        }
        func language(for request: String) -> String {
            if locales.contains(request) { return request }
            return locales.first(where: { $0.hasPrefix(request + "-") }) ?? (locales.contains("en") ? "en" : locales[0])
        }
        func validate() throws {
            let supported: Set<String> = ["ar", "en", "ru", "uz-Latn", "uz-Cyrl"]
            guard bounds.count == 4, bounds.allSatisfy(\.isFinite),
                  bounds[0] >= -180, bounds[2] <= 180, bounds[0] < bounds[2],
                  bounds[1] >= -85, bounds[3] <= 85, bounds[1] < bounds[3],
                  center.count == 2, contains(anchor), (0...22).contains(minzoom), (minzoom...22).contains(maxzoom),
                  !locales.isEmpty, Set(locales).isSubset(of: supported), Set(locales).count == locales.count,
                  !attribution.isEmpty, AtlasCatalog.digest(archive_sha256), AtlasCatalog.digest(mbtiles_sha256),
                  overview ? graph_sha256 == nil : AtlasCatalog.digest(graph_sha256 ?? "")
            else { throw AtlasFailure.catalog }
        }
    }

    private struct Manifest: Decodable { let schema: Int; let regions: [Region] }
    let root: URL
    let regions: [Region]

    static func digest(_ s: String) -> Bool {
        s.utf8.count == 64 && s.utf8.allSatisfy { (48...57).contains($0) || (97...102).contains($0) }
    }

    static var resourceDirectory: URL? {
        Bundle.main.resourceURL?.appendingPathComponent("SpectorAtlas", isDirectory: true)
    }

    init(root: URL) throws {
        guard root.isFileURL else { throw AtlasFailure.catalog }
        let data = try Data(contentsOf: root.appendingPathComponent("atlas.json"))
        guard data.count < 262144 else { throw AtlasFailure.catalog }
        let value = try JSONDecoder().decode(Manifest.self, from: data)
        let keys = ["uz-tashkent", "sa-riyadh-ruh", "sa-national"]
        guard value.schema == 1, value.regions.count == keys.count,
              Set(value.regions.map(\.id)) == Set(keys) else { throw AtlasFailure.catalog }
        for r in value.regions { try r.validate() }
        self.root = root
        self.regions = keys.compactMap { key in value.regions.first { $0.id == key } }
    }

    func database(_ region: Region) throws -> URL {
        guard regions.contains(region) else { throw AtlasFailure.catalog }
        let file = root.appendingPathComponent(region.id).appendingPathComponent("map.mbtiles")
        guard FileManager.default.isReadableFile(atPath: file.path) else { throw AtlasFailure.unavailable }
        return file
    }

    /// MapLibre reads local file and mbtiles URLs. The sandbox prefix changes on install,
    /// so resolve only the bundled templates at runtime, outside the signed app resources.
    func styleURL(for region: Region, language: String, dark: Bool, cache: URL) throws -> URL {
        let db = try database(region)
        let folder = db.deletingLastPathComponent()
        let name = "style-" + region.language(for: language) + (dark ? "-dark" : "") + ".json"
        let data = try Data(contentsOf: folder.appendingPathComponent(name))
        guard data.count < 1_048_576, cache.isFileURL,
              var style = try JSONSerialization.jsonObject(with: data) as? [String: Any],
              style["version"] as? Int == 8, style["imports"] == nil,
              let sources = style["sources"] as? [String: [String: String]],
              sources == ["spector": ["type": "vector", "url": "mbtiles://spector"]],
              style["glyphs"] as? String == "asset://spector/{fontstack}/{range}.pbf",
              let layers = style["layers"] as? [[String: Any]], !layers.isEmpty,
              layers.allSatisfy({ $0["source"] == nil || $0["source"] as? String == "spector" })
        else { throw AtlasFailure.style }
        if let sprite = style["sprite"] {
            guard sprite as? String == "asset://spector/sprite" else { throw AtlasFailure.style }
            style["sprite"] = folder.appendingPathComponent("sprite").absoluteString
        }
        let mbtiles = db.absoluteString.replacingOccurrences(of: "file://", with: "mbtiles://", options: .anchored)
        style["sources"] = ["spector": ["type":"vector", "url":mbtiles]]
        style["glyphs"] = folder.appendingPathComponent("glyphs", isDirectory: true).absoluteString + "{fontstack}/{range}.pbf"
        let out = cache.appendingPathComponent("spector-atlas", isDirectory: true)
            .appendingPathComponent(region.mbtiles_sha256, isDirectory: true)
        try FileManager.default.createDirectory(at: out, withIntermediateDirectories: true)
        let file = out.appendingPathComponent(name)
        try JSONSerialization.data(withJSONObject: style, options: [.sortedKeys]).write(to: file, options: .atomic)
        return file
    }
}
