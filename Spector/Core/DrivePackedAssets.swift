import Foundation

/// Read the signed, lossless Drive archive only when a passenger opens
/// the game. This actor serializes extraction and keeps it off the UI actor.
actor DrivePackedAssets {
    enum Failure: Error { case invalid }
    static let shared = DrivePackedAssets()
    static let archiveBytes = 20624494
    static let archiveSHA256 = "a105555bcff78d03c1b13c560a0251eb1abd63346cafcc9c4a89e63d8112ba41"
    static let manifestSHA256 = "202b63417ee1cdd1bb2505c2cd1bcba06b55980f3fbd5b442d66415ef3146810"
    static let sizes: [String: Int64] = [
        "car.bin": 8_177_628, "road.bin": 14_316_516, "canyon.bin": 14_704_044,
        "oasis.bin": 19_956_492, "noise.rgba": 1_638_400, "shade.rg": 8_388_608,
        "logo.rgba": 1_600_640, "sign.rgba": 2_097_152, "reflection.rgba": 8_388_608,
        "stone.rgba": 1_638_400, "horn.wav": 35_324, "comfort.sdb": 245_252,
        "fleet.sdf": 15_316_306, "traffic.bin": 3_086_968, "road.runs": 832,
        "canyon.runs": 856, "oasis.runs": 712
    ]
    private let manager = FileManager.default

    /// The plain-text manifest is shared with the optional remote Debug pack.
    static func manifest(_ data: Data) throws -> [String: String] {
        guard data.count <= 4096, let lines = String(data: data, encoding: .utf8) else { throw Failure.invalid }
        var hashes: [String: String] = [:]
        for line in lines.split(whereSeparator: { $0.isNewline }) {
            let fields = line.components(separatedBy: "  ")
            guard fields.count == 2, sizes[fields[1]] != nil, hashes[fields[1]] == nil,
                  fields[0].utf8.count == 64,
                  fields[0].utf8.allSatisfy({ (48...57).contains($0) || (97...102).contains($0) })
            else { throw Failure.invalid }
            hashes[fields[1]] = fields[0]
        }
        guard hashes.count == sizes.count else { throw Failure.invalid }
        return hashes
    }

    private func protect(_ path: URL) throws {
        #if os(iOS)
        try manager.setAttributes([.protectionKey: FileProtectionType.completeUntilFirstUserAuthentication],
                                   ofItemAtPath: path.path)
        #endif
    }

    private func isComplete(_ directory: URL, hashes: [String: String]) throws -> Bool {
        guard let attrs = try? manager.attributesOfItem(atPath: directory.path),
              attrs[.type] as? FileAttributeType == .typeDirectory,
              let names = try? manager.contentsOfDirectory(atPath: directory.path),
              Set(names) == Set(hashes.keys) else { return false }
        for (name, pin) in hashes {
            try Task.checkCancellation()
            let asset = directory.appendingPathComponent(name)
            guard let attrs = try? manager.attributesOfItem(atPath: asset.path),
                  attrs[.type] as? FileAttributeType == .typeRegular,
                  (attrs[.size] as? NSNumber)?.int64Value == Self.sizes[name],
                  (try? AtlasPackArchive.digest(asset)) == pin else { return false }
        }
        return true
    }

    func prepare(bundle: URL, caches: URL) throws -> URL {
        try Task.checkCancellation()
        let manifest = bundle.appendingPathComponent("SHA256SUMS")
        guard bundle.isFileURL, caches.isFileURL,
              try AtlasPackArchive.digest(manifest) == Self.manifestSHA256 else { throw Failure.invalid }
        let hashes = try Self.manifest(Data(contentsOf: manifest))
        var root = caches.appendingPathComponent("SpectorDrivePacked", isDirectory: true)
        if !manager.fileExists(atPath: root.path) {
            try manager.createDirectory(at: root, withIntermediateDirectories: true,
                                        attributes: [.posixPermissions: 0o700])
        }
        guard try manager.attributesOfItem(atPath: root.path)[.type] as? FileAttributeType == .typeDirectory
        else { throw Failure.invalid }
        try protect(root)
        #if os(iOS)
        var flags = URLResourceValues()
        flags.isExcludedFromBackup = true
        try root.setResourceValues(flags)
        #endif

        let target = root.appendingPathComponent(Self.manifestSHA256, isDirectory: true)
        // Only this actor owns this dedicated cache. Retire abandoned staging
        // areas and old game versions, leaving all other cache entries alone.
        for name in try manager.contentsOfDirectory(atPath: root.path) where name != Self.manifestSHA256 {
            let old = name.utf8.count == 64 && name.utf8.allSatisfy({ (48...57).contains($0) || (97...102).contains($0) })
            if old || (name.hasPrefix("setup-") && UUID(uuidString: String(name.dropFirst(6))) != nil) {
                try Task.checkCancellation()
                try manager.removeItem(at: root.appendingPathComponent(name))
            }
        }
        if try isComplete(target, hashes: hashes) {
            try Task.checkCancellation()
            return target
        }
        try Task.checkCancellation()
        if let attrs = try? manager.attributesOfItem(atPath: target.path) {
            guard attrs[.type] as? FileAttributeType == .typeDirectory else { throw Failure.invalid }
            try manager.removeItem(at: target)
        }

        let stage = root.appendingPathComponent("setup-" + UUID().uuidString, isDirectory: true)
        try AtlasPackArchive.extractBundledFiles(bundle.appendingPathComponent("drive.sdz"), to: stage,
            exactSizes: Self.sizes, bytes: Int64(Self.archiveBytes), sha256: Self.archiveSHA256)
        defer { try? manager.removeItem(at: stage) }
        try protect(stage)
        for key in hashes.keys { try protect(stage.appendingPathComponent(key)) }
        let complete = try isComplete(stage, hashes: hashes)
        try Task.checkCancellation()
        guard complete else { throw Failure.invalid }
        try manager.moveItem(at: stage, to: target)
        return target
    }
}
