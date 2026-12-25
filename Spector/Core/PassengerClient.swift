import Foundation

struct PassengerMapRelease: Codable, Equatable, Sendable {
    let version: String
    let graphSha256: String
    let gazetteerSha256: String
    let bounds: [Double]
    let minZoom: Int
    let maxZoom: Int
    let attribution: String
    let labelsAvailable: Bool

    var center: GeoPoint {
        GeoPoint(latitude: (bounds[1] + bounds[3]) / 2,
                 longitude: (bounds[0] + bounds[2]) / 2)
    }

    var isValid: Bool {
        [version, graphSha256, gazetteerSha256].allSatisfy { value in
            value.utf8.count == 64 && value.utf8.allSatisfy {
                (48...57).contains($0) || (97...102).contains($0)
            }
        }
        && bounds.count == 4
        && bounds.allSatisfy(\.isFinite)
        && -180 <= bounds[0] && bounds[0] < bounds[2] && bounds[2] <= 180
        && -85 <= bounds[1] && bounds[1] < bounds[3] && bounds[3] <= 85
        && 0 <= minZoom && minZoom <= maxZoom && maxZoom <= 22
        && !attribution.isEmpty
    }
}

struct PassengerSession: Codable, Equatable, Sendable {
    let mode: String
    let apiVersion: Int
    let sessionId: UUID
    let expiresAtMs: Int64
    let map: PassengerMapRelease
    let driverSimulationEnabled: Bool
    let serviceClasses: [String]
}

struct PassengerClient: Sendable {
    let origin: URL
    private let code: String

    init(origin: URL, code: String) throws {
        guard Self.acceptsOrigin(origin),
              code.utf8.count == 64, code.utf8.allSatisfy({
                  (48...57).contains($0) || (97...102).contains($0)
              }) else {
            throw RideError.invalidPairing
        }
        self.origin = origin
        self.code = code
    }

    static func acceptsOrigin(_ origin: URL) -> Bool {
        guard let parts = URLComponents(url: origin, resolvingAgainstBaseURL: false),
              parts.scheme?.lowercased() == "https", let host = parts.host, !host.isEmpty,
              parts.user == nil, parts.password == nil, parts.query == nil, parts.fragment == nil,
              ["", "/"].contains(parts.percentEncodedPath) else { return false }
        #if DEBUG && targetEnvironment(simulator)
        if host == "127.0.0.1", parts.port == 18443 { return true }
        #endif
        return parts.port == nil || parts.port == 443
    }

    func openSession() async throws -> PassengerSession {
        let session: PassengerSession = try await get("v1/mobile/session")
        guard session.mode == "sandbox", session.apiVersion == 1, session.map.isValid,
              Date(timeIntervalSince1970: Double(session.expiresAtMs) / 1000) > Date(),
              !session.serviceClasses.isEmpty else { throw RideError.invalidPairing }
        let maps = "maps/\(session.map.version)"
        let current: CurrentMap = try await request("maps/current.json", body: nil, authenticated: false)
        guard current.version == session.map.version,
              current.manifest.graphSha256 == session.map.graphSha256,
              current.manifest.gazetteerSha256 == session.map.gazetteerSha256,
              current.manifest.bounds == session.map.bounds else {
            throw RideError.inconsistentMap
        }
        let expectedTileJSON = endpoint("\(maps)/tilejson.json")
        for language in ["en", "ar"] {
            let style: NativeStyle = try await request(
                "\(maps)/style-\(language).json", body: nil, authenticated: false
            )
            guard style.version == 8, style.sources.count == 1,
                  let source = style.sources["spector"], source.type == "vector",
                  source.url == expectedTileJSON, style.sprite == nil else {
                throw RideError.inconsistentMap
            }
            if let glyphs = style.glyphs {
                let rendered = glyphs.replacingOccurrences(of: "{fontstack}", with: "NotoSans")
                    .replacingOccurrences(of: "{range}", with: "0-255")
                guard let glyphURL = URL(string: rendered), glyphURL.scheme == "https",
                      glyphURL.host == origin.host, (glyphURL.port ?? 443) == (origin.port ?? 443),
                      glyphURL.user == nil, glyphURL.password == nil else { throw RideError.inconsistentMap }
            }
        }
        let tiles: TileJSON = try await request("\(maps)/tilejson.json", body: nil, authenticated: false)
        let template = endpoint("\(maps)/tiles").absoluteString + "/{z}/{x}/{y}.pbf"
        guard tiles.scheme == "xyz", tiles.tiles == [template], tiles.bounds == session.map.bounds else {
            throw RideError.inconsistentMap
        }
        return session
    }

    func endpoint(_ path: String) -> URL {
        path.split(separator: "/").reduce(origin) { $0.appendingPathComponent(String($1)) }
    }

    func get<Output: Decodable>(_ path: String) async throws -> Output {
        try await request(path, body: nil, authenticated: true)
    }

    func post<Input: Encodable, Output: Decodable>(_ path: String, body: Input) async throws -> Output {
        let encoder = JSONEncoder()
        encoder.keyEncodingStrategy = .convertToSnakeCase
        return try await request(path, body: encoder.encode(body), authenticated: true)
    }

    private func request<Output: Decodable>(_ path: String, body: Data?, authenticated: Bool) async throws -> Output {
        var request = URLRequest(url: endpoint(path), cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 15)
        request.httpMethod = body == nil ? "GET" : "POST"
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        if authenticated {
            request.setValue("Bearer \(code)", forHTTPHeaderField: "Authorization")
        }
        if let body {
            request.httpBody = body
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        }
        let (data, response) = try await Self.session.data(for: request)
        guard let http = response as? HTTPURLResponse else { throw RideError.serviceUnavailable }
        switch http.statusCode {
        case 200...299: break
        case 400, 422: throw RideError.invalidRoute
        case 401, 403: throw RideError.invalidPairing
        case 404: throw RideError.noRide
        case 409: throw RideError.conflict
        default: throw RideError.serviceUnavailable
        }
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        return try decoder.decode(Output.self, from: data)
    }

    private static let session: URLSession = {
        let config = URLSessionConfiguration.ephemeral
        config.httpShouldSetCookies = false
        config.urlCredentialStorage = nil
        config.urlCache = nil
        return URLSession(configuration: config, delegate: NoRedirect(), delegateQueue: nil)
    }()

    private final class NoRedirect: NSObject, URLSessionTaskDelegate {
        func urlSession(_ session: URLSession, task: URLSessionTask,
                        willPerformHTTPRedirection response: HTTPURLResponse, newRequest request: URLRequest,
                        completionHandler: @escaping @Sendable (URLRequest?) -> Void) {
            completionHandler(nil)
        }
    }

    private struct CurrentMap: Decodable {
        struct Manifest: Decodable {
            let graphSha256: String
            let gazetteerSha256: String
            let bounds: [Double]
        }
        let version: String
        let manifest: Manifest
    }

    private struct NativeStyle: Decodable {
        struct Source: Decodable {
            let type: String
            let url: URL
        }
        let version: Int
        let sources: [String: Source]
        let sprite: String?
        let glyphs: String?
    }

    private struct TileJSON: Decodable {
        let scheme: String
        let tiles: [String]
        let bounds: [Double]
    }
}
