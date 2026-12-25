import Foundation

/// Contract implemented in Rust Core Architecture block 01. No integration
/// token is stored or embedded in this mobile client. The protected journal
/// endpoints are deliberately not exposed to passengers.
struct BackendHealthClient: Sendable {
    struct Result: Sendable {
        let liveStatus: Int
        let readyStatus: Int
        var isReady: Bool { (200...299).contains(liveStatus) && (200...299).contains(readyStatus) }
    }

    func check(baseURL: URL) async throws -> Result {
        let origin = try PassengerOrigin(baseURL.absoluteString)
        let config = URLSessionConfiguration.ephemeral
        config.urlCache = nil
        config.httpCookieStorage = nil
        config.httpShouldSetCookies = false
        config.timeoutIntervalForRequest = 8
        config.timeoutIntervalForResource = 15
        let session = URLSession(configuration: config, delegate: PassengerNoRedirect(), delegateQueue: nil)
        defer { session.finishTasksAndInvalidate() }
        @Sendable func get(_ path: String) async throws -> Int {
            let url = origin.endpoint(path)
            var req = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 8)
            req.httpMethod = "GET"
            let (_, response) = try await session.data(for: req)
            guard let http = response as? HTTPURLResponse else { throw RideError.serviceUnavailable }
            return http.statusCode
        }
        async let live = get("health/live")
        async let ready = get("health/ready")
        return try await Result(liveStatus: live, readyStatus: ready)
    }
}
