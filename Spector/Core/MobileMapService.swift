import Foundation

@MainActor
protocol PassengerMapService {
    func search(_ query: String, nearby point: GeoPoint, language: String, airport: Bool) async throws -> [RidePlace]
    func route(for draft: TripDraft) async throws -> RouteSummary
    func reverse(_ point: GeoPoint, language: String) async throws -> RidePlace
    func pickupCandidates(_ point: GeoPoint) async throws -> [RidePlace]
}

@MainActor
final class MobileMapService: PassengerMapService {
    private struct SearchBody: Encodable {
        let query: String; let language: String; let near: PassengerPoint; let category: String?
    }
    private struct SearchResult: Decodable {
        struct Hit: Decodable {
            struct Address: Decodable { let full: String?; let street: String?; let district: String?; let city: String? }
            let label: String; let coordinate: PassengerPoint; let address: Address?
        }
        let graph_sha256: String; let hits: [Hit]
    }
    private struct RouteResult: Decodable {
        let geometry: [PassengerPoint]; let distance_m: Double; let driving_seconds: Double; let graph_sha256: String
    }
    private struct ReverseBody: Encodable { let coordinate: PassengerPoint; let language: String }
    private struct ReverseResult: Decodable { let coordinate: PassengerPoint; let label: String?; let graph_sha256: String; let address_verified: Bool }
    private struct PickupBody: Encodable { let coordinate: PassengerPoint }
    private struct PickupResult: Decodable {
        struct Candidate: Decodable {
            let evidence: String; let coordinate: PassengerPoint; let passenger_offset_m: Double
            let requires_local_confirmation: Bool
        }
        let graph_sha256: String; let candidates: [Candidate]
    }
    private let connection: PassengerConnection
    private let http: PassengerHTTP
    init(connection: PassengerConnection) {
        self.connection = connection
        http = PassengerHTTP(origin: connection.origin, code: connection.code, expires: connection.expires)
    }
    private func graph(_ sha: String) throws {
        guard sha == connection.release.manifest.graph_sha256 else { throw RideError.serviceUnavailable }
    }
    func search(_ query: String, nearby point: GeoPoint, language: String, airport: Bool) async throws -> [RidePlace] {
        guard point.isValid, !query.isEmpty, query.count <= 160 else { return [] }
        let result: SearchResult = try await http.post("/v1/mobile/search", SearchBody(query: query,
            language: language == "ar" ? "ar" : "en", near: .init(point), category: airport ? "airport" : nil))
        try graph(result.graph_sha256)
        var seen = Set<GeoPoint>()
        return Array(result.hits.prefix(100).compactMap { item -> RidePlace? in
            let point = item.coordinate.point
            let label = item.label.trimmingCharacters(in: .whitespacesAndNewlines)
            guard connection.release.contains(point), !label.isEmpty, label.count <= 512,
                  seen.insert(point).inserted else { return nil }
            let address = item.address
            let detail = address?.full ?? [address?.street, address?.district, address?.city].compactMap { $0 }.joined(separator: ", ")
            return RidePlace(name: label, detail: String(detail.prefix(1024)), point: point)
        }.prefix(30))
    }
    func route(for draft: TripDraft) async throws -> RouteSummary {
        let payload = try PassengerJourney(draft, release: connection.release)
        let result: RouteResult = try await http.post("/v1/mobile/route", payload)
        try graph(result.graph_sha256)
        let points = result.geometry.map(\.point)
        guard (2...50_000).contains(points.count), points.allSatisfy(\.isValid),
              result.distance_m.isFinite, result.distance_m > 0,
              result.driving_seconds.isFinite, result.driving_seconds > 0, result.driving_seconds <= 604800 else {
            throw RideError.invalidRoute
        }
        return .init(coordinates: points, distanceMeters: result.distance_m, durationSeconds: result.driving_seconds)
    }
    func reverse(_ point: GeoPoint, language: String) async throws -> RidePlace {
        guard connection.release.contains(point) else { throw RideError.invalidRoute }
        let value: ReverseResult = try await http.post("/v1/mobile/reverse",
            ReverseBody(coordinate: .init(point), language: language == "ar" ? "ar" : "en"))
        try graph(value.graph_sha256)
        guard value.coordinate == PassengerPoint(point) else { throw RideError.conflict }
        let coords = String(format: "%.5f, %.5f", point.latitude, point.longitude)
        let label = value.label?.trimmingCharacters(in: .whitespacesAndNewlines)
        let resolved = label.flatMap { $0.isEmpty || $0.count > 512 ? nil : $0 }
        return .init(name: resolved ?? coords, detail: resolved == nil ? "" : coords, point: point)
    }
    func pickupCandidates(_ point: GeoPoint) async throws -> [RidePlace] {
        guard connection.release.contains(point) else { throw RideError.invalidRoute }
        let value: PickupResult = try await http.post("/v1/mobile/pickup", PickupBody(coordinate: .init(point)))
        try graph(value.graph_sha256)
        // No automatic snapping or stopping-permission assertions.
        var seen = Set<GeoPoint>()
        return Array(value.candidates.prefix(100).filter {
            $0.requires_local_confirmation && $0.passenger_offset_m.isFinite && $0.passenger_offset_m >= 0
                && connection.release.contains($0.coordinate.point) && seen.insert($0.coordinate.point).inserted
        }.prefix(12).map {
            let coords = String(format: "%.5f, %.5f", $0.coordinate.lat, $0.coordinate.lon)
            return RidePlace(name: coords, point: $0.coordinate.point)
        })
    }
}
