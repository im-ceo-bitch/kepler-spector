import Foundation

enum AddressTarget: Hashable { case pickup, destination, newStop, stop(Int), saved }

enum BookingSubmissionResult: Equatable { case booked, recheck, failed(String) }

/// The price and order details the passenger actually reviewed. No driver
/// dispatch or price is inferred by the client.
struct BookingReview: Equatable, Sendable {
    let draft: TripDraft
    let quote: FareQuote
    let payment: PaymentMethod
    let preferences: Set<RidePreference>
    let route: RouteSummary?
    let estimateID: UUID?

    init(draft: TripDraft, quote: FareQuote, payment: PaymentMethod, preferences: Set<RidePreference>,
         route: RouteSummary?, estimateID: UUID? = nil) {
        self.draft = draft
        self.quote = quote
        self.payment = payment
        self.preferences = preferences
        self.route = route
        self.estimateID = estimateID
    }

    func request(idempotencyKey: UUID) -> BookingRequest {
        BookingRequest(idempotencyKey: idempotencyKey, draft: draft, quote: quote,
                       payment: payment, preferences: preferences)
    }
}

enum BookingReviewStatus: Equatable {
    case ready, submitting, alreadyBooked, missingQuote, expired, changed, connectionExpired

    var titleKey: String {
        switch self {
        case .ready: return "booking.ready"
        case .submitting: return "booking.submitting"
        case .alreadyBooked: return "booking.alreadyBooked"
        case .missingQuote: return "booking.priceUnavailable"
        case .expired: return "booking.priceExpired"
        case .changed: return "booking.detailsChanged"
        case .connectionExpired: return "backend.pairingExpired"
        }
    }

    static func validate(
        review: BookingReview, draft: TripDraft, quote: FareQuote?, quoteDraft: TripDraft?,
        payment: PaymentMethod, preferences: Set<RidePreference>, rideExists: Bool,
        busy: Bool, refreshing: Bool, now: Date = Date(), estimateID: UUID? = nil
    ) -> Self {
        if rideExists { return .alreadyBooked }
        if busy { return .submitting }
        guard draft == review.draft, payment == review.payment, preferences == review.preferences,
              draft.isValid else { return .changed }
        if review.quote.expiresAt <= now { return .expired }
        guard !refreshing, quoteDraft == draft, let quote else { return .missingQuote }
        guard estimateID == review.estimateID, quote == review.quote else { return .changed }
        return quote.expiresAt > now ? .ready : .expired
    }
}

/// A draft can be incomplete (no destination yet), but every committed point
/// must be valid and unique. Invalid selections do not overwrite a good route.
enum DraftAddressEdit: Equatable {
    case pickup, destination, appendStop, replaceStop(Int), removeStop(Int), reverse
}

enum DraftEditError: Error, Equatable {
    case invalidPoint, duplicatePoint, stopLimit, missingDestination, invalidIndex, unavailable, alreadySaved

    var titleKey: String {
        switch self {
        case .invalidPoint: return "booking.invalidPoint"
        case .duplicatePoint: return "booking.duplicatePoint"
        case .stopLimit: return "booking.stopLimit"
        case .missingDestination: return "booking.destinationRequired"
        case .invalidIndex, .unavailable: return "booking.editUnavailable"
        case .alreadySaved: return "booking.alreadySaved"
        }
    }
}

extension TripDraft {
    func editing(_ edit: DraftAddressEdit, place: RidePlace? = nil, pickupConfirmed: Bool = true) throws -> TripDraft {
        var candidate = self
        switch edit {
        case .pickup:
            guard let place, place.point.isValid else { throw DraftEditError.invalidPoint }
            candidate.pickup = place
        case .destination:
            guard let place, place.point.isValid else { throw DraftEditError.invalidPoint }
            candidate.destination = place
        case .appendStop:
            guard candidate.destination != nil else { throw DraftEditError.missingDestination }
            guard candidate.stops.count < 3 else { throw DraftEditError.stopLimit }
            guard let place, place.point.isValid else { throw DraftEditError.invalidPoint }
            candidate.stops.append(place)
        case .replaceStop(let index):
            guard candidate.stops.indices.contains(index) else { throw DraftEditError.invalidIndex }
            guard let place, place.point.isValid else { throw DraftEditError.invalidPoint }
            candidate.stops[index] = place
        case .removeStop(let index):
            guard candidate.stops.indices.contains(index) else { throw DraftEditError.invalidIndex }
            candidate.stops.remove(at: index)
        case .reverse:
            guard let end = candidate.destination else { throw DraftEditError.missingDestination }
            let start = candidate.pickup
            candidate.pickup = end
            candidate.destination = start
            candidate.stops.reverse()
        }
        let points = candidate.places.map(\.point)
        guard points.allSatisfy(\.isValid) else { throw DraftEditError.invalidPoint }
        // The release center is only a camera seed while A is unconfirmed.
        // It must never prevent choosing B first. Validate both when A is set.
        if edit == .destination && !pickupConfirmed && candidate.stops.isEmpty { return candidate }
        guard candidate.hasDistinctPoints else { throw DraftEditError.duplicatePoint }
        return candidate
    }
}
