import Foundation

/// Foreground-only local diagnostic data, isolated from passenger models.
/// Each entry has a monotonically increasing sequence and receive time.
/// The OS location timestamp stays separate from the local capture clock.
struct FieldJournal: Sendable {
    enum Issue: Error { case consent, state, invalid, expired, storage }
    enum Mode: String, Sendable { case recording, paused, ended }
    enum Event: String, Codable, Sendable {
        case start, sample, unavailable, outside, pause, resume, inactive, revoked, limit, stop
    }
    struct Observation: Codable, Sendable {
        let point: GeoPoint
        let sourceUTC: Date
        let reducedPrecision: Bool
        let simulated, accessory: Bool?
        let horizontal_m, vertical_m, altitude_m, course_deg, courseAccuracy_deg, speed_mps, speedAccuracy_mps: Double?
        let stale: Bool
        init(point: GeoPoint, sourceUTC: Date, received: Date, reducedPrecision: Bool, simulated: Bool?,
             accessory: Bool?, horizontal: Double, vertical: Double, altitude: Double, course: Double,
             courseAccuracy: Double, speed: Double, speedAccuracy: Double) {
            func valid(_ n: Double) -> Double? { n.isFinite && n >= 0 ? n : nil }
            self.point = point
            self.sourceUTC = sourceUTC
            self.reducedPrecision = reducedPrecision
            self.simulated = simulated
            self.accessory = accessory
            horizontal_m = valid(horizontal)
            vertical_m = valid(vertical)
            altitude_m = vertical_m != nil && altitude.isFinite ? altitude : nil
            course_deg = (0..<360).contains(course) ? course : nil
            courseAccuracy_deg = course_deg == nil ? nil : valid(courseAccuracy)
            speed_mps = valid(speed)
            speedAccuracy_mps = speed_mps == nil ? nil : valid(speedAccuracy)
            stale = !(0...10).contains(received.timeIntervalSince(sourceUTC))
        }
    }
    struct Header: Codable, Sendable {
        let schema: Int
        let session: UUID
        let started: Date
        let region, graph, map, build, language, source: String
        let localConsent: Bool
        let lifetimeHours: Int
        func isCurrent(at date: Date) -> Bool {
            (0..<(24 * 3600.0)).contains(date.timeIntervalSince(started))
        }
    }
    struct Record: Codable, Sendable {
        let id: UUID
        let sequence: Int
        let receivedUTC: Date
        let elapsedMS: Int
        let event: Event
        let observation: Observation?
    }
    static let maximumEntries = 4096
    static let maximumMS = 3_600_000
    let header: Header
    private(set) var mode: Mode = .recording
    private(set) var count = 0
    private(set) var samples = 0
    private(set) var elapsedMS = 0
    private var lastObservation: Date?
    private var acceptAfter: Date

    init(consent: Bool, region: AtlasCatalog.Region, at date: Date, build: String, language: String) throws {
        guard consent else { throw Issue.consent }
        guard !region.overview, let graph = region.graph_sha256 else { throw Issue.invalid }
        header = Header(schema: 1, session: UUID(), started: date, region: region.id, graph: graph,
                        map: region.archive_sha256, build: build, language: language, source: "ios-corelocation-foreground",
                        localConsent: true, lifetimeHours: 24)
        acceptAfter = date
    }

    mutating func append(_ event: Event, received: Date, ms: Int, observation: Observation? = nil) throws -> Record {
        guard count < Self.maximumEntries, mode != .ended, ms >= elapsedMS,
              (event == .start) == (count == 0), (event == .sample) == (observation != nil) else { throw Issue.state }
        guard header.isCurrent(at: received) else { throw Issue.expired }
        if let observation {
            guard observation.point.isValid, observation.sourceUTC >= acceptAfter,
                  observation.sourceUTC <= received, lastObservation.map({ $0 < observation.sourceUTC }) ?? true
            else { throw Issue.invalid }
        }
        var actual = event
        if ms >= Self.maximumMS || count == Self.maximumEntries - 1 { actual = .limit }
        switch actual {
        case .sample, .outside, .unavailable, .start:
            guard mode == .recording else { throw Issue.state }
        case .pause, .inactive:
            guard mode == .recording else { throw Issue.state }
            mode = .paused
        case .resume:
            guard mode == .paused else { throw Issue.state }
            mode = .recording
            acceptAfter = received
        case .revoked, .limit, .stop:
            mode = .ended
        }
        if actual == .sample { lastObservation = observation?.sourceUTC; samples += 1 }
        elapsedMS = ms
        defer { count += 1 }
        return Record(id: UUID(), sequence: count, receivedUTC: received, elapsedMS: ms,
                      event: actual, observation: actual == .sample ? observation : nil)
    }
}
