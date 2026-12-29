import Foundation
#if os(Linux)
import FoundationNetworking
#else
import Security
import CryptoKit
#endif

enum PassengerDigest {
    static func hex(_ data: Data) -> String {
        #if os(Linux)
        // Only the host-side sandbox check links system OpenSSL.
        var bytes = [UInt8](repeating: 0, count: Int(SHA256_DIGEST_LENGTH))
        _ = data.withUnsafeBytes { buffer in
            SHA256(buffer.bindMemory(to: UInt8.self).baseAddress, data.count, &bytes)
        }
        #else
        let bytes = SHA256.hash(data: data)
        #endif
        return bytes.map { String(format: "%02x", $0) }.joined()
    }
}

struct PassengerPoint: Codable, Hashable, Sendable {
    let lat: Double
    let lon: Double
    init(_ point: GeoPoint) { lat = point.latitude; lon = point.longitude }
    var point: GeoPoint { .init(latitude: lat, longitude: lon) }
}
struct PassengerPickupQuery: Encodable, Sendable {
    let coordinate: PassengerPoint
    let site_id: String?
}

struct PassengerJourney: Encodable, Sendable {
    let pickup: PassengerPoint
    let dropoff: PassengerPoint
    let pickup_stop: DirectedStop.Wire?
    let dropoff_stop: DirectedStop.Wire?

    init(_ draft: TripDraft, release: SpectorMapRelease, directed: Bool = false, accessHash: String? = nil) throws {
        guard draft.isValid, draft.stops.isEmpty, let destination = draft.destination,
              release.contains(draft.pickup.point), release.contains(destination.point) else { throw RideError.invalidRoute }
        pickup = .init(draft.pickup.point); dropoff = .init(destination.point)
        if directed {
            guard let a = draft.pickup.directedStop, let b = destination.directedStop,
                  a.selection_id != b.selection_id, a.access_sha256 == b.access_sha256,
                  accessHash == nil || a.access_sha256 == accessHash else { throw RideError.invalidRoute }
            try a.validated(pickup: true, point: pickup.point, release: release)
            try b.validated(pickup: false, point: dropoff.point, release: release)
            pickup_stop = a.wire
            dropoff_stop = b.wire
        } else {
            guard draft.pickup.directedStop == nil, destination.directedStop == nil else { throw RideError.conflict }
            pickup_stop = nil
            dropoff_stop = nil
        }
    }
}

extension FareClass {
    init?(serverClass: String) {
        switch serverClass {
        case "economy": self = .standard
        case "comfort": self = .comfort
        case "business": self = .business
        case "xl": self = .xl
        case "premium": self = .premium
        default: return nil // Premium is not Electric.
        }
    }
}

struct PassengerSession: Decodable, Sendable {
    struct Map: Decodable, Sendable {
        let version: String
        let graph_sha256: String
        let gazetteer_sha256: String
        var access_sha256: String? = nil
    }
    let mode: String
    let api_version: Int
    let session_id: UUID
    let expires_at_ms: Int64
    let service_classes: [String]
    let driver_simulation_enabled: Bool
    let context_enabled: Bool?
    let sandbox_enabled: Bool?
    let map: Map?
    var maps06: String? = nil
    var expires: Date { Date(timeIntervalSince1970: Double(expires_at_ms)/1000) }
    var fares: [FareClass] { FareClass.allCases.filter { fare in service_classes.contains { FareClass(serverClass: $0) == fare } } }
    func validate(release: SpectorMapRelease) throws {
        guard expires > Date() else { throw RideError.unauthorized }
        // Reject the whole offer set if filtering would silently change it.
        // Premium remains decodable for previously accepted rides only.
        guard mode == "sandbox", api_version == 1, maps06 == nil || maps06 == PassengerConnection.directedVersion,
              session_id.uuidString != "00000000-0000-0000-0000-000000000000",
              (1...4).contains(service_classes.count), fares.count == service_classes.count,
              !fares.contains(.premium), sandbox_enabled != true || driver_simulation_enabled,
              let map, map.version == release.version,
              map.graph_sha256 == release.manifest.graph_sha256,
              map.access_sha256.map(SpectorMapRelease.fingerprint) ?? true,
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
    static let directedVersion = "directed-passenger-v1"
    var maps06: String? = nil
    // Optional for older saved pairings. Rebound on session recovery.
    var accessHash: String? = nil
    var maps06Enabled: Bool { maps06 == Self.directedVersion }
    // Stable for credential rotation, isolated across HTTPS origins and sessions.
    var localScope: String {
        PassengerDigest.hex(Data((origin.url.absoluteString + "|" + sessionID.uuidString).utf8))
    }
    static func validCode(_ value: String) -> Bool { SpectorMapRelease.fingerprint(value) }
    func validate() throws {
        guard try PassengerOrigin(origin.url.absoluteString) == origin,
              Self.validCode(code), accessHash.map(SpectorMapRelease.fingerprint) ?? true,
              maps06 == nil || maps06Enabled, !fares.isEmpty, !fares.contains(.electric) else { throw RideError.serviceUnavailable }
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
                     expires: session.expires, fares: session.fares, driverSimulationEnabled: session.driver_simulation_enabled, release: release, maps06: session.maps06,
                     accessHash: session.map?.access_sha256)
    }
}

#if !os(Linux)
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

#endif

final class PassengerHTTP: @unchecked Sendable {
    private let origin: PassengerOrigin
    private let code: String
    private let expires: Date?
    private let session: URLSession
    init(origin: PassengerOrigin, code: String, expires: Date? = nil) {
        self.origin = origin; self.code = code; self.expires = expires
        #if os(Linux)
        session = Self.hostSession
        #else
        session = Self.newSession()
        #endif
    }
    #if os(Linux)
    // One test identity per executable. Keep the Linux curl multi-handle
    // alive for the process, separate from all public map requests.
    private static let hostSession = newSession()
    #else
    deinit { session.invalidateAndCancel() }
    #endif
    private static func newSession() -> URLSession {
        let config = URLSessionConfiguration.ephemeral
        config.urlCredentialStorage = nil
        config.urlCache = nil; config.httpCookieStorage = nil; config.httpShouldSetCookies = false
        config.timeoutIntervalForRequest = 20; config.timeoutIntervalForResource = 35
        return URLSession(configuration: config, delegate: PassengerNoRedirect(), delegateQueue: nil)
    }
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
        try Self.validateResponse(status: http.statusCode, path: path, data: data)
        return try JSONDecoder().decode(T.self, from: data)
    }

    static func validateResponse(status: Int, path: String, data: Data) throws {
        switch status {
        case 200...299:
            guard data.count <= 8_000_000 else { throw RideError.serviceUnavailable }
        case 401: throw RideError.unauthorized
        // A disabled operation, tariff policy or HTTPS gateway may deny
        // access. None establishes that the passenger's pairing has expired.
        case 403: throw RideError.serviceUnavailable
        case 404:
            let parts = path.split(separator: "/")
            guard parts.count >= 4, parts.prefix(3) == ["v1", "mobile", "bookings"],
                  UUID(uuidString: String(parts[3])) != nil else { throw RideError.serviceUnavailable }
            throw RideError.noRide
        case 409:
            if path == "/v1/mobile/bookings", data.count <= 16_384,
               let body = try? JSONDecoder().decode([String: String].self, from: data),
               body["code"] == "fare_expired" { throw RideError.expiredQuote }
            throw RideError.conflict
        case 400, 422: throw RideError.invalidRoute
        default: throw RideError.serviceUnavailable
        }
    }
}
