import Foundation

enum AtlasFailure: Error {
    case catalog, style, index, unavailable
}

/// The reader owns an immutable, verified version. A replacement or a
/// removal cannot reclaim files while MapLibre or guidance still needs them.
final class AtlasPackLease: Sendable {
    let regionID: String
    let directory: URL
    private let release: @Sendable () -> Void
    init(regionID: String, directory: URL, release: @escaping @Sendable () -> Void) {
        self.regionID = regionID
        self.directory = directory
        self.release = release
    }
    deinit { release() }
}

/// Read-only Spector atlas. Never reuses a passenger token or an ordering session.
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
    struct Display: Decodable, Sendable {
        let schema, release, base_atlas_sha256: String
        let files: [String: String]
        let scenes: [Scene]
        struct Scene: Decodable, Sendable {
            let id, region, lang: String
            let center: [Double]
            let zoom: Double
        }
    }
    let display: Display
    let vision: URL
    let root: URL
    let regions: [Region]
    private(set) var pack: AtlasPackLease?

    func using(_ pack: AtlasPackLease) -> AtlasCatalog {
        var selected = self
        selected.pack = pack
        return selected
    }

    func installed(_ region: Region) -> Bool { pack?.regionID == region.id }

    static let displayDigest = "5de95b9fe4afb5877399df51d4501cadd16860676e3d4deaee997b77b25fcaab"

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
        let vision = root.deletingLastPathComponent().appendingPathComponent("SpectorVision", isDirectory: true)
        let bytes = try Data(contentsOf: vision.appendingPathComponent("display.json"))
        guard PassengerDigest.hex(bytes) == Self.displayDigest
        else { throw AtlasFailure.style }
        let display = try JSONDecoder().decode(Display.self, from: bytes)
        guard display.schema == "spector.maps.display.v1", display.release == "vision-01",
              PassengerDigest.hex(data) == display.base_atlas_sha256 else { throw AtlasFailure.catalog }
        self.display = display
        self.vision = vision
        self.root = root
        self.regions = keys.compactMap { key in value.regions.first { $0.id == key } }
    }

    func database(_ region: Region) throws -> URL {
        guard regions.contains(region) else { throw AtlasFailure.catalog }
        let atlas = pack.flatMap { $0.regionID == region.id ? $0.directory.appendingPathComponent("SpectorAtlas") : nil } ?? root
        let file = atlas.appendingPathComponent(region.id).appendingPathComponent("map.mbtiles")
        #if SPECTOR_COMPACT_ASSETS
        if region.id == "uz-tashkent", !installed(region), !FileManager.default.fileExists(atPath: file.path) {
            guard let caches = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first else {
                throw AtlasFailure.unavailable
            }
            return try AtlasBundledCity.shared.database(archive: file.deletingPathExtension().appendingPathExtension("sdz"),
                                                        expected: region.mbtiles_sha256, caches: caches)
        }
        #endif
        guard FileManager.default.isReadableFile(atPath: file.path) else { throw AtlasFailure.unavailable }
        return file
    }

    func template(for region: Region, language: String, dark: Bool, driving: Bool) throws -> (name: String, data: Data) {
        guard regions.contains(region), !region.overview || !driving else { throw AtlasFailure.style }
        let name = (driving ? "drive-" : "style-") + region.language(for: language) + (dark ? "-dark" : "") + ".json"
        let path = "styles/" + region.id + "/" + name
        guard let digest = display.files[path] else { throw AtlasFailure.style }
        let data = try Data(contentsOf: vision.appendingPathComponent(path))
        guard PassengerDigest.hex(data) == digest else { throw AtlasFailure.style }
        return (name, data)
    }

    /// Keep template integrity independent of the app install's sandbox URL.
    func styleURL(for region: Region, language: String, dark: Bool, driving: Bool = false, cache: URL) throws -> URL {
        let db = try database(region)
        // Sprites and fonts remain in the signed bundle even when the
        // optional city database is materialized into the local cache.
        let folder = installed(region) ? db.deletingLastPathComponent() : root.appendingPathComponent(region.id, isDirectory: true)
        let (name, data) = try template(for: region, language: language, dark: dark, driving: driving)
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
        let namespace = pack.flatMap { $0.regionID == region.id ? $0.directory.lastPathComponent : nil }
        let out = cache.appendingPathComponent("spector-atlas", isDirectory: true)
            .appendingPathComponent(namespace ?? "bundled", isDirectory: true)
            .appendingPathComponent(region.mbtiles_sha256, isDirectory: true)
        let digest = PassengerDigest.hex(data)
        return try writeAtlasStyle(style, for: region, template: name, templateHash: digest,
                                   folder: out.appendingPathComponent(digest, isDirectory: true))
    }
}

