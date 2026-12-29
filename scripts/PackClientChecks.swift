import Foundation
#if os(Linux)
import FoundationNetworking
#endif

/// These replies travel through the same URLSession delegate as a Debug
/// build. The host is never contacted, including on invalid URLs or errors.
final class Replies: @unchecked Sendable {
    struct Response {
        var code = 200
        var headers = [String: String]()
        var body = Data()
        var waitForCancellation = false
        var otherOrigin = false
    }
    private let lock = NSLock()
    private var queue: [(String, Response)] = []
    private var requests: [URLRequest] = []
    func add(_ path: String, _ response: Response) {
        lock.lock(); defer { lock.unlock() }
        queue.append((path, response))
    }
    func pop(_ request: URLRequest) -> Response {
        lock.lock(); defer { lock.unlock() }
        let (path, reply) = queue.removeFirst()
        precondition(request.url?.path.hasSuffix(path) == true)
        precondition(request.httpMethod == "GET" && request.httpBody == nil && request.url?.query == nil)
        for key in ["Cookie", "Authorization", "Referer"] {
            precondition(request.value(forHTTPHeaderField: key) == nil)
        }
        precondition(request.value(forHTTPHeaderField: "Accept-Encoding") == "identity")
        requests.append(request)
        return reply
    }
    func logs() -> [URLRequest] {
        lock.lock(); defer { lock.unlock() }
        return requests
    }
    func complete() -> Bool {
        lock.lock(); defer { lock.unlock() }
        return queue.isEmpty
    }
}

final class MockStand: URLProtocol, @unchecked Sendable {
    static let mock = Replies()
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func stopLoading() {}
    override func startLoading() {
        let reply = Self.mock.pop(request)
        let url = reply.otherOrigin ? URL(string: "https://other.invalid/fake")! : request.url!
        let response = HTTPURLResponse(url: url, statusCode: reply.code, httpVersion: "HTTP/1.1", headerFields: reply.headers)!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        for i in stride(from: 0, to: reply.body.count, by: 65536) {
            client?.urlProtocol(self, didLoad: reply.body.subdata(in: i..<min(i + 65536, reply.body.count)))
        }
        if !reply.waitForCancellation { client?.urlProtocolDidFinishLoading(self) }
    }
}

private final class Tracking: @unchecked Sendable {
    private let lock = NSLock()
    private var values: [Int64] = []
    func log(_ value: Int64) { lock.lock(); values.append(value); lock.unlock() }
    var samples: [Int64] { lock.lock(); defer { lock.unlock() }; return values }
}

#if !OFFLINE_CHECKS
@main
#endif
struct PackClientChecks {
    typealias Row = [String: Any]
    static func encode(_ object: Any) throws -> Data {
        try JSONSerialization.data(withJSONObject: object, options: [.sortedKeys])
    }

    static func reject(_ error: AtlasPackClient.Failure,
                       _ body: () async throws -> Void) async throws {
        do {
            try await body()
            fatalError("Unexpected acceptance: \(error)")
        } catch let failure as AtlasPackClient.Failure { precondition(failure == error, "\(error) vs \(failure)") }
    }

