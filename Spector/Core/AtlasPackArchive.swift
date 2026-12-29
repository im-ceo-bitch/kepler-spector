import Foundation
#if os(Linux)
import Glibc
#else
import CryptoKit
import Darwin
import zlib
#endif

/// Reader for the deliberately small ZIP profile emitted by Vision 01.
/// One disk, regular files, ASCII names, raw DEFLATE, no optional records.
/// Only the caller's trusted catalog can supply the archive hash and sizes.
enum AtlasPackArchive {
    enum Failure: Error { case invalid }
    private static let chunk = 64 * 1024
    private static let mib = 1024 * 1024

    static func digest(_ file: URL) throws -> String {
        try readFile(file) { source in try source.digest() }
    }

    static func extract(_ archive: URL, to destination: URL, regionID: String,
                        bytes: Int64, installedBytes: Int64, sha256: String) throws {
        try Task.checkCancellation()
        try extract(archive, to: destination, layout: Layout(regionID), bytes: bytes,
                    installedBytes: installedBytes, sha256: sha256)
    }

    /// This entry point is only for a signed-in-app, flat, fully enumerated
    /// resource set. Map downloads still go through the regional layout.
    static func extractBundledFiles(_ archive: URL, to destination: URL, exactSizes: [String: Int64],
                                    bytes: Int64, sha256: String) throws {
        try Task.checkCancellation()
        let layout = try Layout(flatFiles: exactSizes)
        try extract(archive, to: destination, layout: layout, bytes: bytes,
                    installedBytes: exactSizes.values.reduce(0, +), sha256: sha256)
    }

