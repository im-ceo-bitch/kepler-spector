import Foundation

struct PassengerQuoteDTO: Decodable, Sendable {
    let id: UUID
    let service_class: String
    let total_halalas: Int
    let currency: String
    let expires_at_ms: Int64
    let distance_m: Int
    let driving_seconds: Int
    var plan_id: String? = nil

    func fare(accepted: Bool = false) throws -> FareQuote {
        // A pre-existing server trip can have a zero road leg. It must remain
        // visible for status and cancellation, but cannot be sold as a new trip.
        let zeroLeg = accepted && distance_m == 0 && driving_seconds == 0
        guard plan_id.map(SpectorMapRelease.fingerprint) ?? true, let fare = FareClass(serverClass: service_class), currency == "SAR",
              total_halalas >= 0, total_halalas <= 100_000_000,
              zeroLeg || ((1...2_000_000).contains(distance_m) && (1...172_800).contains(driving_seconds)),
              expires_at_ms > 0 else {
            throw RideError.incorrectQuote
        }
        // The server returns driving duration, NOT a vehicle pickup ETA.
        return FareQuote(id: id, fare: fare, total: .init(minorUnits: total_halalas, currency: currency),
                         pickupMinutes: 0, expiresAt: Date(timeIntervalSince1970: Double(expires_at_ms)/1000),
                         serverDistanceMeters: Double(distance_m), serverDrivingSeconds: Double(driving_seconds), planID: plan_id)
    }
}
struct PassengerRideDTO: Decodable, Sendable {
    struct Telemetry: Decodable, Sendable {
        let recorded_at_ms: Int64
        let coordinate: PassengerPoint
        let estimated_arrival_at_ms: Int64?
    }
    let id: UUID
    let booking_id: UUID
    let pickup: PassengerPoint
    let dropoff: PassengerPoint
    let state: String
    let revision: Int
    let created_at_ms: Int64
    let updated_at_ms: Int64
    let quote: PassengerQuoteDTO
    let telemetry: Telemetry?

    func ride(request existing: BookingRequest?) throws -> Ride {
        let phase: RidePhase
        switch state {
        case "requested": phase = .searching
        case "assigned", "accepted": phase = .assigned
        case "arrived": phase = .arrived
        case "in_progress": phase = .inProgress
        case "completed": phase = .completed
        case "cancelled", "aborted": phase = .cancelled
        default: throw RideError.invalidTransition
        }
        let fare = try quote.fare(accepted: true)
        guard revision > 0, created_at_ms > 0, updated_at_ms >= created_at_ms, pickup.point.isValid, dropoff.point.isValid,
              pickup != dropoff else { throw RideError.invalidRoute }
        let request: BookingRequest
        if let existing, existing.idempotencyKey == booking_id {
            guard pickup.point.represents(existing.draft.pickup.point),
                  let destination = existing.draft.destination, dropoff.point.represents(destination.point),
                  existing.quote == fare else { throw RideError.conflict }
            request = existing
        } else {
            // No fabricated addresses or local demo data on server recovery.
            func place(_ point: GeoPoint) -> RidePlace {
                RidePlace(name: String(format: "%.5f, %.5f", point.latitude, point.longitude), point: point)
            }
            request = BookingRequest(idempotencyKey: booking_id, draft: .init(pickup: place(pickup.point), destination: place(dropoff.point)),
                                     quote: fare, payment: .cash, preferences: [])
        }
        let stamp = Date(timeIntervalSince1970: Double(updated_at_ms)/1000)
        var observed: RideTelemetry?
        if fare.planID == nil, let telemetry, phase != .searching, !phase.isTerminal,
           telemetry.recorded_at_ms >= updated_at_ms, telemetry.coordinate.point.isValid {
            observed = .init(recordedAt: Date(timeIntervalSince1970: Double(telemetry.recorded_at_ms)/1000),
                             point: telemetry.coordinate.point,
                             estimatedArrival: telemetry.estimated_arrival_at_ms.map { Date(timeIntervalSince1970: Double($0)/1000) })
        }
        return Ride(id: id, request: request, phase: phase,
                    createdAt: Date(timeIntervalSince1970: Double(created_at_ms)/1000),
                    phaseChangedAt: stamp, telemetry: observed, serverRevision: revision)
    }
}

