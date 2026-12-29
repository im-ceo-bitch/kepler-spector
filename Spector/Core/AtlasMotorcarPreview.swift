#if DEBUG
import Foundation
#if os(Linux)
import FoundationNetworking
#endif

/// Proposed Maps contract, only enabled in a configured Debug scheme.
/// One user-confirmed request, without a passenger session, addresses or titles.
struct AtlasMotorcarPreview: Sendable {
    static let profile = "regional-motorcar-mapped-v2"
    static let byteLimit = 5 * 1024 * 1024
    private let endpoint: URL
    private let graph: String
    var host: String { endpoint.host ?? "" }

    init?(environment: [String: String] = ProcessInfo.processInfo.environment) {
        guard let base = environment["SPECTOR_CAR_ORIGIN"],
              let pin = environment["SPECTOR_CAR_GRAPH_SHA256"], AtlasCatalog.digest(pin),
              let origin = try? PassengerOrigin(base) else { return nil }
        endpoint = origin.endpoint("/v1/maps/motorcar/route")
        graph = pin
    }

    struct Query: Encodable, Sendable {
        let request_id, graph_sha256, profile, priority: String
        let from, to: PassengerPoint
    }

    private struct Header: Decodable {
        let request_id, graph_sha256, profile, priority, status: String
    }

    private struct Path: Decodable {
        let distance_m, driving_seconds: Double
        let geometry_complete: Bool
        let geometry_point_count: Int
        let geometry: [PassengerPoint]
        // One length for every consecutive pair, in travel order, including
        // partial first/last edges. An omitted stretch must not become a chord.
        let segment_distance_mm: [Int]
    }

    func request(for journey: AtlasJourney, country: AtlasCatalog.Region) throws -> Query {
        guard country.overview, journey.fits(in: country), let a = journey.start, let b = journey.end,
              AtlasRoutePlan.separation(a.point, b.point) >= 15 else { throw AtlasRoutingError.outsideCoverage }
        return Query(request_id: UUID().uuidString, graph_sha256: graph, profile: Self.profile,
                     priority: journey.priority.rawValue, from: PassengerPoint(a.point), to: PassengerPoint(b.point))
    }

    func decode(_ data: Data, for query: Query, country: AtlasCatalog.Region) throws -> AtlasRoutePlan {
        try Task.checkCancellation()
        guard country.overview, query.graph_sha256 == graph, query.profile == Self.profile,
              country.contains(query.from.point), country.contains(query.to.point),
              data.count <= Self.byteLimit, let header = try? JSONDecoder().decode(Header.self, from: data),
              header.request_id == query.request_id, header.graph_sha256 == graph,
              header.profile == Self.profile, header.priority == query.priority else {
            throw AtlasRoutingError.testFailed
        }
        switch header.status {
        case "outside_coverage": throw AtlasRoutingError.outsideCoverage
        case "no_road": throw AtlasRoutingError.noRoad
        case "no_route": throw AtlasRoutingError.noRoute
        case "ok": break
        default: throw AtlasRoutingError.testFailed
        }
        guard let path = try? JSONDecoder().decode(Path.self, from: data),
              path.geometry_complete, (2...50_000).contains(path.geometry_point_count),
              path.geometry.count == path.geometry_point_count,
              path.segment_distance_mm.count == path.geometry.count - 1,
              let a = path.geometry.first?.point, let b = path.geometry.last?.point,
              country.contains(a), path.driving_seconds >= 1,
              path.distance_m >= 1, path.distance_m / path.driving_seconds <= 70 else {
            throw AtlasRoutingError.testFailed
        }
        var total = 0.0
        let points = path.geometry.map(\.point)
        for (i, mm) in path.segment_distance_mm.enumerated() {
            if i & 255 == 0 { try Task.checkCancellation() }
            guard (1...5_000_000).contains(mm), country.contains(points[i + 1]),
                  points[i] != points[i+1] else { throw AtlasRoutingError.testFailed }
            let metres = Double(mm) / 1000
            let span = AtlasRoutePlan.separation(points[i], points[i + 1])
            guard abs(metres - span) <= 0.10 + 0.01 * metres else { throw AtlasRoutingError.testFailed }
            total += metres
        }
        let result = AtlasRoutePlan(path: points, metres: path.distance_m, seconds: path.driving_seconds,
            startOffset: AtlasRoutePlan.separation(query.from.point, a),
            endOffset: AtlasRoutePlan.separation(query.to.point, b), source: .testMotorcar)
        guard abs(total - path.distance_m) <= 1, result.connects(query.from.point, query.to.point) else {
            throw AtlasRoutingError.testFailed
        }
        return result
    }

    func prepare(_ query: Query) throws -> URLRequest {
        var request = URLRequest(url: endpoint, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 15)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        request.httpBody = try JSONEncoder().encode(query)
        return request
    }

    func plan(_ journey: AtlasJourney, country: AtlasCatalog.Region) async throws -> AtlasRoutePlan {
        let query = try request(for: journey, country: country)
        let wire = try prepare(query)
        let config = URLSessionConfiguration.ephemeral
        config.urlCache = nil
        config.httpCookieStorage = nil
        config.urlCredentialStorage = nil
        config.timeoutIntervalForResource = 25
        let session = URLSession(configuration: config, delegate: PassengerNoRedirect(), delegateQueue: nil)
        defer { session.invalidateAndCancel() }
        try Task.checkCancellation()
        func accept(_ response: URLResponse) throws {
            guard let http = response as? HTTPURLResponse, http.url == endpoint, http.statusCode == 200,
                  http.mimeType == "application/json", http.expectedContentLength <= Self.byteLimit else {
                throw AtlasRoutingError.testFailed
            }
        }
        #if os(Linux)
        let (data, response) = try await session.data(for: wire)
        try accept(response)
        #else
        let (bytes, response) = try await session.bytes(for: wire)
        try accept(response)
        var data = Data()
        for try await byte in bytes {
            if data.count & 16383 == 0 { try Task.checkCancellation() }
            guard data.count < Self.byteLimit else { throw AtlasRoutingError.testFailed }
            data.append(byte)
        }
        #endif
        return try decode(data, for: query, country: country)
    }
}
#endif
