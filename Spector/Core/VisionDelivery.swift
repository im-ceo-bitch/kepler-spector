import Foundation
#if os(Linux)
import FoundationNetworking
#endif

extension AtlasCatalog {
    var preview: Bool {
        #if DEBUG
        return FileManager.default.fileExists(atPath: vision.appendingPathComponent("stand.json").path)
        #else
        return false
        #endif
    }

    // Nonisolated async work, including template reads, runs off the UI actor.
    func renderStyle(_ region: Region, language: String, dark: Bool, driving: Bool) async throws -> URL {
        let cache = FileManager.default.temporaryDirectory
        #if DEBUG
        if preview && !installed(region) {
            let config = try Data(contentsOf: vision.appendingPathComponent("stand.json"))
            let stand = try JSONDecoder().decode(VisionStand.self, from: config)
            return try await stand.style(catalog: self, region: region, language: language,
                                         dark: dark, driving: driving, cache: cache)
        }
        #endif
        return try styleURL(for: region, language: language, dark: dark, driving: driving, cache: cache)
    }
}

#if DEBUG
/// Separate from the authenticated taxi protocol. Nothing is read from defaults,
/// launch URLs, the pairing origin or the passenger cookie store.
struct VisionStand: Decodable {
    let base: String
    let sha256: String

    struct Online: Decodable {
        struct Entry: Decodable { let url, sha256: String }
        let schema, catalog, catalog_sha256: String
        let regions: [String: [String: Entry]]
    }
    struct Manifest: Decodable {
        struct Row: Decodable {
            struct Endpoint: Decodable { let root, tiles, scheme: String }
            let id, archive_sha256, mbtiles_sha256: String
            let graph_sha256: String?
            let online: Endpoint
        }
        let schema: String
        let regions: [Row]
    }

    private static func get(_ url: URL) async throws -> Data {
        let config = URLSessionConfiguration.ephemeral
        config.httpShouldSetCookies = false
        config.httpCookieStorage = nil
        config.urlCredentialStorage = nil
        config.urlCache = nil
        config.timeoutIntervalForResource = 15
        let session = URLSession(configuration: config, delegate: PassengerNoRedirect(), delegateQueue: nil)
        defer { session.finishTasksAndInvalidate() }
        let (data, response) = try await session.data(from: url)
        guard response.url == url, (response as? HTTPURLResponse)?.statusCode == 200 else { throw AtlasFailure.unavailable }
        return data
    }

