import Foundation
#if os(Linux)
import FoundationNetworking
#endif

/// Public readiness checks. No passenger or operator credentials.
struct BackendHealthClient: Sendable {
    struct Result: Sendable {
        let liveStatus: Int
        let readyStatus: Int
        let isReady: Bool

        // Preserve HTTP statuses for diagnostics. A 200 maintenance page or a
        // negative health flag must never make the connection look ready.
        init(live: (Int, Data), ready: (Int, Data)) {
            liveStatus = live.0
            readyStatus = ready.0
            struct Flags: Decodable { let live: Bool?; let ready: Bool? }
            func flags(_ response: (Int, Data)) -> Flags? {
                guard response.0 == 200, response.1.count <= 262_144 else { return nil }
                return try? JSONDecoder().decode(Flags.self, from: response.1)
            }
            isReady = flags(live)?.live == true && flags(ready)?.ready == true
        }
    }

    private static func makeSession() -> URLSession {
        let config = URLSessionConfiguration.ephemeral
        config.urlCache = nil
        config.urlCredentialStorage = nil
        config.httpCookieStorage = nil
        config.httpShouldSetCookies = false
        config.timeoutIntervalForRequest = 8
        config.timeoutIntervalForResource = 15
        return URLSession(configuration: config, delegate: PassengerNoRedirect(), delegateQueue: nil)
    }

    #if os(Linux)
    // Like map discovery, keep the host test process's curl multi-handle alive.
    private static let hostSession = makeSession()
    #endif

    func check(baseURL: URL) async throws -> Result {
        let origin = try PassengerOrigin(baseURL.absoluteString)
        #if os(Linux)
        let session = Self.hostSession
        #else
        let session = Self.makeSession()
        defer { session.finishTasksAndInvalidate() }
        #endif
        @Sendable func get(_ path: String) async throws -> (Int, Data) {
            let url = origin.endpoint(path)
            var req = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 8)
            req.httpMethod = "GET"
            req.setValue("application/json", forHTTPHeaderField: "Accept")
            let (data, response) = try await session.data(for: req)
            guard let http = response as? HTTPURLResponse else { throw RideError.serviceUnavailable }
            return (http.statusCode, data)
        }
        async let live = get("health/live")
        async let ready = get("health/ready")
        return try await Result(live: live, ready: ready)
    }
}