/// Stores the exact explicitly reviewed request before submission, so a
/// recovery can preserve place names and an idempotent retry reuses the UUID.
/// No credential is written here; the known order ID allows a later scoped status read.
struct PassengerBookingJournal: Sendable {
    let file: URL
    static func session(_ connection: PassengerConnection) -> Self {
        #if os(Linux)
        let directory = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        #else
        let directory = URL.applicationSupportDirectory
        #endif
        return .init(file: directory.appending(path: "SpectorPassenger", directoryHint: .isDirectory)
            .appending(path: connection.localScope + ".json"))
    }
    struct Record: Codable, Sendable {
        let request: BookingRequest
        let rideID: UUID?
        // Missing on journals created before update 12.
        let checkpoint: RideCheckpoint?
    }
    func record() throws -> Record? {
        let data: Data
        do { data = try Data(contentsOf: file) }
        catch CocoaError.fileReadNoSuchFile { return nil }
        catch let error as NSError where error.domain == NSPOSIXErrorDomain
                && error.code == Int(POSIXErrorCode.ENOENT.rawValue) { return nil }
        return try JSONDecoder().decode(Record.self, from: data)
    }
    func load() throws -> BookingRequest? { try record()?.request }
    func save(_ value: BookingRequest, rideID: UUID? = nil, checkpoint: RideCheckpoint? = nil) throws {
        var directory = file.deletingLastPathComponent()
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let data = try JSONEncoder().encode(Record(request: value, rideID: rideID, checkpoint: checkpoint))
        #if os(iOS)
        var values = URLResourceValues(); values.isExcludedFromBackup = true
        try directory.setResourceValues(values)
        try data.write(to: file, options: [.atomic, .completeFileProtection])
        #else
        try data.write(to: file, options: .atomic)
        #endif
    }
    func clear() throws {
        if FileManager.default.fileExists(atPath: file.path) { try FileManager.default.removeItem(at: file) }
    }
    @discardableResult
    func clearIfMatches(rideID: UUID, bookingID: UUID) throws -> Bool {
        guard let record = try record(), record.rideID == rideID,
              record.request.idempotencyKey == bookingID else { return false }
        try clear()
        return true
    }
}

protocol PassengerRideTransport: Sendable {
    func get<T: Decodable>(_ path: String) async throws -> T
    func post<T: Decodable, B: Encodable>(_ path: String, _ value: B) async throws -> T
}

extension PassengerHTTP: PassengerRideTransport {}

