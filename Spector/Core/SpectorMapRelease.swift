import Foundation
#if os(Linux)
import FoundationNetworking
#endif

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
        struct Source: Codable, Hashable, Sendable { let attribution: String; var region: String? = nil }
        struct Region: Codable, Hashable, Sendable {
            let region_id: String
            let locales: [String]
            var country_iso: String? = nil
        }
        var profile: String? = nil
        var region_policy: Region? = nil
        let schema_version: Int
        let graph_sha256: String
        let gazetteer_sha256: String
        let bounds: [Double]
        let min_zoom: Int
        let max_zoom: Int
        let source: Source
        struct Fusion: Codable, Hashable, Sendable { let attribution: String }
        let fusion: Fusion?
        init(schema_version: Int, graph_sha256: String, gazetteer_sha256: String, bounds: [Double],
             min_zoom: Int, max_zoom: Int, source: Source, fusion: Fusion? = nil) {
            self.schema_version = schema_version; self.graph_sha256 = graph_sha256; self.gazetteer_sha256 = gazetteer_sha256
            self.bounds = bounds; self.min_zoom = min_zoom; self.max_zoom = max_zoom
            self.source = source; self.fusion = fusion
        }
        var attribution: String {
            [source.attribution, fusion?.attribution].compactMap { $0 }.joined(separator: "; ")
        }
    }
    let version: String
    let manifest: Manifest
    let tilejson: URL
    let style_ar: URL
    let style_en: URL
    let labels_available: Bool
    let style_ar_dark: URL?
    let style_en_dark: URL?
    let assets_sha256: String?
    struct Theme: Codable, Hashable, Sendable {
        let day, night: URL
    }
    private let styles: [String: Theme]?
    private let pinned_styles: [String: Theme]?
    private let style_revision: String?

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        version = try c.decode(String.self, forKey: .version)
        manifest = try c.decode(Manifest.self, forKey: .manifest)
        tilejson = try c.decode(URL.self, forKey: .tilejson)
        labels_available = try c.decode(Bool.self, forKey: .labels_available)
        assets_sha256 = try c.decodeIfPresent(String.self, forKey: .assets_sha256)
        styles = try c.decodeIfPresent([String: Theme].self, forKey: .styles)
        pinned_styles = c.contains(.pinned_styles) ? try c.decode([String: Theme].self, forKey: .pinned_styles) : nil
        style_revision = c.contains(.style_revision) ? try c.decode(String.self, forKey: .style_revision) : nil
        if manifest.schema_version == 2 {
            guard let styles, let first = manifest.region_policy?.locales.first, let fallback = styles[first] else {
                throw RideError.serviceUnavailable
            }
            let english = styles["en"] ?? fallback
            let arabic = styles["ar"] ?? english
            style_ar = arabic.day; style_ar_dark = arabic.night
            style_en = english.day; style_en_dark = english.night
        } else {
            style_ar = try c.decode(URL.self, forKey: .style_ar)
            style_en = try c.decode(URL.self, forKey: .style_en)
            style_ar_dark = try c.decodeIfPresent(URL.self, forKey: .style_ar_dark)
            style_en_dark = try c.decodeIfPresent(URL.self, forKey: .style_en_dark)
        }
    }

    private func checkThemes(_ table: [String: Theme], origin: PassengerOrigin, pinned: Bool) throws {
        let locales = manifest.region_policy?.locales ?? ["ar", "en"]
        guard Set(table.keys) == Set(locales), (1...16).contains(locales.count),
              table.count == locales.count else { throw RideError.serviceUnavailable }
        for (language, pair) in table {
            guard language.range(of: #"^[A-Za-z0-9-]{2,35}$"#, options: .regularExpression) != nil else {
                throw RideError.serviceUnavailable
            }
            for (url, suffix) in [(pair.day, ""), (pair.night, "-dark")] {
                var root = "/maps/\(version)"
                if pinned {
                    let hash = url.deletingLastPathComponent().lastPathComponent
                    guard Self.fingerprint(hash) else { throw RideError.serviceUnavailable }
                    root += "/styles/\(hash)"
                }
                guard url == origin.endpoint(root + "/style-\(language)\(suffix).json") else {
                    throw RideError.serviceUnavailable
                }
            }
        }
    }

    func language(_ requested: String) -> String {
        let locales = manifest.region_policy?.locales ?? ["ar", "en"]
        if locales.contains(requested) { return requested }
        if let match = locales.first(where: { $0.hasPrefix(requested + "-") }) { return match }
        return locales.contains("en") ? "en" : (locales.first ?? "en")
    }

    func style(language requested: String, dark: Bool) -> URL {
        let code = language(requested)
        if let pair = (pinned_styles ?? styles)?[code] { return dark ? pair.night : pair.day }
        return style(arabic: code == "ar", dark: dark)
    }

    init(version: String, manifest: Manifest, tilejson: URL, style_ar: URL, style_en: URL,
         labels_available: Bool, style_ar_dark: URL? = nil, style_en_dark: URL? = nil,
         assets_sha256: String? = nil) {
        styles = nil; pinned_styles = nil; style_revision = nil
        self.version = version; self.manifest = manifest; self.tilejson = tilejson
        self.style_ar = style_ar; self.style_en = style_en; self.labels_available = labels_available
        self.style_ar_dark = style_ar_dark; self.style_en_dark = style_en_dark; self.assets_sha256 = assets_sha256
    }

    static func fingerprint(_ value: String) -> Bool {
        value.utf8.count == 64 && value.utf8.allSatisfy { (48...57).contains($0) || (97...102).contains($0) }
    }
    func validate(origin: PassengerOrigin) throws {
        let b = manifest.bounds
        guard Self.fingerprint(version), Self.fingerprint(manifest.graph_sha256),
              Self.fingerprint(manifest.gazetteer_sha256),
              b.count == 4, b.allSatisfy(\.isFinite),
              (-180...180).contains(b[0]), (-180...180).contains(b[2]),
              (-85...85).contains(b[1]), (-85...85).contains(b[3]), b[0] <= b[2], b[1] <= b[3],
              (0...22).contains(manifest.min_zoom), (manifest.min_zoom...22).contains(manifest.max_zoom),
              !manifest.source.attribution.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              manifest.fusion.map({ !$0.attribution.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }) ?? true,
              assets_sha256.map({ Self.fingerprint($0) && labels_available }) ?? true,
              tilejson == origin.endpoint("/maps/\(version)/tilejson.json") else { throw RideError.serviceUnavailable }
        if let pinned_styles { try checkThemes(pinned_styles, origin: origin, pinned: true) }
        else if style_revision != nil { throw RideError.serviceUnavailable }
        if manifest.schema_version == 2 {
            guard let styles, let region = manifest.region_policy, !region.region_id.isEmpty,
                  manifest.profile == "regional-vector-basemap-v2", region.region_id == manifest.source.region else {
                throw RideError.serviceUnavailable
            }
            try checkThemes(styles, origin: origin, pinned: false)
            return
        }
        guard manifest.schema_version == 1, manifest.region_policy == nil, styles == nil,
              manifest.profile == nil || manifest.profile == "saudi-vector-basemap-v1",
              (style_ar_dark == nil) == (style_en_dark == nil),
              pinned_styles == nil || style_ar_dark != nil,
              style_ar_dark.map({ $0 == origin.endpoint("/maps/\(version)/style-ar-dark.json") }) ?? true,
              style_en_dark.map({ $0 == origin.endpoint("/maps/\(version)/style-en-dark.json") }) ?? true,
              style_en == origin.endpoint("/maps/\(version)/style-en.json"),
              style_ar == origin.endpoint("/maps/\(version)/style-ar.json") else { throw RideError.serviceUnavailable }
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
    func style(arabic: Bool, dark: Bool = false) -> URL {
        if dark, let url = arabic ? style_ar_dark : style_en_dark { return url }
        return arabic ? style_ar : style_en
    }

    func validateStyle(_ style: [String: Any], origin: PassengerOrigin) throws {
        guard style["version"] as? Int == 8,
              let sources = style["sources"] as? [String: [String: String]],
              sources == ["spector": ["type": "vector", "url": tilejson.absoluteString]],
              style["imports"] == nil, style["glyphs"] == nil || style["glyphs"] is String,
              (style["glyphs"] != nil) == labels_available else { throw RideError.serviceUnavailable }
        if let sha = assets_sha256 {
            let root = origin.endpoint("/maps/assets/\(sha)").absoluteString
            guard style["sprite"] as? String == root + "/sprite",
                  style["glyphs"] as? String == root + "/{fontstack}/{range}.pbf" else { throw RideError.serviceUnavailable }
        } else {
            guard style["sprite"] == nil else { throw RideError.serviceUnavailable }
            if let glyphs = style["glyphs"] as? String {
                let concrete = glyphs.replacingOccurrences(of: "{fontstack}", with: "fonts").replacingOccurrences(of: "{range}", with: "0-255")
                guard let parts = URLComponents(string: concrete), parts.scheme == "https",
                      parts.host?.isEmpty == false, parts.user == nil, parts.password == nil, parts.query == nil, parts.fragment == nil,
                      glyphs.components(separatedBy: "{fontstack}").count == 2,
                      glyphs.components(separatedBy: "{range}").count == 2 else { throw RideError.serviceUnavailable }
            }
        }
    }

    private var declaredStyleURLs: Set<URL> {
        if let table = pinned_styles ?? styles {
            return Set(table.values.flatMap { [$0.day, $0.night] })
        }
        return Set([style_en, style_ar, style_en_dark, style_ar_dark].compactMap { $0 })
    }

    // Rust hashes serde_json::to_vec before serving the style. Parsing and
    // re-encoding first would lose byte identity, including key order.
    func validateStyleData(_ bytes: Data, url: URL, origin: PassengerOrigin) throws {
        guard bytes.count <= 262_144, declaredStyleURLs.contains(url),
              (pinned_styles != nil) == (style_revision != nil) else { throw RideError.serviceUnavailable }
        if pinned_styles != nil {
            let digest = PassengerDigest.hex(bytes)
            guard digest == url.deletingLastPathComponent().lastPathComponent else { throw RideError.serviceUnavailable }
        }
        guard let style = try JSONSerialization.jsonObject(with: bytes) as? [String: Any],
              let layers = style["layers"] as? [[String: Any]], !layers.isEmpty else {
            throw RideError.serviceUnavailable
        }
        if let style_revision {
            guard !style_revision.isEmpty, let metadata = style["metadata"] as? [String: Any],
                  metadata["spector:style_revision"] as? String == style_revision else {
                throw RideError.serviceUnavailable
            }
        }
        try validateStyle(style, origin: origin)
    }

    private struct TileDocument: Decodable {
        let tilejson, scheme, attribution: String
        let minzoom, maxzoom: Int
        let bounds: [Double]
        let tiles: [String]
    }

    func validateTileData(_ bytes: Data, origin: PassengerOrigin) throws {
        guard bytes.count <= 262_144 else { throw RideError.serviceUnavailable }
        let tile = try JSONDecoder().decode(TileDocument.self, from: bytes)
        guard tile.tilejson == "3.0.0", tile.scheme == "xyz",
              tile.bounds == manifest.bounds, tile.minzoom == manifest.min_zoom, tile.maxzoom == manifest.max_zoom,
              tile.attribution == manifest.attribution,
              tile.tiles == [origin.url.absoluteString + "/maps/\(version)/tiles/{z}/{x}/{y}.pbf"] else {
            throw RideError.serviceUnavailable
        }
    }

    private static func newMapSession() -> URLSession {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.urlCredentialStorage = nil
        configuration.urlCache = nil
        configuration.httpCookieStorage = nil
        configuration.httpShouldSetCookies = false
        configuration.timeoutIntervalForRequest = 15
        configuration.timeoutIntervalForResource = 25
        return URLSession(configuration: configuration, delegate: PassengerNoRedirect(), delegateQueue: nil)
    }

    #if os(Linux)
    private static let hostMapSession = newMapSession()
    #endif
    static func discover(origin: PassengerOrigin) async throws -> SpectorMapRelease {
        #if os(Linux)
        let session = hostMapSession
        #else
        let session = newMapSession()
        defer { session.finishTasksAndInvalidate() }
        #endif
        let (data, response) = try await session.data(from: origin.endpoint("/maps/current.json"))
        guard let http = response as? HTTPURLResponse, http.statusCode == 200, data.count <= 262_144 else {
            throw RideError.serviceUnavailable
        }
        let release = try JSONDecoder().decode(Self.self, from: data)
        try release.validate(origin: origin)
        // Only legacy manifests without pinned_styles may use mutable URLs.
        // A failed pinned download never falls back to an unverified style.
        for url in release.declaredStyleURLs {
            try Task.checkCancellation()
            let (bytes, response) = try await session.data(from: url)
            guard (response as? HTTPURLResponse)?.statusCode == 200 else { throw RideError.serviceUnavailable }
            try release.validateStyleData(bytes, url: url, origin: origin)
        }
        let (tileBytes, tileResponse) = try await session.data(from: release.tilejson)
        guard (tileResponse as? HTTPURLResponse)?.statusCode == 200 else { throw RideError.serviceUnavailable }
        try release.validateTileData(tileBytes, origin: origin)
        return release
    }
}
