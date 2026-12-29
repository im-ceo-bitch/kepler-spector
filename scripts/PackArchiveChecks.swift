import Foundation

/// Test input is generated locally by test_pack_archive.sh. No fixtures or
/// extracted maps are resources of the application or its widget.
@main enum PackArchiveChecks {
    struct Case: Decodable {
        let name, path, region, sha256: String
        let bytes, installed: Int64
        let content: [String: String]?

        var url: URL { URL(fileURLWithPath: path) }

        func unpack(to target: URL, from source: URL? = nil) throws {
            try AtlasPackArchive.extract(source ?? url, to: target, regionID: region,
                                         bytes: bytes, installedBytes: installed, sha256: sha256)
        }
    }

    static func reject(_ reason: String, _ work: () throws -> Void) {
        do {
            try work()
            fatalError("Accepted \(reason)")
        } catch {}
    }

    static func main() async throws {
        let manifest = URL(fileURLWithPath: CommandLine.arguments[1])
        let cases = try JSONDecoder().decode([Case].self, from: Data(contentsOf: manifest))
        let fm = FileManager.default
        let output = manifest.deletingLastPathComponent().appendingPathComponent("expanded", isDirectory: true)
        precondition(!fm.fileExists(atPath: output.path))
        var rejected = 0
        for test in cases {
            if let files = test.content {
                guard try AtlasPackArchive.digest(test.url) == test.sha256 else { fatalError("Digest: \(test.name)") }
                try test.unpack(to: output)
                let entries = fm.enumerator(atPath: output.path)!
                var actual: [String: String] = [:]
                var total: Int64 = 0
                for case let relative as String in entries {
                    let url = output.appendingPathComponent(relative)
                    let attrs = try url.resourceValues(forKeys: [.isDirectoryKey, .isRegularFileKey,
                                                                  .isSymbolicLinkKey, .fileSizeKey])
                    precondition(attrs.isSymbolicLink == false)
                    if attrs.isDirectory == true { continue }
                    precondition(attrs.isRegularFile == true)
                    actual[relative] = try AtlasPackArchive.digest(url)
                    total += Int64(attrs.fileSize!)
                }
                precondition(total == test.installed && actual == files, test.name)
                print("PASS \(test.name): \(test.bytes) → \(total) bytes, \(actual.count) file hashes")
                try fm.removeItem(at: output)
            } else {
                reject(test.name) { try test.unpack(to: output) }
                precondition(!fm.fileExists(atPath: output.path), "Partial output: \(test.name)")
                rejected += 1
            }
        }
        if rejected == 0 { return }
        let valid = cases.first!
        precondition(valid.content != nil)
        let container = output.deletingLastPathComponent()
        let sourceLink = container.appendingPathComponent("archive-link")
        try fm.createSymbolicLink(at: sourceLink, withDestinationURL: valid.url)
        reject("symlink source") { try valid.unpack(to: output, from: sourceLink) }
        reject("symlink digest") { _ = try AtlasPackArchive.digest(sourceLink) }
        reject("directory digest") { _ = try AtlasPackArchive.digest(container) }
        let keep = container.appendingPathComponent("prior")
        try fm.createDirectory(at: keep, withIntermediateDirectories: false)
        let marker = keep.appendingPathComponent("keep")
        let prior = Data("unchanged".utf8)
        try prior.write(to: marker)
        reject("overwrite") { try valid.unpack(to: keep) }
        try fm.createSymbolicLink(at: output, withDestinationURL: keep)
        reject("symlink output") { try valid.unpack(to: output) }
        reject("symlink parent") { try valid.unpack(to: output.appendingPathComponent("new")) }
        try fm.removeItem(at: output)
        guard try Data(contentsOf: marker) == prior,
              try fm.contentsOfDirectory(atPath: keep.path) == ["keep"] else { fatalError("Changed prior files") }
        let task = Task.detached {
            withUnsafeCurrentTask { $0?.cancel() }
            try valid.unpack(to: output)
        }
        do {
            try await task.value
            fatalError("Ignored cancellation")
        } catch is CancellationError {}
        precondition(!fm.fileExists(atPath: output.path))
        print("PASS \(rejected) malformed or untrusted packages rejected, symlinks, existing output and cancellation")
    }
}