    private static func extract(_ archive: URL, to destination: URL, layout: Layout,
                                bytes: Int64, installedBytes: Int64, sha256: String) throws {
        try Task.checkCancellation()
        guard destination.isFileURL, (22...128*1024*1024).contains(bytes),
              (1...160*1024*1024).contains(installedBytes), sha256.utf8.count == 64,
              sha256.utf8.allSatisfy({ (48...57).contains($0) || (97...102).contains($0) })
        else { throw Failure.invalid }
        try readFile(archive) { source in
            guard source.size == bytes, try source.digest() == sha256 else { throw Failure.invalid }
            // No output is created until both header sets, every pathname
            // and the combined expanded byte count have passed validation.
            let files = try entries(source, layout: layout, total: Int(installedBytes))
            try Task.checkCancellation()
            let parent = destination.deletingLastPathComponent()
            let descriptor = open(parent.path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
            guard descriptor >= 0 else { throw ioError() }
            defer { _ = close(descriptor) }
            // The whole staging tree, including every parent of every file,
            // must be new. Never follow a pre-existing directory or overwrite.
            guard mkdir(destination.path, 0o700) == 0 else { throw ioError() }
            do {
                for name in layout.folders {
                    let url = destination.appendingPathComponent(name, isDirectory: true)
                    guard mkdir(url.path, 0o700) == 0 else { throw ioError() }
                }
                for file in files {
                    try Task.checkCancellation()
                    try expand(file, from: source, to: destination.appendingPathComponent(file.name))
                }
                try Task.checkCancellation()
            } catch {
                try? FileManager.default.removeItem(at: destination)
                throw error
            }
        }
    }

    private static func ioError() -> POSIXError {
        POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
    }

    private static func readFile<T>(_ file: URL, _ work: (Source) throws -> T) throws -> T {
        try Task.checkCancellation()
        guard file.isFileURL else { throw Failure.invalid }
        let fd = open(file.path, O_RDONLY | O_NOFOLLOW | O_CLOEXEC | O_NONBLOCK)
        guard fd >= 0 else { throw ioError() }
        defer { _ = close(fd) }
        var info = stat()
        guard fstat(fd, &info) == 0 else { throw ioError() }
        guard info.st_mode & mode_t(S_IFMT) == mode_t(S_IFREG),
              let count = Int(exactly: info.st_size), count >= 0 else { throw Failure.invalid }
        return try work(Source(fd: fd, size: count))
    }

    private struct Source {
        let fd: Int32
        let size: Int

        func read(_ start: Int, _ count: Int, into target: UnsafeMutablePointer<UInt8>) throws {
            guard start >= 0, count >= 0, start <= size - count else { throw Failure.invalid }
            var done = 0
            while done < count {
                try Task.checkCancellation()
                let n = pread(fd, target.advanced(by: done), count - done, off_t(start + done))
                if n < 0 && errno == EINTR { continue }
                if n < 0 { throw ioError() }
                guard n > 0 else { throw Failure.invalid }
                done += n
            }
        }

        func header(_ start: Int, _ count: Int) throws -> [UInt8] {
            guard (1...192).contains(count) else { throw Failure.invalid }
            var result = [UInt8](repeating: 0, count: count)
            try read(start, count, into: &result)
            return result
        }

        func digest() throws -> String {
            #if os(Linux)
            var state = SHA256_CTX()
            guard SHA256_Init(&state) == 1 else { throw Failure.invalid }
            #else
            var state = SHA256()
            #endif
            var block = [UInt8](repeating: 0, count: chunk)
            for offset in stride(from: 0, to: size, by: chunk) {
                let count = min(chunk, size - offset)
                try read(offset, count, into: &block)
                #if os(Linux)
                guard SHA256_Update(&state, &block, count) == 1 else { throw Failure.invalid }
                #else
                block.withUnsafeBytes {
                    state.update(bufferPointer: UnsafeRawBufferPointer(rebasing: $0.prefix(count)))
                }
                #endif
            }
            #if os(Linux)
            var result = [UInt8](repeating: 0, count: Int(SHA256_DIGEST_LENGTH))
            guard SHA256_Final(&result, &state) == 1 else { throw Failure.invalid }
            #else
            let result = state.finalize()
            #endif
            return result.map { String(format: "%02x", $0) }.joined()
        }
    }

    private struct Layout {
        let folders: [String]
        let required: Set<String>
        let permitted: Set<String>
        let exactSizes: [String: Int64]?

        init(flatFiles: [String: Int64]) throws {
            guard (1...256).contains(flatFiles.count) else { throw Failure.invalid }
            for (name, size) in flatFiles {
                guard (1...192).contains(name.utf8.count), !name.hasPrefix("."),
                      name.utf8.allSatisfy({ (48...57).contains($0) || (65...90).contains($0)
                          || (97...122).contains($0) || [45, 46, 95].contains($0) }),
                      (1...134_217_728).contains(size) else { throw Failure.invalid }
            }
            folders = []
            exactSizes = flatFiles
            required = Set(flatFiles.keys)
            permitted = required
        }

        init(_ id: String) throws {
            exactSizes = nil
            let languages: [String]
            switch id {
            case "sa-riyadh-ruh", "sa-national": languages = ["ar", "en"]
            case "uz-tashkent": languages = ["en", "ru", "uz-Cyrl", "uz-Latn"]
            default: throw Failure.invalid
            }
            let city = id != "sa-national"
            let root = "SpectorAtlas/" + id
            let fonts = root + "/glyphs/Spector Sans Regular"
            folders = ["SpectorAtlas", root, root + "/glyphs", fonts] + (city ? ["SpectorRouting"] : [])
            var names: Set<String> = ["SpectorAtlas/atlas.json", "SpectorAtlas/NOTO-CJK-LICENSE.txt",
                                      "SpectorAtlas/NOTO-CORE-LICENSE.txt", root + "/map.mbtiles",
                                      fonts + "/0-255.pbf"]
            if city {
                names.insert("SpectorRouting/" + id + ".sgr")
                for suffix in [".png", ".json", "@2x.png", "@2x.json"] {
                    names.insert(root + "/sprite" + suffix)
                }
            }
            for language in languages {
                for profile in city ? ["style", "drive"] : ["style"] {
                    for suffix in [".json", "-dark.json"] {
                        names.insert(root + "/" + profile + "-" + language + suffix)
                    }
                }
            }
            required = names
            for n in stride(from: 0, to: 65_536, by: 256) {
                names.insert(fonts + "/\(n)-\(n + 255).pbf")
            }
            permitted = names
        }
    }

    private struct Entry {
        let name: String
        let offset, packed, expanded: Int
        let checksum: UInt32
    }

    private static func entries(_ source: Source, layout: Layout, total: Int) throws -> [Entry] {
        // The three fixed-length headers below are always read in full.
        func word(_ header: [UInt8], _ i: Int) -> Int {
            Int(header[i]) | (Int(header[i + 1]) << 8)
        }
        func number(_ header: [UInt8], _ i: Int) -> Int {
            word(header, i) | (word(header, i + 2) << 16)
        }

        let end = try source.header(source.size - 22, 22)
        let count = word(end, 10), start = number(end, 16)
        guard number(end, 0) == 0x06054b50, number(end, 4) == 0, word(end, 8) == count,
              (1...256).contains(count), word(end, 20) == 0,
              start + number(end, 12) == source.size - 22 else { throw Failure.invalid }
        var central = start, local = 0, expanded = 0
        var names: Set<String> = []
        var files: [Entry] = []
        for _ in 0..<count {
            let row = try source.header(central, 46)
            let length = word(row, 28)
            guard number(row, 0) == 0x02014b50, word(row, 4) == 0x0314,
                  word(row, 6) == 20, word(row, 8) == 0, word(row, 10) == 8,
                  (1...192).contains(length), number(row, 30) == 0, number(row, 34) == 0,
                  word(row, 38) == 0, [0o600, 0o644, 0o100600, 0o100644].contains(word(row, 40)),
                  number(row, 42) == local else { throw Failure.invalid }
            let raw = try source.header(central + 46, length)
            let name = String(decoding: raw, as: UTF8.self)
            guard raw.allSatisfy({ $0 < 128 }), layout.permitted.contains(name), names.insert(name).inserted
            else { throw Failure.invalid }
            let packed = number(row, 20), size = number(row, 24)
            if let exactSizes = layout.exactSizes {
                guard exactSizes[name] == Int64(size) else { throw Failure.invalid }
            } else {
                let limit = name.hasSuffix(".mbtiles") ? 128 : (name.hasSuffix(".sgr") ? 96 : 2)
                guard size <= limit * mib else { throw Failure.invalid }
            }
            guard packed > 0, size > 0, size <= packed * 256, size <= total - expanded
            else { throw Failure.invalid }
            // Requiring a contiguous local stream rules out overlaps, aliases,
            // hidden records, injected prefixes and trailing or embedded ZIPs.
            let header = try source.header(local, 30)
            let offset = local + 30 + length
            guard number(header, 0) == 0x04034b50, header[4..<30].elementsEqual(row[6..<32]),
                  try source.header(local + 30, length) == raw, offset + packed <= start
            else { throw Failure.invalid }
            files.append(Entry(name: name, offset: offset, packed: packed,
                               expanded: size, checksum: UInt32(number(row, 16))))
            expanded += size
            local = offset + packed
            central += 46 + length
        }
        guard local == start, central == source.size - 22, expanded == total,
              layout.required.isSubset(of: names) else { throw Failure.invalid }
        return files
    }

    private static func expand(_ file: Entry, from source: Source, to url: URL) throws {
        let fd = open(url.path, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, 0o600)
        guard fd >= 0 else { throw ioError() }
        var closed = false
        defer { if !closed { _ = close(fd) } }
        var state = z_stream()
        let input = UnsafeMutablePointer<UInt8>.allocate(capacity: chunk)
        let output = UnsafeMutablePointer<UInt8>.allocate(capacity: chunk)
        defer { input.deallocate(); output.deallocate() }
        try withUnsafeMutablePointer(to: &state) { stream in
            guard inflateInit2_(stream, -MAX_WBITS, ZLIB_VERSION, Int32(MemoryLayout<z_stream>.size)) == Z_OK
            else { throw Failure.invalid }
            defer { _ = inflateEnd(stream) }
            var read = 0, written = 0
            var check = crc32(0, nil, 0)
            while true {
                try Task.checkCancellation()
                if stream.pointee.avail_in == 0, read < file.packed {
                    let take = min(chunk, file.packed - read)
                    try source.read(file.offset + read, take, into: input)
                    read += take
                    stream.pointee.next_in = input
                    stream.pointee.avail_in = uInt(take)
                }
                let before = stream.pointee.avail_in
                stream.pointee.next_out = output
                stream.pointee.avail_out = uInt(chunk)
                let status = inflate(stream, Z_NO_FLUSH)
                let amount = chunk - Int(stream.pointee.avail_out)
                guard status == Z_OK || status == Z_STREAM_END, amount <= file.expanded - written
                else { throw Failure.invalid }
                check = crc32(check, output, uInt(amount))
                var sent = 0
                while sent < amount {
                    let n = write(fd, output.advanced(by: sent), amount - sent)
                    if n < 0 && errno == EINTR { continue }
                    if n < 0 { throw ioError() }
                    guard n > 0 else { throw Failure.invalid }
                    sent += n
                }
                written += amount
                if status == Z_STREAM_END {
                    guard written == file.expanded, read == file.packed, stream.pointee.avail_in == 0,
                          check == file.checksum else { throw Failure.invalid }
                    break
                }
                guard amount > 0 || stream.pointee.avail_in < before else { throw Failure.invalid }
            }
        }
        closed = true
        guard close(fd) == 0 else { throw ioError() }
    }
}