    static func main() async throws {
        let args = CommandLine.arguments
        let root = URL(fileURLWithPath: args[1], isDirectory: true)
        let folder = URL(fileURLWithPath: args[2], isDirectory: true)
        let catalog = try AtlasCatalog(root: root)
        let mock = MockStand.mock
        let base = "https://maps.invalid/v1/"
        let bytes = Data((0..<300_000).map { UInt8($0 % 241) })
        let hash = PassengerDigest.hex(bytes)
        let tag = "\"" + hash + "\""
        let config = try JSONSerialization.jsonObject(with: Data(contentsOf: root.appendingPathComponent("atlas.json"))) as! Row
        var rows = config["regions"] as! [Row]
        for i in rows.indices {
            let sha = i == 0 ? hash : PassengerDigest.hex(Data([UInt8(i)]))
            let path = "releases/\(sha)/"
            rows[i]["online"] = ["root": path, "tiles": path + "XYZ/{z}/{x}/{y}.pbf", "scheme": "xyz"]
            rows[i]["offline"] = ["bytes": bytes.count, "installed_bytes": 500000, "sha256": sha, "path": path + "offline.zip"] as Row
        }
        func make(_ origin: String, online: Data) throws -> AtlasPackClient? {
            let settings = try encode(["base": origin, "sha256": PassengerDigest.hex(online)])
            return AtlasPackClient(catalog: catalog, settings: settings, protocolClass: MockStand.self)
        }
        func index(_ path: String, _ data: Data) {
            mock.add(path, .init(headers: ["Content-Type": "application/json", "Content-Length": String(data.count)], body: data))
        }
        func fixture(_ source: [Row], tampered: Bool = false) throws -> AtlasPackClient {
            let listing = try encode(["schema": "spector.regions.v1", "regions": source] as Row)
            let online = try encode(["schema": "spector.online.v1", "catalog_sha256": PassengerDigest.hex(listing),
                                     "catalog": base + "catalog.json"])
            index("online.json", online)
            index("catalog.json", tampered ? listing + Data([32]) : listing)
            return try make(base, online: online)!
        }
        for bad in ["https://user@maps.invalid/", "http://maps.invalid/", "https://maps.invalid/../",
                    "https://maps.invalid/a/?token=x", "https://maps.invalid/flag/#secret",
                    "https://maps.invalid:67899/", "https://maps.invalid/missingSlash", "https://maps.invalid/\n"] {
            let rejected = try make(bad, online: Data())
            precondition(rejected == nil)
        }
        let invalidPin = try make(base, online: Data())!
        index("online.json", Data("{}".utf8))
        try await reject(.invalidCatalog) { _ = try await invalidPin.listing() }
        try await reject(.invalidCatalog) { _ = try await fixture(rows, tampered: true).listing() }
        for path in ["../offline.zip", "https://other.invalid/archive.zip"] {
            var invalid = rows
            var file = invalid[0]["offline"] as! Row
            file["path"] = path
            invalid[0]["offline"] = file
            try await reject(.invalidCatalog) { _ = try await fixture(invalid).listing() }
        }
        for (key, value) in [("installed_bytes", 167_772_161), ("bytes", 134_217_729), ("bytes", 0)] {
            var invalid = rows
            var file = invalid[0]["offline"] as! Row
            file[key] = value
            invalid[0]["offline"] = file
            try await reject(.invalidCatalog) { _ = try await fixture(invalid).listing() }
        }
        for key in ["graph_sha256", "mbtiles_sha256", "archive_sha256"] {
            var invalid = rows
            invalid[0][key] = String(repeating: "a", count: 64)
            try await reject(.invalidCatalog) { _ = try await fixture(invalid).listing() }
        }
        var doubled = rows
        doubled[1] = doubled[0]
        try await reject(.invalidCatalog) { _ = try await fixture(doubled).listing() }

        let client = try fixture(rows)
        let listing = try await client.listing()
        precondition(listing.count == 3 && mock.complete())
        mock.add("online.json", .init(code: 503))
        try await reject(.network) { _ = try await client.listing() }
        precondition(mock.complete())
        let item = listing.first { $0.sha256 == hash }!
        let file = folder.appendingPathComponent("region.part")
        let marker = file.appendingPathExtension("resume")
        let replacement = AtlasPackDescriptor(regionID: item.regionID, sha256: hash, bytes: item.bytes,
                                             installedBytes: item.installedBytes, url: URL(string: "https://other.invalid/")!)
        try await reject(.invalidCatalog) { try await client.download(replacement, to: file, cellular: false) { _ in } }
        let link = folder.appendingPathComponent("unsafe")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: file)
        try await reject(.storage) { try await client.download(item, to: link, cellular: false) { _ in } }
        let headers = ["Content-Type": "application/zip", "Content-Length": String(bytes.count),
                       "ETag": tag, "Accept-Ranges": "bytes"]
        let split = 150_000
        let prefix = bytes.prefix(split)
        let suffix = bytes.subdata(in: split..<bytes.count)
        var ranged = headers
        ranged["Content-Range"] = "bytes \(split)-\(bytes.count-1)/\(bytes.count)"
        ranged["Content-Length"] = String(suffix.count)
        func pause(_ response: [String: String]) async throws {
            mock.add("offline.zip", .init(headers: response, body: prefix, waitForCancellation: true))
            let tracker = Tracking()
            let pending = Task {
                try await client.download(item, to: file, cellular: false) { tracker.log($0) }
            }
            for _ in 0..<200 {
                let size = try? file.resourceValues(forKeys: [.fileSizeKey]).fileSize
                if size == split && tracker.samples.count >= 2 { break }
                try await Task.sleep(nanoseconds: 10_000_000)
            }
            pending.cancel()
            do { try await pending.value; fatalError("Cancellation ignored") } catch is CancellationError {}
            let result = try Data(contentsOf: file)
            precondition(result == prefix && tracker.samples.first == 0)
        }
        func get(_ reply: Replies.Response, cellular: Bool = false) async throws -> URLRequest {
            mock.add("offline.zip", reply)
            let tracker = Tracking()
            try await client.download(item, to: file, cellular: cellular) { tracker.log($0) }
            let contents = try Data(contentsOf: file)
            precondition(contents == bytes && tracker.samples.last == Int64(bytes.count))
            precondition(!FileManager.default.fileExists(atPath: marker.path))
            let request = mock.logs().last!
            #if !os(Linux)
            precondition(request.allowsCellularAccess == cellular)
            #endif
            return request
        }
        try await pause(headers)
        precondition(AtlasPackClient.canResume(item, at: file))
        var mismatched = ranged
        mismatched["Content-Range"] = "bytes 0-149999/300000"
        try await reject(.invalidResponse) { _ = try await get(.init(code: 206, headers: mismatched, body: suffix)) }
        let resumed = try await get(.init(code: 206, headers: ranged, body: suffix))
        precondition(resumed.value(forHTTPHeaderField: "Range") == "bytes=\(split)-")
        precondition(resumed.value(forHTTPHeaderField: "If-Range") == tag)
        try await pause(headers)
        let reset = try await get(.init(headers: headers, body: bytes))
        precondition(reset.value(forHTTPHeaderField: "Range") != nil)
        try await pause(headers)
        mock.add("offline.zip", .init(code: 416))
        let retry = try await get(.init(headers: headers, body: bytes))
        precondition(retry.value(forHTTPHeaderField: "Range") == nil)
        var noTag = headers
        noTag["ETag"] = nil
        try await pause(noTag)
        precondition(!AtlasPackClient.canResume(item, at: file))
        let fresh = try await get(.init(headers: headers, body: bytes), cellular: true)
        precondition(fresh.value(forHTTPHeaderField: "Range") == nil)

