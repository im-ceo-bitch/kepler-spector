import Foundation

/// The only boundary for pricing, fulfillment and trip lifecycle. No production
/// prices or dispatch decisions are calculated in view code.
protocol RideService: Sendable {
    func quotes(for draft: TripDraft) async throws -> [FareQuote]
    func book(_ request: BookingRequest) async throws -> Ride
    func cancel(id: UUID) async throws -> Ride
    func cancel(id: UUID, expectedRevision: Int?) async throws -> Ride
    func status(id: UUID) async throws -> Ride
    func rate(id: UUID, stars: Int) async throws -> Ride
}

extension RideService {
    func cancel(id: UUID, expectedRevision: Int?) async throws -> Ride {
        try await cancel(id: id)
    }
}

/// Additional actions available exclusively in the local sandbox. A production
/// implementation must never expose passenger-driven lifecycle transitions.
protocol DemoRideControlling: RideService {
    func advance(id: UUID) async throws -> Ride
}

actor DemoRideService: DemoRideControlling, RestoringRideService {
    private let archive: ActiveRideArchive?
    init(archive: ActiveRideArchive? = nil) { self.archive = archive }

    func recoverActiveRide() async throws -> Ride? {
        if let current = rides.values.first(where: { !$0.phase.isTerminal }) { return current }
        guard let ride = try archive?.restore() else { return nil }
        requestIndex[ride.request.idempotencyKey] = ride.id
        rides[ride.id] = ride
        return ride
    }
    private func commit(_ ride: Ride) throws -> Ride {
        try archive?.save(ride)
        rides[ride.id] = ride
        return ride
    }

    private var issuedQuotes: [UUID: (FareQuote, TripDraft)] = [:]
    private var rides: [UUID: Ride] = [:]
    private var requestIndex: [UUID: UUID] = [:]

    static var minimumPickupMinutes: Int? {
        FareClass.demoFares.compactMap { fixture($0)?.minutes }.min()
    }

    private static func fixture(_ fare: FareClass) -> (minorUnits: Int, minutes: Int)? {
        let sample: (minorUnits: Int, minutes: Int)
        switch fare {
        case .standard: sample = (1800, 3)
        case .comfort: sample = (2400, 4)
        case .business: sample = (3900, 5)
        case .xl: sample = (3200, 6)
        case .premium: return nil
        case .electric: sample = (2700, 7)
        }
        return sample
    }

    /// Shared by the sandbox and Xcode previews. Only quotes registered by
    /// quotes(for:) below can be submitted to the booking actor.
    static func sampleQuotes(for draft: TripDraft, expiresAt: Date) -> [FareQuote] {
        guard draft.isValid else { return [] }
        return FareClass.demoFares.compactMap { fare -> FareQuote? in
            guard let sample = fixture(fare) else { return nil }
            let price = Money(minorUnits: sample.minorUnits + draft.stops.count * 500, currency: "SAR")
            return FareQuote(id: UUID(), fare: fare, total: price, pickupMinutes: sample.minutes,
                             expiresAt: expiresAt)
        }
    }

    func quotes(for draft: TripDraft) async throws -> [FareQuote] {
        guard draft.isValid else { throw RideError.invalidRoute }
        issuedQuotes = issuedQuotes.filter { !$0.value.0.isExpired }
        let offers = Self.sampleQuotes(for: draft, expiresAt: Date().addingTimeInterval(300))
        for quote in offers { issuedQuotes[quote.id] = (quote, draft) }
        return offers
    }

    func book(_ request: BookingRequest) async throws -> Ride {
        if let priorID = requestIndex[request.idempotencyKey], let prior = rides[priorID] {
            guard prior.request == request else { throw RideError.conflict }
            return prior
        }
        guard request.draft.isValid else { throw RideError.invalidRoute }
        guard !request.quote.isExpired else { throw RideError.expiredQuote }
        guard let issued = issuedQuotes[request.quote.id], issued.0 == request.quote, issued.1 == request.draft else { throw RideError.incorrectQuote }
        guard !rides.values.contains(where: { !$0.phase.isTerminal }) else { throw RideError.conflict }
        let ride = Ride(id: UUID(), request: request, phase: .searching, createdAt: Date())
        _ = try commit(ride)
        requestIndex[request.idempotencyKey] = ride.id
        return ride
    }

    func status(id: UUID) async throws -> Ride {
        guard let ride = rides[id] else { throw RideError.noRide }; return ride
    }

    func advance(id: UUID) async throws -> Ride {
        guard var ride = rides[id] else { throw RideError.noRide }
        guard let next = ride.phase.demoNext else { throw RideError.invalidTransition }
        ride.phase = next
        ride.phaseChangedAt = Date()
        if next == .assigned {
            let vehicle = "Spector \(ride.request.quote.fare.title)"
            ride.assignment = RideAssignment(driverName: "Omar", vehicle: vehicle, plate: "DEMO 042")
        }
        return try commit(ride)
    }

    func cancel(id: UUID) async throws -> Ride {
        guard var ride = rides[id] else { throw RideError.noRide }
        if ride.phase == .cancelled { return ride }
        guard ride.phase.canCancel else { throw RideError.invalidTransition }
        ride.phase = .cancelled
        ride.phaseChangedAt = Date()
        return try commit(ride)
    }

    func rate(id: UUID, stars: Int) async throws -> Ride {
        guard var ride = rides[id] else { throw RideError.noRide }
        guard ride.phase == .completed, (1...5).contains(stars) else { throw RideError.invalidTransition }
        ride.rating = stars; rides[id] = ride; return ride
    }
}