actor MobileRideService: RestoringRideService {
    struct BookBody: Encodable { let booking_id: UUID; let quote_id: UUID; let expected_total_halalas: Int; let plan_id: String? }
    struct Empty: Encodable {}
    struct AdvanceBody: Encodable { let command_id: UUID; let expected_revision: Int }
    private var connection: PassengerConnection
    var negotiatedMaps06: String? { connection.maps06 }
    var mapIdentity: (String?, String?) { (connection.maps06, connection.accessHash) }
    private let http: any PassengerRideTransport
    private let journal: PassengerBookingJournal
    private var cached: Ride?
    private var latestFix: RideTelemetry?
    private var readToken = UUID()
    // Ordinary status polls can run alongside a frame read. A newer frame,
    // session negotiation or any mutation supersedes an in-flight frame.
    private var frameToken = UUID()
    private var writing = false

    // Actor methods are reentrant across HTTP awaits. Supersede any old
    // observation before a mutation, even if that mutation later times out.
    private func beginOperation(writes: Bool) throws -> UUID {
        try Task.checkCancellation()
        guard !writing else { throw RideError.conflict }
        writing = writes
        if writes { frameToken = UUID() }
        readToken = UUID()
        return readToken
    }

    private func checkRead(_ token: UUID) throws {
        try Task.checkCancellation()
        guard token == readToken, !writing else { throw CancellationError() }
        guard connection.expires > Date() else { throw RideError.unauthorized }
    }

    private func commit(_ ride: Ride, prior: PassengerBookingJournal.Record? = nil) throws -> Ride {
        guard let checkpoint = RideCheckpoint(ride) else { throw RideError.invalidTransition }
        let bookingID = ride.request.idempotencyKey
        if let prior, prior.rideID == ride.id || prior.request.idempotencyKey == bookingID {
            guard prior.rideID == nil || prior.rideID == ride.id,
                  prior.request == ride.request else { throw RideError.conflict }
            guard prior.checkpoint?.permits(checkpoint) != false else { throw RideError.invalidTransition }
        }
        let sameRevision = cached?.id == ride.id && cached?.serverRevision == ride.serverRevision
        if let cached, cached.id == ride.id || cached.request.idempotencyKey == bookingID {
            guard cached.accepts(ride) else { throw RideError.invalidTransition }
        }
        if sameRevision, let latestFix, let next = ride.telemetry, !next.follows(latestFix) {
            throw RideError.invalidTransition
        }
        // No file writes on repeated status reads or movement alone.
        if !sameRevision && (prior?.rideID != ride.id || prior?.checkpoint != checkpoint) {
            try journal.save(ride.request, rideID: ride.id, checkpoint: checkpoint)
        }
        latestFix = ride.telemetry ?? (sameRevision ? latestFix : nil)
        cached = ride
        return ride
    }

    private var contextEnabled = false
    private(set) var runsEnabled = false

    init(connection: PassengerConnection) {
        self.connection = connection
        http = PassengerHTTP(origin: connection.origin, code: connection.code, expires: connection.expires)
        journal = .session(connection)
    }

    init(connection: PassengerConnection, transport: any PassengerRideTransport, journal: PassengerBookingJournal) {
        self.connection = connection
        http = transport
        self.journal = journal
    }

    func hasPendingSubmission() async throws -> Bool {
        guard let record = try journal.record() else { return false }
        return record.rideID == nil
    }

    func recoverActiveRide() async throws -> Ride? {
        let token = try beginOperation(writes: false)
        frameToken = UUID()
        contextEnabled = false
        runsEnabled = false
        let session: PassengerSession = try await http.get("/v1/mobile/session")
        try checkRead(token)
        try session.validate(release: connection.release)
        guard session.session_id == connection.sessionID, session.fares == connection.fares,
              session.driver_simulation_enabled == connection.driverSimulationEnabled else { throw RideError.unauthorized }
        let value: PassengerRideDTO? = try await http.get("/v1/mobile/bookings/active")
        try checkRead(token)
        // The credential, session and pinned release are unchanged. Negotiate
        // extensions again after an upgrade without losing an active order.
        connection.maps06 = session.maps06
        connection.accessHash = session.map?.access_sha256
        contextEnabled = session.context_enabled == true
        runsEnabled = session.sandbox_enabled == true && session.driver_simulation_enabled
        if let value {
            let prior = try journal.record()
            let active = try value.ride(request: prior?.request)
            guard !active.phase.isTerminal else { throw RideError.invalidTransition }
            return try commit(active, prior: prior)
        }
        // /active excludes closed orders. A 404 (including router fallback)
        // cannot establish that a previously acknowledged booking disappeared.
        if let prior = try journal.record() {
            guard let id = prior.rideID else {
                // The caller checks hasPendingSubmission() before allowing a
                // new review. Never auto-POST a request with a lost reply.
                cached = nil
                latestFix = nil
                return nil
            }
            let observed: PassengerRideDTO = try await http.get("/v1/mobile/bookings/" + id.uuidString.lowercased())
            try checkRead(token)
            guard observed.id == id, observed.booking_id == prior.request.idempotencyKey else { throw RideError.conflict }
            return try commit(observed.ride(request: prior.request), prior: prior)
        }
        cached = nil
        latestFix = nil
        return nil
    }
    func quotes(for draft: TripDraft) async throws -> [FareQuote] {
        let payload = try PassengerJourney(draft, release: connection.release, directed: connection.maps06Enabled, accessHash: connection.accessHash)
        let offers: [PassengerQuoteDTO] = try await http.post("/v1/mobile/quotes", payload)
        guard (1...4).contains(offers.count), offers.allSatisfy({ ($0.plan_id != nil) == connection.maps06Enabled }) else { throw RideError.incorrectQuote }
        // Validate the entire response before removing expired classes. Filtering
        // here would hide contradictory or duplicate rows from the coordinator.
        let fares = try offers.map { try $0.fare() }
        try JourneyEstimate.validate(fares, supported: connection.fares)
        return fares
    }
    private struct PickupPolicy: Decodable {
        let graph_sha256, gazetteer_sha256, policy_status: String
    }

    // A policy may change between placing the pin and accepting a quote.
    // Recheck the final coordinate, including selections made from saved places.
    // The server still needs an atomic policy check when it commits the ride.
    private func checkPickup(_ point: GeoPoint) async throws {
        let reply: PickupPolicy
        do {
            reply = try await http.post("/v1/mobile/pickup",
                PassengerPickupQuery(coordinate: .init(point), site_id: nil))
            try Task.checkCancellation()
        } catch RideError.unauthorized {
            throw PickupSubmissionFailure.unauthorized
        } catch {
            throw PickupSubmissionFailure.unavailable
        }
        guard reply.graph_sha256 == connection.release.manifest.graph_sha256,
              reply.gazetteer_sha256 == connection.release.manifest.gazetteer_sha256 else {
            throw PickupSubmissionFailure.unavailable
        }
        let policy = PickupOptions.Policy(rawValue: reply.policy_status) ?? .unknown
        guard policy.permitsSelection else {
            throw policy == .staging ? PickupSubmissionFailure.staging : .restricted
        }
    }

    func book(_ request: BookingRequest) async throws -> Ride {
        _ = try PassengerJourney(request.draft, release: connection.release, directed: connection.maps06Enabled, accessHash: connection.accessHash)
        guard connection.maps06Enabled == (request.quote.planID != nil) else { throw RideError.conflict }
        guard request.payment == .cash, request.preferences.isEmpty,
              connection.fares.contains(request.quote.fare), request.quote.total.currency == "SAR",
              request.quote.total.minorUnits >= 0 else { throw RideError.incorrectQuote }
        _ = try beginOperation(writes: true)
        defer { writing = false }
        // A retry of the same request must work even when its quote has since expired.
        let previous = try journal.record()
        let replay = previous?.request.idempotencyKey == request.idempotencyKey
        if let previous, previous.rideID != nil {
            // An acknowledged order can be read by id. Replaying POST could
            // start an additional dispatch attempt even with the same key.
            guard replay, previous.request == request, let cached,
                  cached.id == previous.rideID, cached.request == request else { throw RideError.conflict }
            return cached
        }
        if replay {
            guard previous?.request == request else { throw RideError.conflict }
        } else {
            if previous != nil {
                let active: PassengerRideDTO? = try await http.get("/v1/mobile/bookings/active")
                guard active == nil else { throw RideError.conflict }
            }
            try Task.checkCancellation()
            guard !request.quote.isExpired else { throw RideError.expiredQuote }
        }
        do {
            try await checkPickup(request.draft.pickup.point)
        } catch {
            // An earlier POST for this key may already have committed.
            if replay { throw RideError.conflict }
            throw error
        }
        if !replay {
            guard !request.quote.isExpired else { throw RideError.expiredQuote }
            guard connection.expires > Date() else { throw PickupSubmissionFailure.unauthorized }
            try journal.save(request)
        }
        let value: PassengerRideDTO
        do {
            value = try await http.post("/v1/mobile/bookings", BookBody(
                booking_id: request.idempotencyKey, quote_id: request.quote.id,
                expected_total_halalas: request.quote.total.minorUnits, plan_id: request.quote.planID))
        } catch RideError.expiredQuote {
            // The API explicitly rejected this new quote before creating a trip.
            // Ambiguous transport failures keep the journal for reconciliation.
            if !replay, let current = try journal.record(), current.rideID == nil,
               current.request.idempotencyKey == request.idempotencyKey { try journal.clear() }
            throw RideError.expiredQuote
        }
        guard value.booking_id == request.idempotencyKey else { throw RideError.conflict }
        return try commit(value.ride(request: request), prior: previous)
    }

    func status(id: UUID) async throws -> Ride {
        guard let current = cached, current.id == id else { throw RideError.conflict }
        let token = try beginOperation(writes: false)
        let value: PassengerRideDTO = try await http.get("/v1/mobile/bookings/" + id.uuidString.lowercased())
        try checkRead(token)
        guard value.id == id, value.booking_id == current.request.idempotencyKey else { throw RideError.conflict }
        return try commit(value.ride(request: current.request))
    }

    func cancel(id: UUID) async throws -> Ride {
        try await cancel(id: id, expectedRevision: cached?.serverRevision)
    }

    func cancel(id: UUID, expectedRevision: Int?) async throws -> Ride {
        guard let current = cached, current.id == id, current.phase.canCancel,
              current.serverRevision == expectedRevision else { throw RideError.conflict }
        _ = try beginOperation(writes: true)
        defer { writing = false }
        let value: PassengerRideDTO = try await http.post("/v1/mobile/bookings/" + id.uuidString.lowercased() + "/cancel", Empty())
        guard value.id == id, value.booking_id == current.request.idempotencyKey,
              value.state == "cancelled" else { throw RideError.conflict }
        return try commit(value.ride(request: current.request))
    }
    func advance(id: UUID, expectedRevision: Int) async throws -> Ride {
        guard connection.driverSimulationEnabled,
              let current = cached, current.id == id, current.serverRevision == expectedRevision,
              !current.phase.isTerminal, current.phase != .searching else { throw RideError.invalidTransition }
        _ = try beginOperation(writes: true)
        defer { writing = false }
        let response: PassengerRideDTO = try await http.post("/v1/mobile/bookings/" + id.uuidString.lowercased() + "/advance",
            AdvanceBody(command_id: UUID(), expected_revision: expectedRevision))
        let ride = try response.ride(request: current.request)
        guard current.accepts(ride), ride.serverRevision.map({ $0 > expectedRevision }) == true else { throw RideError.conflict }
        return try commit(ride)
    }
    /// Acknowledge only a matching terminal order after the local archive
    /// commits. A delayed acknowledgement must never remove a newer journal.
    func acknowledgeTerminal(id: UUID, bookingID: UUID) throws {
        guard let cached, cached.id == id, cached.phase.isTerminal,
              cached.request.idempotencyKey == bookingID else { return }
        try journal.clearIfMatches(rideID: id, bookingID: bookingID)
    }
    func rate(id: UUID, stars: Int) async throws -> Ride { throw RideError.serviceUnavailable }
}