        for status in [403, 302, 404, 429, 503] {
            try await reject(status >= 429 ? .network : .invalidResponse) { _ = try await get(.init(code: status)) }
        }
        try await reject(.invalidResponse) { _ = try await get(.init(headers: headers, otherOrigin: true)) }
        try await reject(.invalidResponse) { _ = try await get(.init(code: 206, headers: ranged, body: suffix)) }
        try await reject(.invalidResponse) { _ = try await get(.init(headers: ["Content-Type": "text/html"])) }
        try await reject(.invalidResponse) { _ = try await get(.init(headers: ["Content-Type": "application/zip",
                                                                            "Content-Length": "300001"])) }
        try await reject(.invalidResponse) {
            _ = try await get(.init(headers: ["Content-Type": "application/zip"], body: bytes + Data([0])))
        }
        try await reject(.network) { _ = try await get(.init(headers: headers, body: prefix)) }
        precondition(mock.complete())
        print("PASS pinned indexes, privacy, authenticated paths, bounds, cancellation, Range, 200/416 restart, no ETag, bad responses")
        if !args[3].isEmpty {
            let site = URL(fileURLWithPath: args[3], isDirectory: true)
            let online = try Data(contentsOf: site.appendingPathComponent("online.json"))
            let listing = try Data(contentsOf: site.appendingPathComponent("catalog.json"))
            let actual = try JSONSerialization.jsonObject(with: online) as! Row
            let base = String((actual["catalog"] as! String).dropLast("catalog.json".count))
            let local = try make(base, online: online)!
            index("online.json", online)
            index("catalog.json", listing)
            let values = try await local.listing()
            precondition(values.count == 3)
            let overview = values.first { $0.regionID == "sa-national" }!
            let zip = try Data(contentsOf: site.appendingPathComponent("releases/\(overview.sha256)/offline.zip"))
            mock.add("offline.zip", .init(headers: ["Content-Type": "application/zip", "Content-Length": String(zip.count)], body: zip))
            let target = folder.appendingPathComponent("overview.zip")
            try await local.download(overview, to: target, cellular: false) { _ in }
            let received = try Data(contentsOf: target)
            precondition(received == zip && PassengerDigest.hex(received) == overview.sha256 && mock.complete())
            print("PASS local Vision 01 delivery, \(values.count) descriptors, \(received.count) streamed bytes matched")
        }
    }
}
