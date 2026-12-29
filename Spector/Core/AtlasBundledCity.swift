import Foundation

/// Lossless packaging for the secondary city. Riyadh, RUH and the national
/// map stay directly readable in the app. The archive never requires a host.
final class AtlasBundledCity: @unchecked Sendable {
    static let shared = AtlasBundledCity()
    private let size: Int64 = 87_824_384
    private let lock = NSLock()
    private let fm = FileManager.default
    // The lock covers materialization, validation and the cache hit marker.
    private var verified: URL?

    func database(archive: URL, expected: String, caches: URL) throws -> URL {
        try Task.checkCancellation()
        guard expected == "e72b869960e8748d011665dedef58af584710db6dc8ed1a3dff6ecf3f718deae",
              archive.isFileURL, caches.isFileURL else { throw AtlasFailure.catalog }
        lock.lock()
        defer { lock.unlock() }
        try Task.checkCancellation()
        let root = caches.appendingPathComponent("SpectorBundledCity", isDirectory: true)
        let folder = root.appendingPathComponent(expected, isDirectory: true)
        let final = folder.appendingPathComponent("map.mbtiles")
        func directory(_ url: URL) -> Bool {
            (try? fm.attributesOfItem(atPath: url.path)[.type] as? FileAttributeType) == .typeDirectory
        }
        func intact(_ file: URL) -> Bool {
            guard let attrs = try? fm.attributesOfItem(atPath: file.path),
                  attrs[.type] as? FileAttributeType == .typeRegular,
                  (attrs[.size] as? NSNumber)?.int64Value == size else { return false }
            return verified == file || (try? AtlasPackArchive.digest(file)) == expected
        }
        try fm.createDirectory(at: root, withIntermediateDirectories: true)
        guard directory(root) else { throw AtlasFailure.index }
        if directory(folder), intact(final) {
            verified = final
            return final
        }
        verified = nil
        try Task.checkCancellation()
        // Remove only our own obsolete versions and incomplete extractions.
        for name in try fm.contentsOfDirectory(atPath: root.path) {
            let prior = name.utf8.count == 64 && name.utf8.allSatisfy { (48...57).contains($0) || (97...102).contains($0) }
            if prior || (name.hasPrefix("setup-") && UUID(uuidString: String(name.dropFirst(6))) != nil) {
                let old = root.appendingPathComponent(name, isDirectory: true)
                guard directory(old) else { throw AtlasFailure.index }
                try fm.removeItem(at: old)
            }
        }
        guard let info = try? fm.attributesOfItem(atPath: archive.path),
              info[.type] as? FileAttributeType == .typeRegular,
              let bytes = (info[.size] as? NSNumber)?.int64Value, (22...size).contains(bytes)
        else { throw AtlasFailure.unavailable }
        let stage = root.appendingPathComponent("setup-" + UUID().uuidString, isDirectory: true)
        // ZIP compression may vary with the build host. The trust anchor is
        // the pinned digest of the expanded MBTiles file, checked before use.
        try AtlasPackArchive.extractBundledFiles(archive, to: stage, exactSizes: ["map.mbtiles": size],
            bytes: bytes, sha256: AtlasPackArchive.digest(archive))
        defer { try? fm.removeItem(at: stage) }
        let file = stage.appendingPathComponent("map.mbtiles")
        guard intact(file) else { throw AtlasFailure.index }
        #if os(iOS)
        try fm.setAttributes([.protectionKey: FileProtectionType.completeUntilFirstUserAuthentication],
                             ofItemAtPath: file.path)
        #endif
        try Task.checkCancellation()
        try fm.moveItem(at: stage, to: folder)
        verified = final
        return final
    }
}
