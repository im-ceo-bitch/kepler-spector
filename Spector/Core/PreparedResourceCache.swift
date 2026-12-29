import Foundation

/// Only expanded copies of bundled resources can be cleared here. Neither
/// downloaded regions nor the passenger journal are in these directories.
enum PreparedResource: String, CaseIterable, Sendable, Identifiable {
    case tashkent, drive
    var id: String { rawValue }
    var nameKey: String { self == .tashkent ? "atlas.uz-tashkent" : "storage.game" }
}

actor PreparedResourceCache {
    static let shared = PreparedResourceCache()
    private let base: URL?
    private let fm = FileManager.default
    init(base: URL? = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first) {
        self.base = base
    }

    private func folder(_ resource: PreparedResource) throws -> URL? {
        guard let base, base.isFileURL else { throw CocoaError(.fileNoSuchFile) }
        let names = resource == .tashkent
            ? ["SpectorBundledCity", "e72b869960e8748d011665dedef58af584710db6dc8ed1a3dff6ecf3f718deae"]
            : ["SpectorDrivePacked", DrivePackedAssets.manifestSHA256]
        var url = base
        for component in names {
            url.appendPathComponent(component, isDirectory: true)
            if !fm.fileExists(atPath: url.path) { return nil }
            guard try fm.attributesOfItem(atPath: url.path)[.type] as? FileAttributeType == .typeDirectory
            else { throw CocoaError(.fileReadCorruptFile) }
        }
        return url
    }

    private func inspect(_ resource: PreparedResource) throws -> (URL, Int64)? {
        guard let dir = try folder(resource) else { return nil }
        var bytes: Int64 = 0
        let allowed = resource == .tashkent ? Set(["map.mbtiles"]) : Set(DrivePackedAssets.sizes.keys)
        for name in try fm.contentsOfDirectory(atPath: dir.path) {
            guard allowed.contains(name) else { throw CocoaError(.fileReadCorruptFile) }
            let attrs = try fm.attributesOfItem(atPath: dir.appendingPathComponent(name).path)
            guard attrs[.type] as? FileAttributeType == .typeRegular,
                  let length = (attrs[.size] as? NSNumber)?.int64Value, (0...134_217_728).contains(length)
            else { throw CocoaError(.fileReadCorruptFile) }
            bytes += length
        }
        return (dir, bytes)
    }

    func usage() -> [PreparedResource: Int64] {
        var result = [PreparedResource: Int64]()
        for item in PreparedResource.allCases {
            if let entry = try? inspect(item), entry.1 > 0 { result[item] = entry.1 }
        }
        return result
    }

    func clear(_ resource: PreparedResource, selected: String, guiding: String?) throws {
        guard resource != .tashkent || (selected != "uz-tashkent" && guiding != "uz-tashkent") else {
            throw CocoaError(.fileWriteNoPermission)
        }
        guard let entry = try inspect(resource) else { return }
        try Task.checkCancellation()
        try fm.removeItem(at: entry.0)
    }
}
