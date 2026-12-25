import Foundation
import Security
import CryptoKit

struct PassengerPoint: Codable, Hashable, Sendable {
    let lat: Double
    let lon: Double
    init(_ point: GeoPoint) { lat = point.latitude; lon = point.longitude }
    var point: GeoPoint { .init(latitude: lat, longitude: lon) }
}
struct PassengerJourney: Encodable, Sendable {
    let pickup: PassengerPoint
    let dropoff: PassengerPoint
    init(_ draft: TripDraft, release: SpectorMapRelease) throws {
        guard draft.isValid, draft.stops.isEmpty, let destination = draft.destination,
              release.contains(draft.pickup.point), release.contains(destination.point) else { throw RideError.invalidRoute }
        pickup = .init(draft.pickup.point); dropoff = .init(destination.point)
    }
}

extension FareClass {
    init?(serverClass: String) {
        switch serverClass {
        case "economy": self = .standard
        case "comfort": self = .comfort
        case "business": self = .business
        case "xl": self = .xl
        default: return nil // Premium is not Electric.
        }
    }
}

struct PassengerSession: Decodable, Sendable {
    struct Map: Decodable, Sendable {
        let version: String
        let graph_sha256: String
        let gazetteer_sha256: String
    }
    let mode: String
    let api_version: Int
    let session_id: UUID
    let expires_at_ms: Int64
    let service_classes: [String]
    let driver_simulation_enabled: Bool
    let map: Map?
    var expires: Date { Date(timeIntervalSince1970: Double(expires_at_ms)/1000) }
    var fares: [FareClass] { FareClass.allCases.filter { fare in service_classes.contains { FareClass(serverClass: $0) == fare } } }
    func validate(release: SpectorMapRelease) throws {
        guard mode == "sandbox", api_version == 1, expires > Date(), !fares.isEmpty,
              let map, map.version == release.version,
              map.graph_sha256 == release.manifest.graph_sha256,
              map.gazetteer_sha256 == release.manifest.gazetteer_sha256 else { throw RideError.serviceUnavailable }
    }
}

struct PassengerConnection: Codable, Sendable {
    let origin: PassengerOrigin
    let code: String
    let sessionID: UUID
    let expires: Date
    let fares: [FareClass]
    let driverSimulationEnabled: Bool
    let release: SpectorMapRelease
    // Stable for credential rotation, isolated across HTTPS origins and sessions.
    var localScope: String {
        SHA256.hash(data: Data((origin.url.absoluteString + "|" + sessionID.uuidString).utf8))
            .map { String(format: "%02x", $0) }.joined()
    }
    static func validCode(_ value: String) -> Bool { SpectorMapRelease.fingerprint(value) }
    func validate() throws {
        guard try PassengerOrigin(origin.url.absoluteString) == origin,
              Self.validCode(code), !fares.isEmpty, !fares.contains(.electric) else { throw RideError.serviceUnavailable }
        try release.validate(origin: origin)
        // Do not reject an expired cached pairing here: keep connected mode so
        // an expired credential never silently downgrades to local demo.
    }
    static func pair(origin: PassengerOrigin, code: String) async throws -> Self {
        let secret = code.trimmingCharacters(in: .whitespacesAndNewlines)
        guard validCode(secret) else { throw RideError.unauthorized }
        let client = PassengerHTTP(origin: origin, code: secret)
        let session: PassengerSession = try await client.get("/v1/mobile/session")
        let release = try await SpectorMapRelease.discover(origin: origin)
        try session.validate(release: release)
        return .init(origin: origin, code: secret, sessionID: session.session_id,
                     expires: session.expires, fares: session.fares, driverSimulationEnabled: session.driver_simulation_enabled, release: release)
    }
}

