import Foundation
#if os(Linux)
import FoundationNetworking
#endif

/// A descriptor is suitable for display and receipts, never authority to fetch
/// an arbitrary URL. Only the Debug stand's pinned catalog authorizes a request.
struct AtlasPackDescriptor: Codable, Equatable, Sendable {
    let regionID, sha256: String
    let bytes, installedBytes: Int64
    let url: URL
}

struct AtlasPackClient: Sendable {
    enum Failure: Error, Equatable { case unavailable, invalidCatalog, invalidResponse, storage, network }

    #if DEBUG
    private let stand: Stand
    private let regions: [AtlasCatalog.Region]
    private let cache = VerifiedList()
    private let protocolClass: URLProtocol.Type?

    private actor VerifiedList {
        var rows: [AtlasPackDescriptor]?
        func save(_ rows: [AtlasPackDescriptor]) { self.rows = rows }
    }

    private struct Stand: Decodable {
        let base, sha256: String

        var valid: Bool {
            guard AtlasCatalog.digest(sha256), base.utf8.count < 1024,
                  base.range(of: #"\Ahttps://[a-z0-9.-]+(?::[0-9]{1,5})?/(?:[A-Za-z0-9_-]+/)*\z"#,
                             options: .regularExpression) != nil,
                  let parts = URLComponents(string: base), let host = parts.host,
                  !host.isEmpty, !host.hasPrefix("."), !host.hasSuffix("."), !host.contains(".."),
                  (1...65535).contains(parts.port ?? 443),
                  let url = parts.url, url.absoluteString == base else { return false }
            return true
        }
    }

    private struct Directory: Decodable {
        let schema, catalog, catalog_sha256: String
    }
    private struct Manifest: Decodable {
        let schema: String
        let regions: [Row]
        struct Row: Decodable {
            let region: AtlasCatalog.Region
            let offline: Offline
            let online: Online
            private enum CodingKeys: CodingKey { case offline, online }
            init(from decoder: Decoder) throws {
                region = try AtlasCatalog.Region(from: decoder)
                let row = try decoder.container(keyedBy: CodingKeys.self)
                offline = try row.decode(Offline.self, forKey: .offline)
                online = try row.decode(Online.self, forKey: .online)
            }
        }
        struct Offline: Decodable {
            let bytes, installed_bytes: Int64
            let path, sha256: String
        }
        struct Online: Decodable { let root, tiles, scheme: String }
    }

    init?(catalog: AtlasCatalog) {
        let file = catalog.vision.appendingPathComponent("stand.json")
        guard let bytes = try? Self.readSmallFile(file, limit: 4096) else { return nil }
        self.init(catalog: catalog, settings: bytes, protocolClass: nil)
    }

    // An injected URLProtocol lets host tests use the same delegate, parser,
    // cancellation and file handling as the preview without contacting a host.
    init?(catalog: AtlasCatalog, settings: Data, protocolClass: URLProtocol.Type?) {
        guard settings.count <= 4096, let stand = try? JSONDecoder().decode(Stand.self, from: settings),
              stand.valid else { return nil }
        self.stand = stand
        regions = catalog.regions
        self.protocolClass = protocolClass
    }

    private static func readSmallFile(_ file: URL, limit: Int) throws -> Data {
        let attrs = try FileManager.default.attributesOfItem(atPath: file.path)
        guard file.isFileURL, attrs[.type] as? FileAttributeType == .typeRegular,
              let length = attrs[.size] as? NSNumber, (1...limit).contains(length.intValue) else {
            throw Failure.storage
        }
        let bytes = try Data(contentsOf: file)
        guard bytes.count == length.intValue else { throw Failure.storage }
        return bytes
    }