// Load tools are isolated from the ride lifecycle; only manual developer actions
// may invoke them, using the same server-scoped mobile session as the passenger.
struct PassengerRun: Decodable, Sendable, Identifiable {
    struct Report: Decodable, Sendable {
        struct Delta: Decodable, Sendable {
            let completed_by_horizon, deadhead_meters: Int
            let p95_pickup_seconds: Int?
        }
        let synthetic: Bool
        let scenario_sha256: String
        let delta: Delta
    }
    var id: UUID { run_id }
    let run_id: UUID
    let runtime_mode, scenario_sha256, scenario_name, status: String
    let total_requests, processed_requests: Int
    let cancellation_requested: Bool
    let report: Report?
    let error_code: String?

    func checked(id expected: UUID? = nil) throws -> Self {
        guard runtime_mode == "sandbox", expected == nil || expected == id,
              [1000, 10000, 100000, 1000000].contains(total_requests),
              (0...total_requests).contains(processed_requests),
              ["running","completed","cancelled","failed"].contains(status),
              report.map({ $0.synthetic && $0.scenario_sha256 == scenario_sha256 }) ?? true
        else { throw RideError.conflict }
        return self
    }
}

extension MobileRideService {
    private struct ContextQuery: Encodable {
        let pickup: PassengerPoint
        let dropoff: PassengerPoint?
        let service_class: String
    }

