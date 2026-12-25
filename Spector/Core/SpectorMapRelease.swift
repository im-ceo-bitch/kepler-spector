import Foundation

/// Only a dedicated HTTPS passenger origin is supported. Never accept credentials,
/// arbitrary paths, fragments or query strings in a configured origin.
struct PassengerOrigin: Codable, Hashable, Sendable {
    let url: URL
    init(_ input: String) throws {
        guard var parts = URLComponents(string: input.trimmingCharacters(in: .whitespacesAndNewlines)),
              parts.scheme?.lowercased() == "https", let host = parts.host, !host.isEmpty,
              parts.user == nil, parts.password == nil, parts.query == nil, parts.fragment == nil,
              parts.path.isEmpty || parts.path == "/" else { throw RideError.serviceUnavailable }
        parts.scheme = "https"; parts.host = host.lowercased(); parts.path = ""
        guard let url = parts.url else { throw RideError.serviceUnavailable }
        self.url = url
    }
    func endpoint(_ path: String) -> URL {
        url.appendingPathComponent(String(path.drop(while: { $0 == "/" })))
    }
}

/// Passenger HTTP requests must not follow a redirect (including to another
/// origin). The renderer receives only public, immutable style URLs, never tokens.
final class PassengerNoRedirect: NSObject, URLSessionTaskDelegate, @unchecked Sendable {
    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) {
        completionHandler(nil)
    }
}

struct SpectorMapRelease: Codable, Hashable, Sendable {
    struct Manifest: Codable, Hashable, Sendable {
        struct Source: Codable, Hashable, Sendable { let attribution: String }
        let schema_version: Int
        let graph_sha256: String
        let gazetteer_sha256: String
        let bounds: [Double]
        let min_zoom: Int
        let max_zoom: Int
        let source: Source
    }
    let version: String
    let manifest: Manifest
    let tilejson: URL
    let style_ar: URL
    let style_en: URL
    let labels_available: Bool

    static func fingerprint(_ value: String) -> Bool {
        value.utf8.count == 64 && value.utf8.allSatisfy { (48...57).contains($0) || (97...102).contains($0) }
    }
    func validate(origin: PassengerOrigin) throws {
        let b = manifest.bounds
        guard Self.fingerprint(version), Self.fingerprint(manifest.graph_sha256),
              Self.fingerprint(manifest.gazetteer_sha256), manifest.schema_version == 1,
              b.count == 4, b.allSatisfy(\.isFinite),
              (-180...180).contains(b[0]), (-180...180).contains(b[2]),
              (-85...85).contains(b[1]), (-85...85).contains(b[3]), b[0] <= b[2], b[1] <= b[3],
              (0...22).contains(manifest.min_zoom), (manifest.min_zoom...22).contains(manifest.max_zoom),
              !manifest.source.attribution.isEmpty,
              style_en == origin.endpoint("/maps/\(version)/style-en.json"),
              style_ar == origin.endpoint("/maps/\(version)/style-ar.json"),
              tilejson == origin.endpoint("/maps/\(version)/tilejson.json") else { throw RideError.serviceUnavailable }
    }
    private var validBounds: Bool {
        let b = manifest.bounds
        return b.count == 4 && b.allSatisfy(\.isFinite)
            && (-180...180).contains(b[0]) && (-180...180).contains(b[2])
            && (-85...85).contains(b[1]) && (-85...85).contains(b[3])
            && b[0] <= b[2] && b[1] <= b[3]
    }
    var center: GeoPoint {
        guard validBounds else { return .init(latitude: 0, longitude: 0) }
        return .init(latitude: (manifest.bounds[1]+manifest.bounds[3])/2, longitude: (manifest.bounds[0]+manifest.bounds[2])/2)
    }
    func contains(_ point: GeoPoint) -> Bool {
        guard validBounds, point.isValid else { return false }
        let b = manifest.bounds
        return (b[0]...b[2]).contains(point.longitude) && (b[1]...b[3]).contains(point.latitude)
    }
    func displayZoom(_ proposed: Double) -> Double {
        // Allow overzoom for precise pin placement, never zoom below the
        // published tile coverage. The renderer's absolute limit is 22.
        min(22, max(Double(manifest.min_zoom), proposed.isFinite ? proposed : 12))
    }
    func style(arabic: Bool) -> URL { arabic ? style_ar : style_en }

    static func discover(origin: PassengerOrigin) async throws -> SpectorMapRelease {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.urlCache = nil
        configuration.httpCookieStorage = nil
        configuration.httpShouldSetCookies = false
        configuration.timeoutIntervalForRequest = 15
        configuration.timeoutIntervalForResource = 25
        let session = URLSession(configuration: configuration, delegate: PassengerNoRedirect(), delegateQueue: nil)
        defer { session.finishTasksAndInvalidate() }
        let (data, response) = try await session.data(from: origin.endpoint("/maps/current.json"))
        guard let http = response as? HTTPURLResponse, http.statusCode == 200, data.count <= 262_144 else {
            throw RideError.serviceUnavailable
        }
        let release = try JSONDecoder().decode(Self.self, from: data)
        try release.validate(origin: origin)
        // Verify the backend's immutable style and tile template before accepting
        // a release. Fonts may use a separate licensed HTTPS glyph endpoint.
        for url in [release.style_en, release.style_ar] {
            let (bytes, response) = try await session.data(from: url)
            guard (response as? HTTPURLResponse)?.statusCode == 200, bytes.count <= 262_144,
                  let style = try JSONSerialization.jsonObject(with: bytes) as? [String: Any],
                  style["version"] as? Int == 8, style["sprite"] == nil,
                  let sources = style["sources"] as? [String: [String: String]],
                  sources.count == 1, let spector = sources["spector"], spector["type"] == "vector",
                  spector["url"] == release.tilejson.absoluteString else { throw RideError.serviceUnavailable }
            if let glyphs = style["glyphs"] as? String {
                guard glyphs.hasPrefix("https://"), glyphs.contains("{fontstack}"), glyphs.contains("{range}") else {
                    throw RideError.serviceUnavailable
                }
            }
        }
        let (tileBytes, tileResponse) = try await session.data(from: release.tilejson)
        guard (tileResponse as? HTTPURLResponse)?.statusCode == 200, tileBytes.count <= 262_144,
              let tile = try JSONSerialization.jsonObject(with: tileBytes) as? [String: Any],
              let templates = tile["tiles"] as? [String],
              templates == [origin.url.absoluteString + "/maps/\(release.version)/tiles/{z}/{x}/{y}.pbf"] else {
            throw RideError.serviceUnavailable
        }
        return release
    }
}