extension AtlasCatalog {
    /// Both local and staged styles reach this point only after base validation.
    /// Cache the optional result separately. Missing or mismatched detail data
    /// leaves the verified renderer, tile source and original sprites intact.
    func writeAtlasStyle(_ base: [String: Any], for region: Region, template: String, templateHash: String,
                         folder: URL, network: (catalog: String, bytes: Data)? = nil) throws -> URL {
        guard folder.isFileURL else { throw AtlasFailure.style }
        var detail: Data?
        if !region.overview {
            #if DEBUG
            let enabled = !ProcessInfo.processInfo.arguments.contains("-spectorBaseMap")
            #else
            let enabled = true
            #endif
            if enabled {
                detail = try? VisionCityDetail.apply(to: base, directory: vision.appendingPathComponent("extension"),
                    region: region, name: template, baseHash: templateHash, networkCatalog: network?.catalog)
            }
        }
        let directory = detail == nil ? folder : folder.appendingPathComponent(VisionCityDetail.digest, isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let file = directory.appendingPathComponent(template)
        let bytes = try detail ?? network?.bytes ?? JSONSerialization.data(withJSONObject: base, options: [.sortedKeys])
        try bytes.write(to: file, options: .atomic)
        return file
    }
}

/// Immutable, host-independent changes to the two city styles. No recipe for
/// route context is activated without an authoritative response for that trip.
private enum VisionCityDetail {
    static let digest = "1bec843524136c439b460dcebbbb0d3bf994732a85d1652df618006ec39831fe"
    static let catalog = "d6a2a208c958345ba9b55264a7a602171d61745470d97d98ac68f8e92700204b"
    static let footprintID = "spector-footprints-v1"
    typealias Object = [String: Any]

    struct Manifest: Decodable {
        let schema, catalog_sha256, display_sha256: String
        let regions, files: [String: String]
    }

    static func apply(to base: Object, directory: URL, region: AtlasCatalog.Region,
                      name: String, baseHash: String, networkCatalog: String?) throws -> Data {
        func read(_ file: String, expected: String) throws -> Data {
            let data = try Data(contentsOf: directory.appendingPathComponent(file))
            guard data.count < 1_048_576, PassengerDigest.hex(data) == expected else { throw AtlasFailure.style }
            return data
        }
        let manifest = try JSONDecoder().decode(Manifest.self, from: read("extension.json", expected: digest))
        let regions = ["sa-riyadh-ruh": "sa-riyadh-ruh.json", "uz-tashkent": "uz-tashkent.json"]
        let icons = ["icons/sprite.json", "icons/sprite.png", "icons/sprite@2x.json", "icons/sprite@2x.png"]
        guard manifest.schema == "spector.maps.extension.v1", manifest.regions == regions,
              manifest.display_sha256 == AtlasCatalog.displayDigest, manifest.catalog_sha256 == catalog,
              networkCatalog == nil || networkCatalog == catalog, let city = regions[region.id],
              Set(manifest.files.keys) == Set(regions.values).union(icons)
        else { throw AtlasFailure.style }

        var record: Data?
        for (path, hash) in manifest.files {
            let data = try read(path, expected: hash)
            if path == city { record = data }
        }
        guard let record, let payload = try JSONSerialization.jsonObject(with: record) as? Object,
              payload["archive_sha256"] as? String == region.archive_sha256,
              let graph = region.graph_sha256, payload["graph_sha256"] as? String == graph,
              payload["attribution"] as? String == region.attribution,
              let profiles = payload["profiles"] as? [String: Object], let patch = profiles[name],
              patch["base_sha256"] as? String == baseHash,
              let order = patch["order"] as? [String], let changed = patch["changed"] as? [String: Object],
              let original = base["layers"] as? [Object], var sources = base["sources"] as? [String: Object],
              Set(sources.keys) == ["spector"] else { throw AtlasFailure.style }
        var indexed = [String: Object]()
        for layer in original {
            guard let id = layer["id"] as? String, indexed[id] == nil else { throw AtlasFailure.style }
            indexed[id] = layer
        }
        // Drive profiles deliberately replace the general POI layer with the
        // smaller destination set. No other base layer may disappear.
        if name.hasPrefix("drive-") { indexed.removeValue(forKey: "overture-labels") }
        for (id, layer) in changed {
            guard layer["id"] as? String == id else { throw AtlasFailure.style }
            indexed[id] = layer
        }
        guard order.count == indexed.count, Set(order) == Set(indexed.keys) else { throw AtlasFailure.style }
        if let footprints = payload["footprints"] as? Object {
            guard footprints["type"] as? String == "geojson", let data = footprints["data"] as? Object,
                  data["type"] as? String == "FeatureCollection", data["features"] is [Object],
                  let fill = order.firstIndex(of: footprintID), let roads = order.firstIndex(of: "road-minor-casing"),
                  fill < roads else { throw AtlasFailure.style }
            sources[footprintID] = footprints
        }
        let layers = try order.map { id -> Object in
            guard let layer = indexed[id] else { throw AtlasFailure.style }
            if let source = layer["source"] {
                guard let key = source as? String, sources[key] != nil else { throw AtlasFailure.style }
            } else if layer["type"] as? String != "background" { throw AtlasFailure.style }
            return layer
        }
        var result = base
        result["sources"] = sources
        result["layers"] = layers
        result["sprite"] = directory.appendingPathComponent("icons/sprite").absoluteString
        return try JSONSerialization.data(withJSONObject: result, options: [.sortedKeys])
    }
}