/// The token stays in a single device-only Keychain item. No UserDefaults,
/// iCloud backup, logging, API URL query or map renderer credential forwarding.
enum PassengerKeychain {
    private static var query: [String: Any] {
        [kSecClass as String: kSecClassGenericPassword,
         kSecAttrService as String: "app.spector.passenger.connection.v1",
         kSecAttrAccount as String: "passenger-session"]
    }
    static func read() throws -> PassengerConnection? {
        var request = query
        request[kSecReturnData as String] = true
        request[kSecMatchLimit as String] = kSecMatchLimitOne
        var result: CFTypeRef?
        let status = SecItemCopyMatching(request as CFDictionary, &result)
        if status == errSecItemNotFound { return nil }
        guard status == errSecSuccess, let data = result as? Data else { throw RideError.serviceUnavailable }
        let connection = try JSONDecoder().decode(PassengerConnection.self, from: data)
        try connection.validate()
        return connection
    }
    static func save(_ connection: PassengerConnection) throws {
        try connection.validate()
        let data = try JSONEncoder().encode(connection)
        let update: [String: Any] = [kSecValueData as String: data,
                                     kSecAttrAccessible as String: kSecAttrAccessibleWhenUnlockedThisDeviceOnly]
        let status = SecItemUpdate(query as CFDictionary, update as CFDictionary)
        if status == errSecItemNotFound {
            guard SecItemAdd(query.merging(update) { _, new in new } as CFDictionary, nil) == errSecSuccess else {
                throw RideError.serviceUnavailable
            }
        } else if status != errSecSuccess { throw RideError.serviceUnavailable }
    }
    static func clear() throws {
        let result = SecItemDelete(query as CFDictionary)
        guard result == errSecSuccess || result == errSecItemNotFound else { throw RideError.serviceUnavailable }
    }
}

final class PassengerHTTP: @unchecked Sendable {
    private let origin: PassengerOrigin
    private let code: String
    private let expires: Date?
    private let session: URLSession
    init(origin: PassengerOrigin, code: String, expires: Date? = nil) {
        self.origin = origin; self.code = code; self.expires = expires
        let config = URLSessionConfiguration.ephemeral
        config.urlCache = nil; config.httpCookieStorage = nil; config.httpShouldSetCookies = false
        config.timeoutIntervalForRequest = 20; config.timeoutIntervalForResource = 35
        session = URLSession(configuration: config, delegate: PassengerNoRedirect(), delegateQueue: nil)
    }
    deinit { session.invalidateAndCancel() }
    func get<T: Decodable>(_ path: String) async throws -> T { try await send(path, body: nil) }
    func post<T: Decodable, B: Encodable>(_ path: String, _ value: B) async throws -> T {
        try await send(path, body: JSONEncoder().encode(value))
    }
    private func send<T: Decodable>(_ path: String, body: Data?) async throws -> T {
        guard expires.map({ $0 > Date() }) != false else { throw RideError.unauthorized }
        guard path.hasPrefix("/v1/mobile/"), !path.contains(".."), !path.contains("?") else { throw RideError.serviceUnavailable }
        var request = URLRequest(url: origin.endpoint(path), cachePolicy: .reloadIgnoringLocalCacheData)
        request.httpMethod = body == nil ? "GET" : "POST"; request.httpBody = body
        request.setValue("Bearer " + code, forHTTPHeaderField: "Authorization")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        if body != nil { request.setValue("application/json", forHTTPHeaderField: "Content-Type") }
        let (data, reply) = try await session.data(for: request)
        guard let http = reply as? HTTPURLResponse else { throw RideError.serviceUnavailable }
        switch http.statusCode {
        case 200...299: break
        case 401, 403: throw RideError.unauthorized
        case 404: throw RideError.noRide
        case 409: throw RideError.conflict
        case 400, 422: throw RideError.invalidRoute
        default: throw RideError.serviceUnavailable
        }
        guard data.count <= 8_000_000 else { throw RideError.serviceUnavailable }
        return try JSONDecoder().decode(T.self, from: data)
    }
}