    func context(for draft: TripDraft, fare: FareClass) async throws -> PassengerContext {
        guard contextEnabled, connection.fares.contains(fare), let code = fare.serverCode else {
            throw RideError.serviceUnavailable
        }
        let journey = try PassengerJourney(draft, release: connection.release, directed: connection.maps06Enabled, accessHash: connection.accessHash)
        let value: PassengerContext = try await http.post("/v1/mobile/context",
            ContextQuery(pickup: journey.pickup, dropoff: journey.dropoff, service_class: code))
        guard value.current(at: Date()) else { throw RideError.conflict }
        return value
    }

    func decision(for ride: Ride) async throws -> PassengerETA {
        guard ride.request.quote.planID == nil else { throw RideError.invalidTransition }
        guard !ride.phase.isTerminal, ride.serverRevision != nil,
              !writing, ride == cached else { throw RideError.invalidTransition }
        try Task.checkCancellation()
        let token = UUID()
        frameToken = token
        let response: PassengerETA = try await http.get("/v1/mobile/bookings/" + ride.id.uuidString.lowercased() + "/eta")
        try Task.checkCancellation()
        guard connection.expires > Date() else { throw RideError.unauthorized }
        guard token == frameToken, !writing, ride == cached, response.matches(ride) else { throw RideError.conflict }
        return response
    }

