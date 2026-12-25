@preconcurrency import Foundation

struct RideAssignment: Codable, Hashable, Sendable {
    let driverName: String
    let vehicle: String
    let plate: String
}

/// Only the operator may supply a location. Never infer where a driver is by
/// interpolating along a route or by advancing the passenger's countdown.
struct RideTelemetry: Codable, Hashable, Sendable {
    let recordedAt: Date
    let point: GeoPoint?
    let estimatedArrival: Date?
    var validUntil: Date { recordedAt.addingTimeInterval(90) }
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

    func accepts(_ other: Ride) -> Bool {
        guard other.id == id, request == other.request else { return false }
        guard (serverRevision == nil) == (other.serverRevision == nil) else { return false }
        if let old = serverRevision, let next = other.serverRevision {
            // The server may release a vehicle back to Requested, and may abort.
            // Equal revisions may update telemetry, but never lifecycle state.
            guard next >= old, !phase.isTerminal || phase == other.phase,
                  next > old || phase == other.phase else { return false }
        } else if !phase.permits(other.phase) { return false }
        if other.phase == phase, let last = telemetry, let next = other.telemetry {
            return next.recordedAt >= last.recordedAt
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
