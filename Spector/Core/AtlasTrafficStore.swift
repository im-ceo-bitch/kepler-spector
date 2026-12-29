import Foundation
import Observation
#if os(Linux)
import FoundationNetworking
#endif

#if DEBUG
/// Reserved for an explicit Maps preview. The passenger token, pins, road
/// selections and vehicle positions never enter this request.
struct AtlasTrafficPreview: Sendable {
    private let origin: PassengerOrigin
    var host: String { origin.url.absoluteString }

    init?(environment: [String: String] = ProcessInfo.processInfo.environment) {
        guard let value = environment["SPECTOR_TRAFFIC_ORIGIN"],
              let allowed = try? PassengerOrigin(value) else { return nil }
        origin = allowed
    }

    func request(for region: AtlasCatalog.Region) throws -> URLRequest {
        guard ["sa-riyadh-ruh", "uz-tashkent"].contains(region.id),
              let sha = region.graph_sha256, AtlasCatalog.digest(sha) else { throw AtlasRoutingError.unavailable }
        let url = origin.endpoint("/v1/maps/traffic/\(region.id)/\(sha).json")
        var wire = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 10)
        wire.httpMethod = "GET"
        wire.httpShouldHandleCookies = false
        wire.setValue("application/json", forHTTPHeaderField: "Accept")
        wire.setValue("no-store", forHTTPHeaderField: "Cache-Control")
        return wire
    }

    func fetch(_ region: AtlasCatalog.Region) async throws -> Data {
        let wire = try request(for: region)
        let settings = URLSessionConfiguration.ephemeral
        settings.urlCache = nil
        settings.httpCookieStorage = nil
        settings.urlCredentialStorage = nil
        settings.timeoutIntervalForResource = 15
        let session = URLSession(configuration: settings, delegate: PassengerNoRedirect(), delegateQueue: nil)
        defer { session.invalidateAndCancel() }
        let maximum = AtlasTrafficSnapshot.byteLimit
        func accept(_ response: URLResponse) throws {
            guard let http = response as? HTTPURLResponse, http.url == wire.url,
                  http.statusCode == 200, http.mimeType == "application/json",
                  http.expectedContentLength <= maximum else { throw AtlasRoutingError.testFailed }
        }
        #if os(Linux)
        let (data, response) = try await session.data(for: wire)
        try accept(response)
        guard data.count <= maximum else { throw AtlasRoutingError.testFailed }
        #else
        let (bytes, response) = try await session.bytes(for: wire)
        try accept(response)
        var data = Data()
        for try await byte in bytes {
            if data.count & 16383 == 0 { try Task.checkCancellation() }
            guard data.count < maximum else { throw AtlasRoutingError.testFailed }
            data.append(byte)
        }
        #endif
        return data
    }
}
#endif

/// In-memory subscription for a single graph. Expiry runs independently of
/// network timeouts. A cancelled request cannot revive a previous subscription.
@Observable @MainActor
final class AtlasTrafficStore {
    private(set) var revision = UUID()
    private(set) var regionID: String?
    private(set) var unavailable = false
    private(set) var withdrawn = false
    private var current: AtlasTrafficSnapshot?
    var snapshot: AtlasTrafficSnapshot? {
        guard let current, current.fresh(at: Date()) else { return nil }
        return current
    }
    @ObservationIgnored private var polling: Task<Void, Never>?
    @ObservationIgnored private var expiry: Task<Void, Never>?
    @ObservationIgnored private var generation = UUID()
    @ObservationIgnored private var latest: Date?
    @ObservationIgnored private var foreground = true
    func setForeground(_ active: Bool) {
        foreground = active
        if active { validateClock() }
    }
    deinit { polling?.cancel(); expiry?.cancel() }

    func stop() {
        generation = UUID()
        polling?.cancel()
        polling = nil
        expiry?.cancel()
        expiry = nil
        latest = nil
        regionID = nil
        unavailable = false
        let hadWithdrawal = withdrawn
        clearReport()
        if hadWithdrawal { revision = UUID() }
        withdrawn = false
    }

    private func clearReport() {
        if let current {
            withdrawn = !current.closures.isEmpty && regionID != nil
            self.current = nil
            revision = UUID()
        }
    }

    func validateClock() {
        if current != nil && snapshot == nil {
            unavailable = true
            clearReport()
        }
    }

    #if DEBUG
    func start(_ region: AtlasCatalog.Region, planner: AtlasRouting, client: AtlasTrafficPreview) {
        start(region, planner: planner) { try await client.fetch(region) }
    }

    func start(_ region: AtlasCatalog.Region, planner: AtlasRouting,
               load: @Sendable @escaping () async throws -> Data) {
        stop()
        guard !region.overview else { return }
        regionID = region.id
        let request = generation
        polling = Task { [weak self] in
            while !Task.isCancelled {
                guard self?.foreground == true else {
                    try? await Task.sleep(nanoseconds: 2_000_000_000)
                    continue
                }
                var next: TimeInterval = 45
                do {
                    let payload = try await load()
                    try Task.checkCancellation()
                    let report = try await planner.checkedTraffic(payload, region: region)
                    try Task.checkCancellation()
                    guard let self, self.generation == request else { return }
                    try self.install(report)
                    next = max(15, min(60, report.expiresAt.timeIntervalSinceNow * 0.65))
                } catch {
                    guard let self, self.generation == request, !Task.isCancelled else { return }
                    self.unavailable = true
                    self.validateClock()
                }
                try? await Task.sleep(nanoseconds: UInt64(next * 1_000_000_000))
            }
        }
    }

    private func install(_ value: AtlasTrafficSnapshot) throws {
        guard value.regionID == regionID, value.fresh(at: Date()),
              latest.map({ value.asOf >= $0 }) ?? true else { throw AtlasRoutingError.testFailed }
        // Redelivery must never extend the validity of an old observation.
        if latest == value.asOf {
            guard snapshot != nil else { throw AtlasRoutingError.testFailed }
            unavailable = false
            return
        }
        latest = value.asOf
        unavailable = false
        withdrawn = false
        current = value
        revision = UUID()
        expiry?.cancel()
        let token = revision
        let interval = max(0, min(120, value.expiresAt.timeIntervalSinceNow))
        expiry = Task { [weak self] in
            try? await Task.sleep(nanoseconds: UInt64(interval * 1_000_000_000))
            guard !Task.isCancelled, let self, token == self.revision else { return }
            self.unavailable = true
            self.clearReport()
        }
    }
    #endif
}
