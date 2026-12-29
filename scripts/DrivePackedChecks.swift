import Foundation

@main struct DrivePackedChecks {
    static func main() async throws {
        let arguments = CommandLine.arguments
        let manager = FileManager.default
        let pack = URL(fileURLWithPath: arguments[1], isDirectory: true)
        let originals = URL(fileURLWithPath: arguments[2], isDirectory: true)
        let cache = URL(fileURLWithPath: arguments[3], isDirectory: true)
        let actor = DrivePackedAssets.shared

        async let first = actor.prepare(bundle: pack, caches: cache)
        async let second = actor.prepare(bundle: pack, caches: cache)
        let (folder, again) = try await (first, second)
        precondition(folder == again && DrivePackedAssets.sizes.count == 17)

        var count = 0
        for name in DrivePackedAssets.sizes.keys {
            let restored = try Data(contentsOf: folder.appendingPathComponent(name), options: .mappedIfSafe)
            let source = try Data(contentsOf: originals.appendingPathComponent(name), options: .mappedIfSafe)
            precondition(restored == source)
            count += restored.count
        }
        print("PASS Drive: 17 original files, \(count) bytes, two concurrent preparations")
        let sample = folder.appendingPathComponent("car.bin")
        let recovery = try Data(contentsOf: sample)
        var tampered = recovery
        tampered[1042] ^= 0xff
        try tampered.write(to: sample)
        let fixed = try await actor.prepare(bundle: pack, caches: cache)
        let restored = try Data(contentsOf: sample)
        precondition(fixed == folder && restored == recovery)

        let untouched = cache.appendingPathComponent("unrelated")
        try Data("keep".utf8).write(to: untouched)
        let partial = folder.deletingLastPathComponent().appendingPathComponent("setup-" + UUID().uuidString)
        try manager.createDirectory(at: partial, withIntermediateDirectories: false)
        try manager.removeItem(at: sample)
        _ = try await actor.prepare(bundle: pack, caches: cache)
        precondition(manager.fileExists(atPath: sample.path) && manager.fileExists(atPath: untouched.path))
        precondition(!manager.fileExists(atPath: partial.path))
        print("PASS Drive: equal-length corruption, cache eviction, interrupted installation")

        let bad = cache.appendingPathComponent("bad-pack", isDirectory: true)
        try manager.copyItem(at: pack, to: bad)
        let archive = bad.appendingPathComponent("drive.sdz")
        let file = try FileHandle(forWritingTo: archive)
        try file.write(contentsOf: Data([0x42]))
        try file.close()
        try manager.removeItem(at: folder)
        do {
            _ = try await actor.prepare(bundle: bad, caches: cache)
            fatalError("Accepted damaged archive")
        } catch AtlasPackArchive.Failure.invalid {}
        let root = folder.deletingLastPathComponent()
        let leftovers = try manager.contentsOfDirectory(atPath: root.path)
        precondition(leftovers.isEmpty)
        do {
            try AtlasPackArchive.extractBundledFiles(pack.appendingPathComponent("drive.sdz"), to: folder,
                exactSizes: ["../escape": 10], bytes: Int64(DrivePackedAssets.archiveBytes),
                sha256: DrivePackedAssets.archiveSHA256)
            fatalError("Accepted traversal")
        } catch AtlasPackArchive.Failure.invalid {}
        try manager.createSymbolicLink(at: folder, withDestinationURL: originals)
        do {
            _ = try await actor.prepare(bundle: pack, caches: cache)
            fatalError("Followed linked cache")
        } catch DrivePackedAssets.Failure.invalid {}
        try manager.removeItem(at: folder)
        precondition(manager.fileExists(atPath: originals.appendingPathComponent("car.bin").path))
        let job = Task {
            withUnsafeCurrentTask { $0?.cancel() }
            return try await actor.prepare(bundle: pack, caches: cache)
        }
        do {
            _ = try await job.value
            fatalError("Ignoring cancellation")
        } catch is CancellationError {}
        precondition(!manager.fileExists(atPath: folder.path))
        print("PASS Drive: archive rejection, invalid name, symlink rejection and cancellation")
    }
}