    /// Accessing the region list can read only two small index files. It
    /// cannot enqueue a ZIP or set a map region as available on the device.
    func listing() async throws -> [AtlasPackDescriptor] {
        try Task.checkCancellation()
        func pinned<T: Decodable>(_ name: String, _ digest: String) async throws -> T {
            guard let url = URL(string: stand.base + name), AtlasCatalog.digest(digest) else {
                throw Failure.invalidCatalog
            }
            let bytes = try await Transfer().read(url, file: nil, cellular: true, protocolClass: protocolClass)
            guard PassengerDigest.hex(bytes) == digest,
                  let value = try? JSONDecoder().decode(T.self, from: bytes) else { throw Failure.invalidCatalog }
            return value
        }
        let online: Directory = try await pinned("online.json", stand.sha256)
        guard online.schema == "spector.online.v1", online.catalog == stand.base + "catalog.json" else {
            throw Failure.invalidCatalog
        }
        let manifest: Manifest = try await pinned("catalog.json", online.catalog_sha256)
        guard manifest.schema == "spector.regions.v1", manifest.regions.count == regions.count else {
            throw Failure.invalidCatalog
        }
        var items: [AtlasPackDescriptor] = []
        for local in regions {
            // Check all display bounds, profiles' local identity, attribution,
            // archive, MBTiles and graph pins, including nil for the overview.
            guard let row = manifest.regions.first(where: { $0.region == local }) else {
                throw Failure.invalidCatalog
            }
            let file = row.offline
            let root = "releases/" + file.sha256 + "/"
            guard AtlasCatalog.digest(file.sha256), !items.contains(where: { $0.sha256 == file.sha256 }),
                  (22...134_217_728).contains(file.bytes), (1...167_772_160).contains(file.installed_bytes),
                  row.online.root == root, row.online.tiles == root + "XYZ/{z}/{x}/{y}.pbf",
                  row.online.scheme == "xyz", file.path == root + "offline.zip",
                  let url = URL(string: stand.base + file.path) else { throw Failure.invalidCatalog }
            items.append(.init(regionID: local.id, sha256: file.sha256, bytes: file.bytes,
                               installedBytes: file.installed_bytes, url: url))
        }
        try Task.checkCancellation()
        await cache.save(items)
        return items
    }

    static func canResume(_ item: AtlasPackDescriptor, at partial: URL) -> Bool {
        resumeOffset(item, partial: partial) > 0
    }

    private static func resumeOffset(_ item: AtlasPackDescriptor, partial: URL) -> Int64 {
        guard partial.isFileURL,
              let mark = try? readSmallFile(partial.appendingPathExtension("resume"), limit: 4096),
              let record = try? JSONDecoder().decode(AtlasPackDescriptor.self, from: mark), record == item,
              let attributes = try? FileManager.default.attributesOfItem(atPath: partial.path),
              attributes[.type] as? FileAttributeType == .typeRegular,
              let number = attributes[.size] as? NSNumber, number.int64Value > 0,
              number.int64Value < item.bytes else { return 0 }
        return number.int64Value
    }

    /// progress is the total persisted byte count, including a resumed prefix.
    /// Cancellation completes only after the delegate has closed the partial.
    /// The caller must verify the whole SHA-256 before extraction or activation.
    func download(_ requested: AtlasPackDescriptor, to partial: URL, cellular: Bool,
                  progress: @escaping @Sendable (Int64) -> Void) async throws {
        try Task.checkCancellation()
        // A manual refresh fetches the two indexes again. Starting a transfer
        // from a validated immutable listing doesn't need another network trip.
        let trusted: [AtlasPackDescriptor]
        if let saved = await cache.rows { trusted = saved }
        else { trusted = try await listing() }
        guard let item = trusted.first(where: { $0 == requested }) else { throw Failure.invalidCatalog }
        guard partial.isFileURL else { throw Failure.storage }
        let parent = partial.deletingLastPathComponent()
        let attrs = try? FileManager.default.attributesOfItem(atPath: parent.path)
        guard attrs?[.type] as? FileAttributeType == .typeDirectory else { throw Failure.storage }
        for url in [partial, partial.appendingPathExtension("resume")] {
            if let info = try? FileManager.default.attributesOfItem(atPath: url.path),
               info[.type] as? FileAttributeType != .typeRegular { throw Failure.storage }
        }
        let offset = Self.resumeOffset(item, partial: partial)
        let file = Output(item: item, path: partial, offset: offset, progress: progress)
        do {
            _ = try await Transfer().read(item.url, file: file, cellular: cellular, protocolClass: protocolClass)
        } catch Transfer.Restart.rangeInvalid {
            // A correctly ranged server would not reject an offset below the
            // pinned size. Make one clean attempt, with no Range headers.
            try Task.checkCancellation()
            let fresh = Output(item: item, path: partial, offset: 0, progress: progress)
            _ = try await Transfer().read(item.url, file: fresh, cellular: cellular, protocolClass: protocolClass)
        }
    }

