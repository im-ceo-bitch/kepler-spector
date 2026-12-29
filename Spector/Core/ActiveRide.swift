@preconcurrency import Foundation

struct RideAssignment: Codable, Hashable, Sendable {
    let driverName: String
    let vehicle: String
    let plate: String
}

/// One stop is relevant at a time. A recovered booking may have coordinates
/// alone. A street name, a formatted detail or the user's language can never
/// supply a road side. Recheck the reviewed pair against this map release.
struct RideStopCue: Equatable, Sendable {
    let pickup: Bool
    let place: RidePlace
    let sideKey: String?
    let landmarkKey: String?
    let mappedWalk: Double?

    init?(_ ride: Ride, freshness: RideStatusFreshness, release: SpectorMapRelease?) {
        guard !ride.phase.isTerminal, freshness != .stale else { return nil }
        let draft = ride.request.draft
        let boarding = ride.phase != .inProgress
        guard let stop = boarding ? draft.pickup : draft.destination, stop.point.isValid else { return nil }
        pickup = boarding
        place = stop
        guard freshness == .current, ride.serverRevision != nil,
              let release, let plan = ride.request.quote.planID, SpectorMapRelease.fingerprint(plan),
              (try? PassengerJourney(draft, release: release, directed: true)) != nil,
              draft.places.allSatisfy({ place in
                  guard let direction = place.directedStop, let info = place.pickupInfo else { return false }
                  return info.selectedPolicy == info.policy_status
                      && PickupOptions.Policy(rawValue: info.policy_status)?.permitsSelection == true
                      && info.requires_local_confirmation && !info.fallback_required
                      && !info.stopping_permission_verified && !info.curb_side_verified && !info.pedestrian_access_verified
                      && direction.matches(place, info: info, query: direction.request,
                                           gazetteer: release.manifest.gazetteer_sha256, graph: release.manifest.graph_sha256)
              }),
              let direction = stop.directedStop, let info = stop.pickupInfo else {
            sideKey = nil
            landmarkKey = nil
            mappedWalk = nil
            return
        }
        sideKey = direction.sideKey
        switch info.evidence {
        case "mapped_taxi_stand": landmarkKey = "mobile.stand"
        case "nearby_mapped_entrance":
            landmarkKey = info.entry_kind == "main_entrance" ? "pin.nearMain" : "pin.nearEntrance"
        default: landmarkKey = nil
        }
        // Only the mapped segment has a measured length. It isn't a
        // walking route from the passenger's current position to the car.
        if info.walking.status == "mapped_path", let metres = info.walking.distance_m,
           metres.isFinite && metres >= 0.5 {
            mappedWalk = metres
        } else {
            mappedWalk = nil
        }
    }
}

/// Opening confirmation requests a status read. A poll already in flight
/// can satisfy that read, but the old snapshot alone cannot authorize a tap.
enum RideCancellationReview: Equatable {
    case verify, changed, unavailable, ready

    init(intent: RideCancellationIntent, ride: Ride?, freshness: RideStatusFreshness,
         confirmedAt: Date?, openedAt: Date) {
        guard let ride, ride.id == intent.id, ride.phase.canCancel else { self = .unavailable; return }
        guard ride.serverRevision == intent.revision else { self = .changed; return }
        if ride.serverRevision != nil {
            guard freshness == .current, let confirmedAt, confirmedAt >= openedAt else {
                self = .verify
                return
            }
        } else if freshness != .local {
            self = .unavailable
            return
        }
        self = .ready
    }
}

extension Ride {
    /// Times describe lifecycle events, never elapsed chargeable waiting,
    /// a calculated journey duration or the time of a successful poll.
    func statusEvent(at now: Date) -> (titleKey: String, date: Date)? {
        let key: String
        switch phase {
        case .searching: key = "active.requestTime"
        case .arrived: key = "active.arrivalUpdate"
        case .completed, .cancelled: key = "active.closedTime"
        case .assigned, .inProgress: return nil
        }
        guard let value = phase == .searching ? createdAt : phaseChangedAt,
              createdAt.timeIntervalSince1970 > 0, value >= createdAt, value <= now else { return nil }
        return (key, value)
    }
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

/// One forecast, tied to one vehicle observation. Never use the quoted
/// pickup promise, a route duration or the other passenger leg as a fallback.
struct PassengerArrival: Equatable, Sendable {
    struct Scope: Equatable, Sendable {
        let trip: UUID
        let revision: Int
        let phase: RidePhase
        let plan: String?