    private struct RunBody: Encodable { let run_id: UUID; let requests: Int }

    func runs() async throws -> [PassengerRun] {
        guard runsEnabled else { throw RideError.unauthorized }
        let list: [PassengerRun] = try await http.get("/v1/mobile/sandbox/runs")
        return try list.map { try $0.checked() }
    }

    func startRun(id: UUID, requests: Int) async throws -> PassengerRun {
        guard runsEnabled, [1000,10000,100000,1000000].contains(requests) else { throw RideError.unauthorized }
        let run: PassengerRun = try await http.post("/v1/mobile/sandbox/runs", RunBody(run_id: id, requests: requests))
        guard run.total_requests == requests else { throw RideError.conflict }
        return try run.checked(id: id)
    }

    func readRun(id: UUID) async throws -> PassengerRun {
        guard runsEnabled else { throw RideError.unauthorized }
        let run: PassengerRun = try await http.get("/v1/mobile/sandbox/runs/" + id.uuidString.lowercased())
        return try run.checked(id: id)
    }

    func cancelRun(id: UUID) async throws -> PassengerRun {
        guard runsEnabled else { throw RideError.unauthorized }
        let run: PassengerRun = try await http.post("/v1/mobile/sandbox/runs/" + id.uuidString.lowercased() + "/cancel", Empty())
        return try run.checked(id: id)
    }
}

/// The server authorizes the leg. The client cannot choose a vehicle, assignment
/// or GPS source. No part of this ephemeral response enters the booking journal.
struct PassengerLeg: Decodable, Equatable, Sendable {
    let trip_id: UUID
    let trip_revision: Int
    let plan_id, graph_sha256, leg, position_id: String
    let previous_position_id: String?
    let frame: PassengerFrame
    let geometry: [PassengerPoint]
    var geometry_complete: Bool? = nil
    var geometry_point_count: Int? = nil
    var geometry_distance_m: Double? = nil

    private var declaresGeometry: Bool {
        geometry_complete != nil || geometry_point_count != nil || geometry_distance_m != nil
    }

    func matches(_ ride: Ride) -> Bool {
        trip_id == ride.id && trip_revision == ride.serverRevision && plan_id == ride.request.quote.planID &&
        ((ride.phase == .assigned && leg == "pickup") || (ride.phase == .inProgress && leg == "on_trip"))
    }