    private struct Output: Sendable {
        let item: AtlasPackDescriptor
        let path: URL
        let offset: Int64
        let progress: @Sendable (Int64) -> Void
        var validator: String { "\"" + item.sha256 + "\"" }
        var marker: URL { path.appendingPathExtension("resume") }
    }

    /// Delegate calls are confined to one serial URLSession operation queue.
    /// Only the cancellation handoff is shared with the caller. No response
    /// body is staged by URLSession to an uncontrolled temporary file.
    private final class Transfer: NSObject, URLSessionDataDelegate, @unchecked Sendable {
        enum Restart: Error { case rangeInvalid }
        private let lock = NSLock()
        private var cancelled = false
        private var task: URLSessionDataTask?
        private var completion: CheckedContinuation<Data, Error>?
        private var file: Output?
        private var writer: FileHandle?
        private var accepted = false
        private var count: Int64 = 0
        private var expected: Int64?
        private var lastProgress: Int64 = 0
        private var failure: Error?
        private var buffer = Data()
        private var limit: Int64 { file?.item.bytes ?? 1_048_576 }

        func read(_ url: URL, file: Output?, cellular: Bool, protocolClass: URLProtocol.Type?) async throws -> Data {
            try Task.checkCancellation()
            self.file = file
            var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 25)
            request.httpMethod = "GET"
            request.httpShouldHandleCookies = false
            request.allowsCellularAccess = cellular
            request.setValue(file == nil ? "application/json" : "application/zip", forHTTPHeaderField: "Accept")
            request.setValue("identity", forHTTPHeaderField: "Accept-Encoding")
            if let file, file.offset > 0 {
                request.setValue("bytes=\(file.offset)-", forHTTPHeaderField: "Range")
                request.setValue(file.validator, forHTTPHeaderField: "If-Range")
            }
            let config = URLSessionConfiguration.ephemeral
            config.allowsCellularAccess = cellular
            config.httpCookieStorage = nil
            config.httpShouldSetCookies = false
            config.urlCache = nil
            config.urlCredentialStorage = nil
            config.timeoutIntervalForResource = file == nil ? 30 : 1800
            if let protocolClass { config.protocolClasses = [protocolClass] }
            let data = try await withTaskCancellationHandler {
                try await withCheckedThrowingContinuation { reply in
                    begin(request, config: config, reply: reply)
                }
            } onCancel: { self.cancel() }
            try Task.checkCancellation()
            return data
        }

        private func begin(_ request: URLRequest, config: URLSessionConfiguration,
                           reply: CheckedContinuation<Data, Error>) {
            lock.lock()
            guard !cancelled else {
                lock.unlock()
                reply.resume(throwing: CancellationError())
                return
            }
            let session = URLSession(configuration: config, delegate: self, delegateQueue: nil)
            let task = session.dataTask(with: request)
            self.task = task
            completion = reply
            task.resume()
            lock.unlock()
        }

        private func cancel() {
            lock.lock()
            cancelled = true
            let active = task
            lock.unlock()
            active?.cancel()
        }

        func urlSession(_ session: URLSession, task: URLSessionTask,
                        willPerformHTTPRedirection response: HTTPURLResponse, newRequest request: URLRequest,
                        completionHandler: @escaping (URLRequest?) -> Void) {
            completionHandler(nil)
        }

        func urlSession(_ session: URLSession, task: URLSessionTask,
                        didReceive challenge: URLAuthenticationChallenge,
                        completionHandler: @escaping (URLSession.AuthChallengeDisposition, URLCredential?) -> Void) {
            #if !os(Linux)
            if challenge.protectionSpace.authenticationMethod == NSURLAuthenticationMethodServerTrust {
                completionHandler(.performDefaultHandling, nil)
                return
            }
            #endif
            completionHandler(.cancelAuthenticationChallenge, nil)
        }

