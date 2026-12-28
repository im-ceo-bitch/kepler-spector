@preconcurrency import Foundation

struct RideAssignment: Codable, Hashable, Sendable {
    let driverName: String
    let vehicle: String
    let plate: String
}

/// Only the operator supplies a location. Display frames between two measured
/// positions are transient and can never become a fix, a quote or an ETA.
struct RideTelemetry: Codable, Hashable, Sendable {
    let recordedAt: Date
    let point: GeoPoint?
    let estimatedArrival: Date?
    static let maximumAge: TimeInterval = 30
    /// A server fix can receive a revised ETA but its position at a given
    /// timestamp is immutable within the same assignment revision.
    func follows(_ previous: Self) -> Bool {
        recordedAt > previous.recordedAt || (recordedAt == previous.recordedAt && point == previous.point)
    }
    var validUntil: Date { recordedAt.addingTimeInterval(Self.maximumAge) }
    func freshPoint(at now: Date) -> GeoPoint? {
        guard recordedAt <= now, now < validUntil, let point, point.isValid else { return nil }
        return point
    }
}

extension RidePhase {
    var canCancel: Bool { self == .searching || self == .assigned || self == .arrived }
    var step: Int {
        switch self {
        case .searching: return 1
        case .assigned: return 2
        case .arrived: return 3
        case .inProgress: return 4
        case .completed: return 5
        case .cancelled: return 0
        }
    }

    func permits(_ next: RidePhase) -> Bool {
        if next == self { return true }
        guard !isTerminal else { return false }
        // A provider can skip intermediate observations or close an order.
        return next == .cancelled || next.step > step
    }
}

extension Ride {
    func estimatedArrival(demo: Bool, duration: TimeInterval?) -> Date? {
        guard phase == .assigned || phase == .inProgress else { return nil }
        if let telemetry, telemetry.recordedAt >= (phaseChangedAt ?? createdAt),
           let estimate = telemetry.estimatedArrival, estimate >= telemetry.recordedAt,
           estimate.timeIntervalSince(telemetry.recordedAt) <= 86400 { return estimate }
        guard demo, let start = phaseChangedAt else { return nil }
        let seconds = phase == .assigned ? Double(request.quote.pickupMinutes) * 60 : duration
        guard let seconds, seconds.isFinite, seconds > 0, seconds <= 86400 else { return nil }
        return start.addingTimeInterval(seconds)
    }

    /// A fresh position and a matching leg are required. An explicit negative
    /// decision overrides a previous forecast on the telemetry snapshot.
    func remoteArrival(decision: PassengerETA?, at now: Date) -> Date? {
        guard serverRevision != nil, let telemetry, telemetry.freshPoint(at: now) != nil,
              let value = estimatedArrival(demo: false, duration: nil), value > now else { return nil }
        // The separate ETA response has no fix identifier. It can withdraw
        // an estimate but cannot replace one or fill in a missing timestamp.
        if let decision, decision.liveArrival(for: self, at: now) == nil { return nil }
        return value
    }

    func accepts(_ other: Ride) -> Bool {
        guard other.id == id, request == other.request else { return false }
        guard (serverRevision == nil) == (other.serverRevision == nil) else { return false }
        if let old = RideCheckpoint(self), let next = RideCheckpoint(other) {
            guard old.permits(next) else { return false }
            // A different vehicle can have an earlier last fix. Compare
            // positions only within a single confirmed lifecycle revision.
            if next.revision != old.revision { return true }
        } else if !phase.permits(other.phase) { return false }
        if other.phase == phase, let last = telemetry, let next = other.telemetry {
            return serverRevision == nil ? next.recordedAt >= last.recordedAt : next.follows(last)
        }
        return true
    }
}

enum RideLink {
    static func id(from url: URL) -> UUID? {
        guard let parts = URLComponents(url: url, resolvingAgainstBaseURL: false),
              parts.scheme?.lowercased() == "spector", parts.host?.lowercased() == "ride",
              parts.user == nil, parts.password == nil, parts.port == nil,
              parts.query == nil, parts.fragment == nil, parts.path.first == "/",
              parts.path.count == 37 else { return nil }
        return UUID(uuidString: String(parts.path.dropFirst()))
    }
}

protocol RestoringRideService: RideService {
    func recoverActiveRide() async throws -> Ride?
    func hasPendingSubmission() async throws -> Bool
}

extension RestoringRideService {
    func hasPendingSubmission() async throws -> Bool { false }
}

/// Used exclusively inside DemoRideService's actor. No account information,
/// avatar or payment credentials. Never back up a transient ride.
struct ActiveRideArchive: Sendable {
    let file: URL
    static let lifetime: TimeInterval = 8 * 3600
    #if os(iOS)
    static var application: Self {
        let directory = URL.applicationSupportDirectory.appending(path: "SpectorTrip", directoryHint: .isDirectory)
        return .init(file: directory.appending(path: "current.json"))
    }
    #endif
    func save(_ ride: Ride) throws {
        if ride.phase.isTerminal { try clear(); return }
        var directory = file.deletingLastPathComponent()
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        #if !os(iOS)
        try JSONEncoder().encode(ride).write(to: file, options: .atomic)
        #else
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        try directory.setResourceValues(values)
        try JSONEncoder().encode(ride).write(to: file, options: [.atomic, .completeFileProtection])
        #endif
    }
    func restore(now: Date = Date()) throws -> Ride? {
        guard FileManager.default.fileExists(atPath: file.path) else { return nil }
        let data = try Data(contentsOf: file)
        guard let ride = try? JSONDecoder().decode(Ride.self, from: data),
              !ride.phase.isTerminal, ride.request.draft.isValid,
              ride.createdAt <= now, now.timeIntervalSince(ride.createdAt) < Self.lifetime else {
            try clear()
            return nil
        }
        return ride
    }
    func clear() throws {
        if FileManager.default.fileExists(atPath: file.path) { try FileManager.default.removeItem(at: file) }
    }
}
