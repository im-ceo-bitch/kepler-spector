import Foundation

struct PassengerQuoteDTO: Decodable, Sendable {
    let id: UUID
    let service_class: String
    let total_halalas: Int
    let currency: String
    let expires_at_ms: Int64
    let distance_m: Int
    let driving_seconds: Int

    func fare() throws -> FareQuote {
        guard let fare = FareClass(serverClass: service_class), currency == "SAR",
              total_halalas >= 0, total_halalas <= 100_000_000,
              (0...50_000_000).contains(distance_m), (1...604800).contains(driving_seconds),
              expires_at_ms > 0 else {
            throw RideError.incorrectQuote
        }
        // The server returns driving duration, NOT a vehicle pickup ETA.
        return FareQuote(id: id, fare: fare, total: .init(minorUnits: total_halalas, currency: currency),
                         pickupMinutes: 0, expiresAt: Date(timeIntervalSince1970: Double(expires_at_ms)/1000),
                         serverDistanceMeters: Double(distance_m), serverDrivingSeconds: Double(driving_seconds))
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
        let fare = try quote.fare()
        guard revision > 0, created_at_ms > 0, updated_at_ms >= created_at_ms, pickup.point.isValid, dropoff.point.isValid,
              pickup != dropoff else { throw RideError.invalidRoute }
        let request: BookingRequest
        if let existing, existing.idempotencyKey == booking_id {
            guard PassengerPoint(existing.draft.pickup.point) == pickup,
                  existing.draft.destination.map({ PassengerPoint($0.point) }) == dropoff,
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
        if let telemetry, !phase.isTerminal, telemetry.coordinate.point.isValid {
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
        .init(file: URL.applicationSupportDirectory.appending(path: "SpectorPassenger", directoryHint: .isDirectory)
            .appending(path: connection.localScope + ".json"))
    }
    struct Record: Codable, Sendable {
        let request: BookingRequest
        let rideID: UUID?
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
    func save(_ value: BookingRequest, rideID: UUID? = nil) throws {
        var directory = file.deletingLastPathComponent()
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        var values = URLResourceValues(); values.isExcludedFromBackup = true
        try directory.setResourceValues(values)
        try JSONEncoder().encode(Record(request: value, rideID: rideID)).write(to: file, options: [.atomic, .completeFileProtection])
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

actor MobileRideService: RestoringRideService {
    struct BookBody: Encodable { let booking_id: UUID; let quote_id: UUID; let expected_total_halalas: Int }
    struct Empty: Encodable {}
    struct AdvanceBody: Encodable { let command_id: UUID; let expected_revision: Int }
    private let connection: PassengerConnection
    private let http: PassengerHTTP
    private let journal: PassengerBookingJournal
    private var cached: Ride?

    init(connection: PassengerConnection) {
        self.connection = connection
        http = PassengerHTTP(origin: connection.origin, code: connection.code, expires: connection.expires)
        journal = .session(connection)
    }
    func recoverActiveRide() async throws -> Ride? {
        let session: PassengerSession = try await http.get("/v1/mobile/session")
        try session.validate(release: connection.release)
        guard session.session_id == connection.sessionID, session.fares == connection.fares,
              session.driver_simulation_enabled == connection.driverSimulationEnabled else { throw RideError.unauthorized }
        let value: PassengerRideDTO? = try await http.get("/v1/mobile/bookings/active")
        if let value {
            let prior = try journal.load()
            let ride = try value.ride(request: prior)
            try journal.save(ride.request, rideID: ride.id)
            cached = ride
            return ride
        }
        // The active endpoint cannot deliver closed orders. Recover a single
        // previously acknowledged order by its original server ID, if known.
        // Never invent an order or claim to download the complete history.
        if let prior = try journal.record(), let id = prior.rideID {
            do {
                let observed: PassengerRideDTO = try await http.get("/v1/mobile/bookings/" + id.uuidString.lowercased())
                guard observed.id == id, observed.booking_id == prior.request.idempotencyKey else { throw RideError.conflict }
                let ride = try observed.ride(request: prior.request)
                // Retain the known ID until the store has durably recorded
                // the closed order; a cancelled foreground task cannot lose it.
                if !ride.phase.isTerminal { try journal.save(ride.request, rideID: ride.id) }
                cached = ride
                return ride
            } catch RideError.noRide {
                // The server explicitly does not have this order in this scope.
            }
        }
        try journal.clear(); cached = nil; return nil
    }
    func quotes(for draft: TripDraft) async throws -> [FareQuote] {
        let payload = try PassengerJourney(draft, release: connection.release)
        let offers: [PassengerQuoteDTO] = try await http.post("/v1/mobile/quotes", payload)
        var seen = Set<FareClass>()
        return try offers.compactMap { offer in
            guard let kind = FareClass(serverClass: offer.service_class), connection.fares.contains(kind) else { return nil }
            let fare = try offer.fare()
            guard !fare.isExpired, seen.insert(fare.fare).inserted else { return nil }
            return fare
        }
    }
    func book(_ request: BookingRequest) async throws -> Ride {
        _ = try PassengerJourney(request.draft, release: connection.release)
        guard request.payment == .cash, request.preferences.isEmpty,
              connection.fares.contains(request.quote.fare), request.quote.total.currency == "SAR",
              request.quote.total.minorUnits >= 0 else { throw RideError.incorrectQuote }
        // A retry of the same request must work even when its quote has since expired.
        if let old = try journal.load(), old.idempotencyKey != request.idempotencyKey {
            let active: PassengerRideDTO? = try await http.get("/v1/mobile/bookings/active")
            guard active == nil else { throw RideError.conflict }
        }
        try journal.save(request)
        let value: PassengerRideDTO = try await http.post("/v1/mobile/bookings", BookBody(
            booking_id: request.idempotencyKey, quote_id: request.quote.id,
            expected_total_halalas: request.quote.total.minorUnits))
        guard value.booking_id == request.idempotencyKey else { throw RideError.conflict }
        let ride = try value.ride(request: request)
        try journal.save(ride.request, rideID: ride.id)
        cached = ride
        return ride
    }
    private func observe(_ id: UUID, cancelled: Bool) async throws -> Ride {
        let path = "/v1/mobile/bookings/" + id.uuidString.lowercased()
        let value: PassengerRideDTO
        if cancelled { value = try await http.post(path + "/cancel", Empty()) }
        else { value = try await http.get(path) }
        guard value.id == id else { throw RideError.conflict }
        let prior = try journal.load()
        let ride = try value.ride(request: cached?.request ?? prior)
        if let cached, cached.id == id, !cached.accepts(ride) { throw RideError.invalidTransition }
        cached = ride
        return ride
    }
    func status(id: UUID) async throws -> Ride { try await observe(id, cancelled: false) }
    func cancel(id: UUID) async throws -> Ride { try await observe(id, cancelled: true) }
    func advance(id: UUID, expectedRevision: Int) async throws -> Ride {
        guard connection.driverSimulationEnabled,
              let current = cached, current.id == id, current.serverRevision == expectedRevision,
              !current.phase.isTerminal, current.phase != .searching else { throw RideError.invalidTransition }
        let response: PassengerRideDTO = try await http.post("/v1/mobile/bookings/" + id.uuidString.lowercased() + "/advance",
            AdvanceBody(command_id: UUID(), expected_revision: expectedRevision))
        let ride = try response.ride(request: current.request)
        guard current.accepts(ride), ride.serverRevision.map({ $0 > expectedRevision }) == true else { throw RideError.conflict }
        cached = ride
        return ride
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