    func checked(for ride: Ride, release: SpectorMapRelease, previous: Self?, now: Date) throws -> Self {
        try Task.checkCancellation()
        guard matches(ride), graph_sha256 == release.manifest.graph_sha256,
              SpectorMapRelease.fingerprint(position_id), SpectorMapRelease.fingerprint(plan_id),
              frame.recordedAt >= (ride.phaseChangedAt ?? ride.createdAt),
              (previous_position_id == nil) == (frame.playback == nil) else { throw RideError.conflict }
        var current = PassengerFrame(observed: frame.observed, matching: frame.matching,
                                     arrival: frame.arrival, playback: nil)
        _ = try current.validated(now: now, contains: release.contains)
        if let previous {
            guard previous.matches(ride), previous.graph_sha256 == graph_sha256,
                  previous.frame.recordedAt <= frame.recordedAt,
                  (previous.frame.recordedAt == frame.recordedAt) == (previous.position_id == position_id),
                  previous.position_id != position_id || previous.frame.observed == frame.observed
            else { throw RideError.conflict }
        }
        if let prior = previous_position_id {
            guard let previous, SpectorMapRelease.fingerprint(prior),
                  prior == previous.position_id, prior != position_id
            else { throw RideError.conflict }
            if previous.declaresGeometry == declaresGeometry,
               frame.canReplay(after: previous.frame, declared: declaresGeometry, now: now, contains: release.contains) {
                current = frame
            }
        }

        // A rejected line replaces the previous one with an empty path. Its
        // absence says nothing about the separately authorized fix or ETA.
        let draft = ride.request.draft
        let target = leg == "pickup" ? draft.pickup.point : draft.destination?.point
        // Once this stream supplied declarations, a later omission cannot
        // make an unchecked partial polyline look like a legacy response.
        let requiresDeclaration = declaresGeometry || previous?.declaresGeometry == true
        let validPath: Bool
        if let target, let first = geometry.first, frame.arrival != nil,
           !requiresDeclaration || (geometry_complete == true && geometry_point_count == geometry.count &&
                                    geometry_distance_m.map({ $0 > 0 && $0 <= 2_000_000 }) == true &&
                                    !zip(geometry, geometry.dropFirst()).contains(where: { $0 == $1 })),
           frame.covers(first.point), geometry.last?.point.represents(target) == true {
            validPath = SpectorRoadGeometry.accepts(geometry.map(\.point), metres: geometry_distance_m,
                                                    inside: release.contains)
        } else {
            validPath = false
        }
        if !requiresDeclaration && !geometry.isEmpty && !validPath { throw RideError.invalidRoute }
        let hasLine = validPath && frame.arrival(at: now) != nil
        try Task.checkCancellation()
        return PassengerLeg(trip_id: trip_id, trip_revision: trip_revision, plan_id: plan_id,
                            graph_sha256: graph_sha256, leg: leg, position_id: position_id,
                            previous_position_id: current.playback == nil ? nil : previous_position_id,
                            frame: current, geometry: hasLine ? geometry : [],
                            geometry_complete: requiresDeclaration ? hasLine : nil,
                            geometry_point_count: requiresDeclaration ? (hasLine ? geometry.count : 0) : nil,
                            geometry_distance_m: hasLine ? geometry_distance_m : nil)
    }
}

extension PassengerLeg {
    private enum Keys: CodingKey {
        case trip_id, trip_revision, plan_id, graph_sha256, leg, position_id, previous_position_id
        case frame, geometry, geometry_complete, geometry_point_count, geometry_distance_m
    }
    private enum FrameKeys: CodingKey { case observed, matching, arrival, playback }

