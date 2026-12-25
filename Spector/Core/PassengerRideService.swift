import Foundation

actor PassengerRideService: RideService, RestoringRideService {
    let client: PassengerClient
    let session: PassengerSession
    private var archive: Archive
    private let file: URL
    private var advanceCommand: (ride: UUID, revision: Int64, command: UUID)?

    init(client: PassengerClient, session: PassengerSession) throws {
        self.client = client
        self.session = session
        file = URL.applicationSupportDirectory.appending(path: "SpectorPassenger", directoryHint: .isDirectory)
            .appending(path: "\(session.sessionId).json")
        if FileManager.default.fileExists(atPath: file.path) {
            archive = try JSONDecoder().decode(Archive.self, from: Data(contentsOf: file))
        } else {
            archive = Archive()
        }
    }

    func localHistory() -> [Ride] { archive.history }

    func recoverActiveRide() async throws -> Ride? {
        let active: WireRide? = try await client.get("v1/mobile/bookings/active")
        if let active { return try apply(active) }
        if let previous = archive.active {
            _ = try await status(id: previous.id)
        }
        return archive.active
    }

    func quotes(for draft: TripDraft) async throws -> [FareQuote] {
        let result: [WireQuote] = try await client.post("v1/mobile/quotes", body: try Journey(draft))
        return try result.map { try $0.model() }
    }

    func route(for draft: TripDraft) async throws -> RouteSummary {
        struct Result: Decodable {
            let geometry: [Coordinate]
            let distanceM: Double
            let drivingSeconds: Double
            let graphSha256: String
        }
        let result: Result = try await client.post("v1/mobile/route", body: try Journey(draft))
        try verifyGraph(result.graphSha256)
        let points = result.geometry.map(\.point)
        guard points.count >= 2, points.allSatisfy(\.isValid),
              result.distanceM.isFinite, result.distanceM > 0,
              result.drivingSeconds.isFinite, (0...86400).contains(result.drivingSeconds) else {
            throw RideError.invalidRoute
        }
        return RouteSummary(coordinates: points, distanceMeters: result.distanceM,
                            durationSeconds: result.drivingSeconds)
    }

    func search(_ query: String, nearby: GeoPoint, language: String, airportsOnly: Bool = false) async throws -> [RidePlace] {
        struct Search: Encodable {
            let query: String
            let near: Coordinate
            let language: String
            let category: String?
        }
        struct Result: Decodable {
            struct Hit: Decodable {
                let label: String
                let coordinate: Coordinate
            }
            let graphSha256: String
            let hits: [Hit]
        }
        let request = Search(query: query, near: Coordinate(nearby), language: language == "ar" ? "ar" : "en",
                             category: airportsOnly ? "airport" : nil)
        let result: Result = try await client.post("v1/mobile/search", body: request)
        try verifyGraph(result.graphSha256)
        return result.hits.compactMap { hit in
            guard hit.coordinate.point.isValid, !hit.label.isEmpty else { return nil }
            return RidePlace(name: hit.label, point: hit.coordinate.point)
        }
    }

    func place(at point: GeoPoint, language: String, suggestPickup: Bool) async throws -> RidePlace {
        struct Pickup: Encodable { let coordinate: Coordinate }
        struct PickupResult: Decodable {
            struct Candidate: Decodable {
                let coordinate: Coordinate
                let requiresLocalConfirmation: Bool
            }
            let graphSha256: String
            let candidates: [Candidate]
        }
        struct Reverse: Encodable { let coordinate: Coordinate; let language: String }
        struct ReverseResult: Decodable { let graphSha256: String; let label: String? }

        var coordinate = Coordinate(point)
        if suggestPickup {
            let response: PickupResult = try await client.post("v1/mobile/pickup", body: Pickup(coordinate: coordinate))
            try verifyGraph(response.graphSha256)
            guard let first = response.candidates.first, first.requiresLocalConfirmation,
                  first.coordinate.point.isValid else { throw RideError.invalidRoute }
            coordinate = first.coordinate
        }
        let response: ReverseResult = try await client.post(
            "v1/mobile/reverse", body: Reverse(coordinate: coordinate, language: language == "ar" ? "ar" : "en")
        )
        try verifyGraph(response.graphSha256)
        return RidePlace(name: response.label ?? coordinate.display, point: coordinate.point)
    }

    func book(_ request: BookingRequest) async throws -> Ride {
        struct Book: Encodable { let bookingId: UUID; let quoteId: UUID; let expectedTotalHalalas: Int }
        _ = try Journey(request.draft)
        guard request.payment == .cash, request.preferences.isEmpty else {
            throw RideError.passengerOptionsUnavailable
        }
        var next = archive
        next.pending = request
        try save(next)
        let response: WireRide = try await client.post("v1/mobile/bookings", body: Book(
            bookingId: request.idempotencyKey, quoteId: request.quote.id,
            expectedTotalHalalas: request.quote.total.minorUnits
        ))
        guard response.bookingId == request.idempotencyKey else { throw RideError.conflict }
        return try apply(response)
    }

    func status(id: UUID) async throws -> Ride {
        let wire: WireRide = try await client.get(path(for: id))
        guard wire.id == id else { throw RideError.conflict }
        return try apply(wire)
    }

    func cancel(id: UUID) async throws -> Ride {
        let wire: WireRide = try await client.post(path(for: id) + "/cancel", body: Empty())
        guard wire.id == id else { throw RideError.conflict }
        return try apply(wire)
    }

    func rate(id: UUID, stars: Int) async throws -> Ride {
        throw RideError.passengerOptionsUnavailable
    }

    func advance(id: UUID, revision: Int64) async throws -> Ride {
        struct Advance: Encodable { let commandId: UUID; let expectedRevision: Int64 }
        guard session.driverSimulationEnabled else { throw RideError.passengerOptionsUnavailable }
        if advanceCommand?.ride != id || advanceCommand?.revision != revision {
            advanceCommand = (id, revision, UUID())
        }
        guard let command = advanceCommand?.command else { throw RideError.invalidTransition }
        let wire: WireRide = try await client.post(
            path(for: id) + "/advance", body: Advance(commandId: command, expectedRevision: revision)
        )
        guard wire.id == id else { throw RideError.conflict }
        let ride = try apply(wire)
        advanceCommand = nil
        return ride
    }

    private func apply(_ wire: WireRide) throws -> Ride {
        let prior = archive.active?.id == wire.id ? archive.active : archive.history.first { $0.id == wire.id }
        let quote = try wire.quote.model()
        let phase = try wire.phase()
        guard wire.pickup.point.isValid, wire.dropoff.point.isValid, wire.revision >= 1 else {
            throw RideError.conflict
        }
        let known = [prior?.request, archive.pending].compactMap { $0 }
            .first { $0.idempotencyKey == wire.bookingId }
        if let known {
            guard known.quote == quote, known.draft.pickup.point == wire.pickup.point,
                  known.draft.destination?.point == wire.dropoff.point else { throw RideError.conflict }
        }
        let request = known ?? BookingRequest(
            idempotencyKey: wire.bookingId,
            draft: TripDraft(pickup: wire.pickup.place, destination: wire.dropoff.place),
            quote: quote, payment: .cash, preferences: []
        )
        let updatedAt = Date(passengerMilliseconds: wire.updatedAtMs)
        let ride = Ride(id: wire.id, request: request, phase: phase,
                        createdAt: Date(passengerMilliseconds: wire.createdAtMs),
                        phaseChangedAt: updatedAt, telemetry: wire.telemetry?.model,
                        serverRevision: wire.revision)
        if let prior, !prior.accepts(ride) { return prior }
        var next = archive
        if next.pending?.idempotencyKey == wire.bookingId { next.pending = nil }
        if phase.isTerminal {
            if next.active?.id == wire.id { next.active = nil }
            next.history.removeAll { $0.id == wire.id }
            next.history.insert(ride, at: 0)
            next.history = Array(next.history.prefix(100))
        } else {
            next.active = ride
        }
        if next != archive { try save(next) }
        return ride
    }

    private func save(_ next: Archive) throws {
        var directory = file.deletingLastPathComponent()
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        try directory.setResourceValues(values)
        try JSONEncoder().encode(next).write(to: file, options: [.atomic, .completeFileProtection])
        archive = next
    }

    private func verifyGraph(_ hash: String) throws {
        guard hash == session.map.graphSha256 else { throw RideError.inconsistentMap }
    }

    private func path(for id: UUID) -> String { "v1/mobile/bookings/\(id.uuidString.lowercased())" }

    private struct Empty: Encodable {}

    private struct Archive: Codable, Equatable {
        var pending: BookingRequest?
        var active: Ride?
        var history: [Ride] = []
    }

    private struct Coordinate: Codable {
        let lat: Double
        let lon: Double
        init(_ point: GeoPoint) { lat = point.latitude; lon = point.longitude }
        var point: GeoPoint { GeoPoint(latitude: lat, longitude: lon) }
        var display: String { String(format: "%.5f, %.5f", lat, lon) }
        var place: RidePlace { RidePlace(name: display, point: point) }
    }

    private struct Journey: Encodable {
        let pickup: Coordinate
        let dropoff: Coordinate
        init(_ draft: TripDraft) throws {
            guard draft.isValid, let destination = draft.destination else { throw RideError.invalidRoute }
            guard draft.stops.isEmpty else { throw RideError.passengerOptionsUnavailable }
            pickup = Coordinate(draft.pickup.point)
            dropoff = Coordinate(destination.point)
        }
    }

    private struct WireQuote: Decodable {
        let id: UUID
        let serviceClass: String
        let totalHalalas: Int
        let currency: String
        let expiresAtMs: Int64

        func model() throws -> FareQuote {
            let fare: FareClass
            switch serviceClass {
            case "economy": fare = .standard
            case "comfort": fare = .comfort
            case "business": fare = .business
            case "xl": fare = .xl
            default: throw RideError.passengerOptionsUnavailable
            }
            guard currency == "SAR", totalHalalas > 0 else { throw RideError.incorrectQuote }
            return FareQuote(id: id, fare: fare, total: Money(minorUnits: totalHalalas, currency: currency),
                             pickupMinutes: nil, expiresAt: Date(passengerMilliseconds: expiresAtMs))
        }
    }

    private struct WireRide: Decodable {
        struct Telemetry: Decodable {
            let recordedAtMs: Int64
            let coordinate: Coordinate
            let estimatedArrivalAtMs: Int64?
            var model: RideTelemetry? {
                guard coordinate.point.isValid else { return nil }
                return RideTelemetry(recordedAt: Date(passengerMilliseconds: recordedAtMs),
                                     point: coordinate.point,
                                     estimatedArrival: estimatedArrivalAtMs.map(Date.init(passengerMilliseconds:)))
            }
        }
        let id: UUID
        let bookingId: UUID
        let pickup: Coordinate
        let dropoff: Coordinate
        let state: String
        let revision: Int64
        let createdAtMs: Int64
        let updatedAtMs: Int64
        let quote: WireQuote
        let telemetry: Telemetry?

        func phase() throws -> RidePhase {
            switch state {
            case "requested": return .searching
            case "assigned", "accepted": return .assigned
            case "arrived": return .arrived
            case "in_progress": return .inProgress
            case "completed": return .completed
            case "cancelled": return .cancelled
            default: throw RideError.invalidTransition
            }
        }
    }
}

private extension Date {
    init(passengerMilliseconds: Int64) {
        self.init(timeIntervalSince1970: Double(passengerMilliseconds) / 1000)
    }
}
