import Foundation

/// These are Spector Maps Vision 01 regional releases, independent of both
/// a taxi operator's map and the source PMTiles archive. The binary also
/// pins the inner assets so verification works with no network after a reboot.
struct AtlasPackPolicy: Sendable {
    let id: String
    let zipHash: String
    let bytes: Int64
    let installedBytes: Int64
    private let metadataHash: String

    init?(_ id: String) {
        self.id = id
        switch id {
        case "sa-riyadh-ruh":
            zipHash = "6aa7c0f69debfec3a62893a3fec090312e289e2d9d3cb0dff92b3038837d91fc"
            metadataHash = "4612ea886e146c23da8fb10bfebb52a124eef7f2dc526e3b751021f9f3282b07"
            bytes = 85_189_249
            installedBytes = 109_412_297
        case "uz-tashkent":
            zipHash = "8ce05466b99174593007e9ea476337ecc9c61bc0f190e329696311e5526c0823"
            metadataHash = "5f3853a82aefc35974b639b051c56f48748d500eb2fc06d95ebc20e7200fd33a"
            bytes = 70_233_884
            installedBytes = 108_785_355
        case "sa-national":
            zipHash = "a21ea1e44b3af0cc926cd849884a684db7e1edae559e16bf1af48ab0665c04b9"
            metadataHash = "7d44b508c0e3caa4f392c5278de6dd4a28515f452b1d39b285ea3aaec8499603"
            bytes = 7_920_559
            installedBytes = 9_798_578
        default: return nil
        }
    }

    func accepts(_ item: AtlasPackDescriptor) -> Bool {
        item.regionID == id && item.sha256 == zipHash && item.bytes == bytes && item.installedBytes == installedBytes
    }

    /// The compressed file and extracted data temporarily coexist. Keep a
    /// margin for filesystem metadata, the activation record and normal use.
    func requiredBytes(partial: Int64, importing: Bool) -> Int64 {
        let remaining = importing ? 0 : bytes - max(0, min(bytes, partial))
        return installedBytes + remaining + 16 * 1_024 * 1_024
    }

    private func hashes(_ file: URL, digest: String) throws -> [String: String] {
        let data = try Data(contentsOf: file)
        guard data.count < 32_768, PassengerDigest.hex(data) == digest else { throw AtlasFailure.catalog }
        var result: [String: String] = [:]
        for line in String(decoding: data, as: UTF8.self).split(separator: "\n") {
            let hash = String(line.prefix(64)), path = String(line.dropFirst(66))
            guard AtlasCatalog.digest(hash), !path.isEmpty, result[path] == nil else { throw AtlasFailure.catalog }
            result[path] = hash
        }
        return result
    }

    private func expected(_ catalog: AtlasCatalog, region: AtlasCatalog.Region) throws -> [String: String] {
        let offline = catalog.root.appendingPathComponent("offline.sha256")
        let sums = FileManager.default.fileExists(atPath: offline.path) ? offline : catalog.root.appendingPathComponent("SHA256SUMS")
        let atlas = try hashes(sums, digest: "34c8051d3a3279805fa6e7c64d3d3e85867bf34b1de3520c175a2e5b41b0df89")
        guard region.id == id, catalog.regions.contains(region),
              atlas["atlas.json"] == catalog.display.base_atlas_sha256,
              atlas[id + "/map.mbtiles"] == region.mbtiles_sha256 else { throw AtlasFailure.catalog }
        var files = ["SpectorAtlas/atlas.json": metadataHash]
        for (name, hash) in atlas {
            if name.hasPrefix(id + "/glyphs/") || name.hasPrefix(id + "/sprite") ||
               name == id + "/map.mbtiles" || name.hasPrefix("NOTO-") {
                files["SpectorAtlas/" + name] = hash
            }
        }
        for (name, hash) in catalog.display.files where name.hasPrefix("styles/" + id + "/") {
            files["SpectorAtlas/" + name.dropFirst(7)] = hash
        }
        if !region.overview {
            let routing = catalog.root.deletingLastPathComponent().appendingPathComponent("SpectorRouting/SHA256SUMS")
            let graph = try hashes(routing, digest: "9bbbb107b580e04a87481279afcf8cc8886c9594133d4b9362d5339a1d068938")
            guard let hash = graph[id + ".sgr"] else { throw AtlasFailure.catalog }
            files["SpectorRouting/" + id + ".sgr"] = hash
        }
        return files
    }

    struct Stamp: Equatable, Sendable {
        let size: Int64
        let changed: Date
        let number: UInt64
    }
    typealias Inventory = [String: Stamp]

    /// Even on a warm mount, check for missing files, replacement, links and
    /// changes since the verified read. Cold mounts verify every byte again.
    func verify(_ directory: URL, catalog: AtlasCatalog, region: AtlasCatalog.Region,
                cached: Inventory? = nil) throws -> Inventory {
        let files = try expected(catalog, region: region)
        let manager = FileManager.default
        var actual: Inventory = [:]
        var total: Int64 = 0
        var parents = Set<String>()
        for name in files.keys {
            var components = name.split(separator: "/")
            while components.count > 1 {
                components.removeLast()
                parents.insert(components.joined(separator: "/"))
            }
        }
        func walk(_ folder: URL, prefix: String) throws {
            let attributes = try manager.attributesOfItem(atPath: folder.path)
            guard attributes[.type] as? FileAttributeType == .typeDirectory else { throw AtlasFailure.index }
            for component in try manager.contentsOfDirectory(atPath: folder.path) {
                try Task.checkCancellation()
                let key = prefix + component, file = folder.appendingPathComponent(component)
                if parents.contains(key) {
                    try walk(file, prefix: key + "/")
                    continue
                }
                let info = try manager.attributesOfItem(atPath: file.path)
                guard files[key] != nil, info[.type] as? FileAttributeType == .typeRegular,
                      let size = (info[.size] as? NSNumber)?.int64Value, size > 0, size <= installedBytes,
                      let modified = info[.modificationDate] as? Date,
                      let inode = (info[.systemFileNumber] as? NSNumber)?.uint64Value else { throw AtlasFailure.index }
                total += size
                actual[key] = Stamp(size: size, changed: modified, number: inode)
            }
        }
        try walk(directory, prefix: "")
        guard actual.count == files.count, total == installedBytes else { throw AtlasFailure.index }
        if actual == cached { return actual }
        for (key, hash) in files {
            try Task.checkCancellation()
            guard try AtlasPackArchive.digest(directory.appendingPathComponent(key)) == hash else { throw AtlasFailure.index }
        }
        struct RegionalManifest: Decodable {
            let schema: Int
            let regions: [AtlasCatalog.Region]
        }
        let manifest = try JSONDecoder().decode(RegionalManifest.self, from:
            Data(contentsOf: directory.appendingPathComponent("SpectorAtlas/atlas.json")))
        guard manifest.schema == 1, manifest.regions == [region] else { throw AtlasFailure.catalog }
        return actual
    }
}