    init(from decoder: Decoder) throws {
        try Task.checkCancellation()
        let fields = try decoder.container(keyedBy: Keys.self)
        trip_id = try fields.decode(UUID.self, forKey: .trip_id)
        trip_revision = try fields.decode(Int.self, forKey: .trip_revision)
        plan_id = try fields.decode(String.self, forKey: .plan_id)
        graph_sha256 = try fields.decode(String.self, forKey: .graph_sha256)
        leg = try fields.decode(String.self, forKey: .leg)
        position_id = try fields.decode(String.self, forKey: .position_id)
        let previous = try fields.decodeIfPresent(String.self, forKey: .previous_position_id)
        let sample = try fields.nestedContainer(keyedBy: FrameKeys.self, forKey: .frame)
        let playback: PassengerFrame.DisplayChain?
        do {
            playback = try sample.decodeIfPresent(PassengerFrame.DisplayChain.self, forKey: .playback)
            previous_position_id = previous
        } catch {
            try Task.checkCancellation()
            // A malformed interval invalidates the entire replay, never the
            // measured position. No historical cursor survives on its own.
            playback = nil
            previous_position_id = nil
        }
        frame = PassengerFrame(observed: try sample.decode(PassengerFrame.Observed.self, forKey: .observed),
                               matching: try sample.decode(String.self, forKey: .matching),
                               arrival: try sample.decodeIfPresent(PassengerFrame.Arrival.self, forKey: .arrival),
                               playback: playback)

        // Directed 16 before Vision 05 omitted all three fields. An explicit
        // null or a partial declaration may never downgrade to legacy mode.
        if fields.contains(.geometry_complete) || fields.contains(.geometry_point_count) ||
            fields.contains(.geometry_distance_m) {
            geometry_complete = (try? fields.decode(Bool.self, forKey: .geometry_complete)) ?? false
            geometry_point_count = try? fields.decode(Int.self, forKey: .geometry_point_count)
            geometry_distance_m = try? fields.decode(Double.self, forKey: .geometry_distance_m)
            if geometry_complete == true, let count = geometry_point_count, (2...50_000).contains(count),
               geometry_distance_m != nil {
                geometry = (try? fields.frameSeries(PassengerPoint.self, forKey: .geometry, limit: count)) ?? []
            } else {
                geometry = []
            }
        } else {
            geometry = try fields.frameSeries(PassengerPoint.self, forKey: .geometry, limit: 50_000)
        }
        try Task.checkCancellation()
    }
}

extension MobileRideService {
    private struct FrameRequest: Encodable {
        let trip_revision: Int
        let plan_id: String
        let known_position_id: String?
    }

    func leg(for ride: Ride, previous: PassengerLeg?) async throws -> PassengerLeg {
        try Task.checkCancellation()
        guard connection.expires > Date() else { throw RideError.unauthorized }
        guard connection.maps06Enabled, !writing, let revision = ride.serverRevision,
              let plan = ride.request.quote.planID, cached == ride,
              ride.phase == .assigned || ride.phase == .inProgress else { throw RideError.invalidTransition }
        let token = UUID()
        frameToken = token
        let prior = previous.flatMap {
            $0.matches(ride) && $0.graph_sha256 == connection.release.manifest.graph_sha256 &&
            SpectorMapRelease.fingerprint($0.position_id) && $0.frame.validUntil > Date() ? $0 : nil
        }
        func checkScope() throws {
            try Task.checkCancellation()
            guard connection.expires > Date() else { throw RideError.unauthorized }
            guard frameToken == token, connection.maps06Enabled, !writing, cached == ride else { throw RideError.conflict }
        }
        let query = FrameRequest(trip_revision: revision, plan_id: plan, known_position_id: prior?.position_id)
        func read() async throws -> PassengerLeg {
            try await http.post("/v1/mobile/bookings/" + ride.id.uuidString.lowercased() + "/frame", query)
        }
        let response: PassengerLeg
        do { response = try await read() }
        catch RideError.conflict {
            // A newer GPS sample can supersede the result during calculation.
            // Retry this read once, never a booking or lifecycle operation.
            try checkScope()
            response = try await read()
        }
        try checkScope()
        return try response.checked(for: ride, release: connection.release, previous: prior, now: Date())
    }
}