        init?(_ ride: Ride) {
            guard let revision = ride.serverRevision,
                  ride.phase == .assigned || ride.phase == .inProgress else { return nil }
            trip = ride.id
            self.revision = revision
            phase = ride.phase
            plan = ride.request.quote.planID
        }
    }

    let scope: Scope
    let recorded: Date
    let estimate: Date
    let deadline: Date
    let basisKey: String?

    init?(ride: Ride, leg: PassengerLeg?, decision: PassengerETA?, at now: Date,
          contains: (GeoPoint) -> Bool) {
        guard let scope = Scope(ride) else { return nil }
        self.scope = scope
        let basis: String?
        if scope.plan != nil {
            // The service has already checked the graph and position cursor.
            guard let leg, leg.matches(ride), contains(leg.frame.point),
                  leg.frame.recordedAt >= (ride.phaseChangedAt ?? ride.createdAt),
                  let eta = leg.frame.arrival(at: now),
                  let until = leg.frame.arrivalDeadline else { return nil }
            recorded = leg.frame.recordedAt
            estimate = eta
            deadline = min(eta, until, leg.frame.validUntil)
            basis = leg.frame.arrival?.basis
        } else {
            guard let fix = ride.telemetry, let point = fix.freshPoint(at: now), contains(point),
                  let eta = ride.remoteArrival(decision: decision, at: now) else { return nil }
            recorded = fix.recordedAt
            estimate = eta
            let secondary = decision?.liveArrival(for: ride, at: now)
            let until = decision?.live_valid_until_ms.map(PassengerFrame.date)
            deadline = min(fix.validUntil, eta, secondary ?? eta, until ?? eta)
            // Matching arrival times alone do not identify a GPS fix.
            basis = until != nil && secondary == eta ? decision?.live_basis : nil
        }
        // The model describes past inputs. No "live traffic" assertion can
        // be inferred from a vehicle observation or an estimate timestamp.
        switch basis {
        case "static_baseline": basisKey = "active.etaBaseline"
        case "mixed": basisKey = "active.etaPartial"
        case "fleet_probes": basisKey = "active.etaObserved"
        default: basisKey = nil
        }
    }

    func current(at now: Date) -> Bool { recorded <= now && now < deadline }
}

/// An abrupt change is withheld until a different, later GPS measurement
/// corroborates it. Compare absolute times, never average two predictions.
/// History is transient and cannot supply an ETA while evidence is missing.
struct PassengerArrivalMonitor: Equatable, Sendable {
    private var accepted: PassengerArrival?
    private var pending: PassengerArrival?
    private(set) var displayed: PassengerArrival?

    mutating func observe(_ observation: PassengerArrival?, at now: Date) {
        displayed = nil
        guard let next = observation, next.current(at: now) else { return }
        if let prior = accepted, prior.scope == next.scope {
            guard next.recorded >= prior.recorded else { return }
            if let pending, next.recorded < pending.recorded { return }
            let remaining = max(0, prior.estimate.timeIntervalSince(now))
            let shift = abs(next.estimate.timeIntervalSince(prior.estimate))
            // Ordinary corrections appear immediately. A change of at least
            // 90 seconds and 40% of the remaining trip needs a second fix.
            if shift >= max(90, remaining * 0.4),
               prior.current(at: now) || pending?.current(at: now) == true {
                let tolerance = min(60, max(20, 0.1 * next.estimate.timeIntervalSince(now)))
                guard let other = pending, other.current(at: now), next.recorded > other.recorded,
                      abs(next.estimate.timeIntervalSince(other.estimate)) <= tolerance else {
                    pending = next
                    return
                }
            }
        }
        accepted = next
        pending = nil
        displayed = next
    }

    func current(for ride: Ride, at now: Date) -> PassengerArrival? {
        guard let displayed, displayed.scope == PassengerArrival.Scope(ride), displayed.current(at: now)
        else { return nil }
        return displayed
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
