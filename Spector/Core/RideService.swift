import Foundation

/// The only boundary for pricing, fulfillment and trip lifecycle. No production
/// prices or dispatch decisions are calculated in view code.
protocol RideService: Sendable {
    func quotes(for draft: TripDraft) async throws -> [FareQuote]
    func book(_ request: BookingRequest) async throws -> Ride
    func cancel(id: UUID) async throws -> Ride
    func status(id: UUID) async throws -> Ride
    func rate(id: UUID, stars: Int) async throws -> Ride
}

/// Additional actions available exclusively in the local sandbox. A production
/// implementation must never expose passenger-driven lifecycle transitions.
protocol DemoRideControlling: RideService {
    func advance(id: UUID) async throws -> Ride
}

actor DemoRideService: DemoRideControlling {
    private var issuedQuotes: [UUID: (FareQuote, TripDraft)] = [:]
    private var rides: [UUID: Ride] = [:]
    private var requestIndex: [UUID: UUID] = [:]

    func quotes(for draft: TripDraft) async throws -> [FareQuote] {
        guard draft.isValid else { throw RideError.invalidRoute }
        issuedQuotes = issuedQuotes.filter { !$0.value.0.isExpired }
        let expires = Date().addingTimeInterval(300)
        let fixtures: [(FareClass, Int, Int)] = [(.standard, 1800, 3), (.comfort, 2400, 4), (.business, 3900, 5)]
        return fixtures.map { item in
            let quote = FareQuote(id: UUID(), fare: item.0, total: Money(minorUnits: item.1 + draft.stops.count * 500, currency: "SAR"), pickupMinutes: item.2, expiresAt: expires)
            issuedQuotes[quote.id] = (quote, draft)
            return quote
        }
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
        rides[ride.id] = ride
        requestIndex[request.idempotencyKey] = ride.id
        return ride
    }

    func status(id: UUID) async throws -> Ride {
        guard let ride = rides[id] else { throw RideError.noRide }; return ride
    }

    func advance(id: UUID) async throws -> Ride {
        guard var ride = rides[id] else { throw RideError.noRide }
        guard let next = ride.phase.demoNext else { throw RideError.invalidTransition }
        ride.phase = next; rides[id] = ride; return ride
    }

    func cancel(id: UUID) async throws -> Ride {
        guard var ride = rides[id] else { throw RideError.noRide }
        if ride.phase == .cancelled { return ride }
        guard !ride.phase.isTerminal, ride.phase != .inProgress else { throw RideError.invalidTransition }
        ride.phase = .cancelled; rides[id] = ride; return ride
    }

    func rate(id: UUID, stars: Int) async throws -> Ride {
        guard var ride = rides[id] else { throw RideError.noRide }
        guard ride.phase == .completed, (1...5).contains(stars) else { throw RideError.invalidTransition }
        ride.rating = stars; rides[id] = ride; return ride
    }
}