        func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive response: URLResponse,
                        completionHandler: @escaping (URLSession.ResponseDisposition) -> Void) {
            do {
                guard !accepted, let http = response as? HTTPURLResponse, http.url == dataTask.originalRequest?.url else {
                    throw Failure.invalidResponse
                }
                try accept(http)
                accepted = true
                completionHandler(.allow)
            } catch {
                failure = error
                completionHandler(.cancel)
            }
        }

        private func accept(_ response: HTTPURLResponse) throws {
            if response.statusCode == 416, let file, file.offset > 0 { throw Restart.rangeInvalid }
            if [408, 429].contains(response.statusCode) || response.statusCode >= 500 { throw Failure.network }
            let encoding = response.value(forHTTPHeaderField: "Content-Encoding")?.lowercased()
            let range = response.value(forHTTPHeaderField: "Content-Range")
            let length = response.expectedContentLength
            guard encoding == nil || encoding == "identity", length <= limit else { throw Failure.invalidResponse }
            if let file {
                let tag = response.value(forHTTPHeaderField: "ETag")
                guard response.mimeType == "application/zip" || response.mimeType == "application/octet-stream" else {
                    throw Failure.invalidResponse
                }
                if response.statusCode == 206 {
                    guard file.offset > 0, tag == file.validator,
                          range == "bytes \(file.offset)-\(limit-1)/\(limit)" else { throw Failure.invalidResponse }
                    count = file.offset
                } else {
                    guard response.statusCode == 200, range == nil else { throw Failure.invalidResponse }
                    count = 0
                }
                guard length < 0 || length == limit - count else { throw Failure.invalidResponse }
                expected = limit
                // Origin issues a strong, digest-derived ETag. A weak, absent or
                // rewritten tag never authorizes appending a future response.
                let resumable = tag == file.validator && (file.offset > 0 && response.statusCode == 206 ||
                    response.value(forHTTPHeaderField: "Accept-Ranges")?.lowercased() == "bytes")
                do {
                    if count == 0 {
                        if FileManager.default.fileExists(atPath: file.marker.path) {
                            try FileManager.default.removeItem(at: file.marker)
                        }
                        try Data().write(to: file.path, options: .atomic)
                        if resumable { try JSONEncoder().encode(file.item).write(to: file.marker, options: .atomic) }
                    }
                    let handle = try FileHandle(forWritingTo: file.path)
                    writer = handle
                    guard try handle.seekToEnd() == UInt64(count) else { throw Failure.storage }
                } catch { throw Failure.storage }
                lastProgress = count
                file.progress(count)
            } else {
                guard response.statusCode == 200, response.mimeType == "application/json", range == nil else {
                    throw Failure.invalidResponse
                }
                if length >= 0 { expected = length }
            }
        }

        func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
            guard failure == nil else { return }
            guard accepted, data.count <= limit - count else {
                failure = Failure.invalidResponse
                dataTask.cancel()
                return
            }
            if let file {
                guard let writer else { failure = Failure.storage; dataTask.cancel(); return }
                do { try writer.write(contentsOf: data) }
                catch { failure = Failure.storage; dataTask.cancel(); return }
                count += Int64(data.count)
                if count - lastProgress >= 131_072 || count == limit {
                    lastProgress = count
                    file.progress(count)
                }
            } else {
                buffer.append(data)
                count += Int64(data.count)
            }
        }

        func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
            defer { session.finishTasksAndInvalidate() }
            if let writer {
                do { try writer.close() } catch { failure = Failure.storage }
                self.writer = nil
                if lastProgress != count { file?.progress(count) }
            }
            lock.lock()
            let stopped = cancelled
            let reply = completion
            completion = nil
            self.task = nil
            lock.unlock()
            if stopped {
                reply?.resume(throwing: CancellationError())
            } else if let failure {
                reply?.resume(throwing: failure)
            } else if error != nil || !accepted || (expected != nil && expected != count) {
                reply?.resume(throwing: Failure.network)
            } else {
                if let file { try? FileManager.default.removeItem(at: file.marker) }
                reply?.resume(returning: buffer)
            }
        }
    }
    #else
    init?(catalog: AtlasCatalog) { return nil }
    static func canResume(_ item: AtlasPackDescriptor, at partial: URL) -> Bool { false }
    func listing() async throws -> [AtlasPackDescriptor] { throw Failure.unavailable }
    func download(_ item: AtlasPackDescriptor, to partial: URL, cellular: Bool,
                  progress: @escaping @Sendable (Int64) -> Void) async throws { throw Failure.unavailable }
    #endif
}