    func style(catalog: AtlasCatalog, region: AtlasCatalog.Region, language: String, dark: Bool, driving: Bool,
               cache: URL, fetch: (URL) async throws -> Data = VisionStand.get) async throws -> URL {
        guard base.range(of: #"^https://[a-z0-9.-]+(?::[0-9]+)?(?:/[A-Za-z0-9_-]+)*/$"#, options: .regularExpression) != nil,
              URLComponents(string: base)?.host?.isEmpty == false, AtlasCatalog.digest(sha256)
        else { throw AtlasFailure.style }
        func read(_ path: String, digest: String) async throws -> Data {
            guard AtlasCatalog.digest(digest), let url = URL(string: base + path) else { throw AtlasFailure.style }
            let bytes = try await fetch(url)
            try Task.checkCancellation()
            guard bytes.count <= 1_048_576, PassengerDigest.hex(bytes) == digest else { throw AtlasFailure.style }
            return bytes
        }
        let (name, original) = try catalog.template(for: region, language: language, dark: dark, driving: driving)
        let decoder = JSONDecoder()
        let listing = try await read("online.json", digest: sha256)
        let online = try decoder.decode(Online.self, from: listing)
        guard online.schema == "spector.online.v1", online.catalog == base + "catalog.json",
              let entry = online.regions[region.id]?[name], AtlasCatalog.digest(entry.sha256),
              entry.url == base + "styles/" + entry.sha256 + ".json" else { throw AtlasFailure.style }
        let info = try await read("catalog.json", digest: online.catalog_sha256)
        let manifest = try decoder.decode(Manifest.self, from: info)
        guard manifest.schema == "spector.regions.v1", let row = manifest.regions.first(where: { $0.id == region.id }),
              row.archive_sha256 == region.archive_sha256, row.graph_sha256 == region.graph_sha256,
              row.mbtiles_sha256 == region.mbtiles_sha256, row.online.scheme == "xyz",
              row.online.root.range(of: #"^releases/[0-9a-f]{64}/$"#, options: .regularExpression) != nil,
              row.online.tiles == row.online.root + "XYZ/{z}/{x}/{y}.pbf" else { throw AtlasFailure.style }
        let bytes = try await read("styles/" + entry.sha256 + ".json", digest: entry.sha256)
        let root = base + row.online.root
        guard var expected = try JSONSerialization.jsonObject(with: original) as? [String: Any],
              let actual = try JSONSerialization.jsonObject(with: bytes) as? NSDictionary else { throw AtlasFailure.style }
        let source: [String: Any] = ["type": "vector", "scheme": "xyz", "tiles": [base + row.online.tiles],
            "bounds": region.bounds, "minzoom": region.minzoom, "maxzoom": region.maxzoom, "attribution": region.attribution]
        expected["sources"] = ["spector": source]
        expected["glyphs"] = root + "glyphs/{fontstack}/{range}.pbf"
        if !region.overview { expected["sprite"] = root + "sprite" }
        guard actual.isEqual(to: expected) else { throw AtlasFailure.style }
        let dir = cache.appendingPathComponent("spector-stand/" + sha256 + "/" + entry.sha256, isDirectory: true)
        // Apply local details only after comparing the entire network style with the
        // trusted template. Keep the exact original bytes for the base fallback.
        return try catalog.writeAtlasStyle(expected, for: region, template: name,
                                           templateHash: PassengerDigest.hex(original), folder: dir,
                                           network: (online.catalog_sha256, bytes))
    }
}
#endif

/// The passenger release stays authoritative, including its language filters,
/// source, zoom limits, sprites, label text, font stack and service area.
/// Apply Vision paint only where the layer identity and vector schema match.
extension SpectorMapRelease {
    func passengerStyle(language: String, dark: Bool, driving: Bool) async throws -> URL {
        guard let parts = URLComponents(url: tilejson, resolvingAgainstBaseURL: false),
              let host = parts.host, let directory = AtlasCatalog.resourceDirectory else { throw AtlasFailure.style }
        var originParts = URLComponents()
        originParts.scheme = "https"
        originParts.host = host
        originParts.port = parts.port
        let origin = try PassengerOrigin(originParts.string ?? "")
        try validate(origin: origin)
        let url = style(language: language, dark: dark)
        let config = URLSessionConfiguration.ephemeral
        config.httpCookieStorage = nil
        config.httpShouldSetCookies = false
        config.urlCredentialStorage = nil
        config.urlCache = nil
        config.timeoutIntervalForResource = 15
        let session = URLSession(configuration: config, delegate: PassengerNoRedirect(), delegateQueue: nil)
        defer { session.finishTasksAndInvalidate() }
        let (data, response) = try await session.data(from: url)
        guard response.url == url, (response as? HTTPURLResponse)?.statusCode == 200 else { throw AtlasFailure.unavailable }
        try Task.checkCancellation()
        let catalog = try AtlasCatalog(root: directory)
        let bytes = try painted(data: data, url: url, origin: origin, catalog: catalog,
                                language: language, dark: dark, driving: driving)
        let folder = FileManager.default.temporaryDirectory
            .appendingPathComponent("spector-passenger/" + version + "/" + PassengerDigest.hex(bytes), isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let name = (driving ? "drive-" : "style-") + self.language(language) + (dark ? "-dark.json" : ".json")
        let output = folder.appendingPathComponent(name)
        try bytes.write(to: output, options: .atomic)
        return output
    }

    func painted(data: Data, url: URL, origin: PassengerOrigin, catalog: AtlasCatalog,
                 language: String, dark: Bool, driving: Bool) throws -> Data {
        try validateStyleData(data, url: url, origin: origin)
        guard url == style(language: language, dark: dark),
              var doc = try JSONSerialization.jsonObject(with: data) as? [String: Any],
              var layers = doc["layers"] as? [[String: Any]] else { throw AtlasFailure.style }
        if let glyphs = doc["glyphs"] as? String {
            guard glyphs.hasPrefix(origin.url.absoluteString + "/") else { throw AtlasFailure.style }
        }

        let local = catalog.regions.first { !$0.overview && $0.contains(center) }
        if let local {
            let template = try catalog.template(for: local, language: language, dark: dark, driving: driving)
            guard let design = try JSONSerialization.jsonObject(with: template.data) as? [String: Any],
                  let reference = design["layers"] as? [[String: Any]] else { throw AtlasFailure.style }
            let byID = Dictionary(uniqueKeysWithValues: reference.compactMap { layer in
                (layer["id"] as? String).map { ($0, layer) }
            })
            for i in layers.indices {
                guard let id = layers[i]["id"] as? String, let type = layers[i]["type"] as? String else {
                    throw AtlasFailure.style
                }
                let source = layers[i]["source-layer"] as? String
                if let standard = byID[id], standard["type"] as? String == type,
                   standard["source-layer"] as? String == source {
                    if let paint = standard["paint"] { layers[i]["paint"] = paint }
                    if driving, let minimum = standard["minzoom"] as? Double {
                        layers[i]["minzoom"] = max(minimum, layers[i]["minzoom"] as? Double ?? 0)
                    }
                } else if driving && type == "line" && (source == "roads" || source == "transportation") {
                    // Older pilots call road layers by other names. Preserve
                    // their class filters and widths, boost the road colour.
                    var paint = layers[i]["paint"] as? [String: Any] ?? [:]
                    if !id.contains("casing") { paint["line-color"] = dark ? "#597696" : "#ffffff" }
                    layers[i]["paint"] = paint
                }
                if driving && ["places", "overture_places", "addresses"].contains(source ?? "") && type == "symbol" {
                    layers[i]["minzoom"] = max(15.0, layers[i]["minzoom"] as? Double ?? 0)
                }
            }
        }
        doc["layers"] = layers
        // Bind MapLibre to the exact XYZ template validated in discover().
        let source: [String: Any] = ["type": "vector", "scheme": "xyz",
            "tiles": [origin.url.absoluteString + "/maps/" + version + "/tiles/{z}/{x}/{y}.pbf"],
            "bounds": manifest.bounds, "minzoom": manifest.min_zoom, "maxzoom": manifest.max_zoom,
            "attribution": manifest.attribution]
        doc["sources"] = ["spector": source]
        return try JSONSerialization.data(withJSONObject: doc, options: [.sortedKeys])
    }
}
