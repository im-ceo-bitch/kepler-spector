import Foundation

/// UI policy is independent of SwiftUI. The presentation never enables a
/// purchase that the store has not validated for the exact draft and quote.
enum CheckoutAction: Equatable, Sendable {
    case chooseDestination, choosePickup, waiting, retryRoute, retryQuote, review, recover, blocked

    static func resolve(hasDestination: Bool, pickupConfirmed: Bool, connected: Bool,
                        busy: Bool, quoteLoading: Bool, routeLoading: Bool, routeUnavailable: Bool,
                        recoveryRequired: Bool, recovering: Bool, ready: Bool,
                        canBook: Bool, validDraft: Bool) -> Self {
        if recoveryRequired { return recovering ? .waiting : .recover }
        if busy || recovering || (connected && !ready) { return .waiting }
        if !hasDestination { return .chooseDestination }
        if !pickupConfirmed { return .choosePickup }
        if !validDraft { return .blocked }
        if connected && routeUnavailable { return .retryRoute }
        if quoteLoading || (connected && routeLoading) { return .waiting }
        return canBook ? .review : .retryQuote
    }

    var titleKey: String {
        switch self {
        case .chooseDestination: return "address.chooseDestination"
        case .choosePickup: return "backend.pickupRequired"
        case .waiting: return "booking.preparing"
        case .retryRoute: return "booking.retryRoute"
        case .retryQuote: return "booking.retryPrice"
        case .review: return "booking.review"
        case .recover: return "booking.checkOrder"
        case .blocked: return "booking.editRoute"
        }
    }
    var isBusy: Bool { self == .waiting }
    var allowsReview: Bool { self == .review }
    var enabled: Bool { self != .waiting }
}

enum ConfirmationAction: Equatable, Sendable {
    case submit, wait, showReplacement, retryQuote, retryRoute, recover, openRide, edit, closeExpired
    static func resolve(status: BookingReviewStatus, busy: Bool, recoveryRequired: Bool,
                        recovering: Bool, routeUnavailable: Bool, quoteLoading: Bool,
                        routeLoading: Bool, canBook: Bool, draftValid: Bool) -> Self {
        if busy || recovering { return .wait }
        if status == .alreadyBooked { return .openRide }
        if status == .connectionExpired { return .closeExpired }
        if recoveryRequired { return .recover }
        if !draftValid { return .edit }
        if routeUnavailable { return .retryRoute }
        if quoteLoading || routeLoading { return .wait }
        if status == .ready && canBook { return .submit }
        if canBook { return .showReplacement }
        if status == .changed { return .edit }
        return .retryQuote
    }
    var titleKey: String {
        switch self {
        case .submit: return "order.book"
        case .wait: return "booking.preparing"
        case .showReplacement: return "booking.reviewNewOffer"
        case .retryQuote: return "booking.retryPrice"
        case .retryRoute: return "booking.retryRoute"
        case .recover: return "booking.checkOrder"
        case .openRide: return "booking.openOrder"
        case .edit: return "booking.editRoute"
        case .closeExpired: return "common.back"
        }
    }
    var acceptsReviewedPrice: Bool { self == .submit }
}

/// A server-confirmed lifecycle is distinct from connectivity and from telemetry.
/// Stale information may be shown as last confirmed, never as a live assertion.
enum RideStatusFreshness: Equatable, Sendable {
    case local, current, stale
    static let maximumAge: TimeInterval = 120
    static func resolve(connected: Bool, confirmedAt: Date?, failed: Bool, now: Date) -> Self {
        guard connected else { return .local }
        guard !failed, let confirmedAt, confirmedAt <= now,
              now.timeIntervalSince(confirmedAt) < maximumAge else { return .stale }
        return .current
    }
    var permitsRemoteAction: Bool { self != .stale }
}

/// Capture the order identity when the user opens the cancellation sheet.
/// State and freshness must still be validated at the execution boundary.
struct RideCancellationIntent: Identifiable, Equatable, Sendable {
    let id: UUID
    let revision: Int?
    init(_ ride: Ride) {
        id = ride.id
        revision = ride.serverRevision
    }
    func permits(_ ride: Ride?, freshness: RideStatusFreshness, busy: Bool) -> Bool {
        guard !busy, freshness.permitsRemoteAction, let ride, ride.id == id, ride.serverRevision == revision else { return false }
        return ride.phase.canCancel
    }
}

enum RideCancellationResult: Equatable, Sendable {
    case cancelled, unavailable, reconcile
}

extension RidePhase {
    var presentationSymbol: String {
        switch self {
        case .searching: return "magnifyingglass"
        case .assigned: return "car.side.fill"
        case .arrived: return "mappin.circle.fill"
        case .inProgress: return "arrow.up.right"
        case .completed: return "checkmark"
        case .cancelled: return "xmark"
        }
    }
    var presentationDetailKey: String {
        switch self {
        case .searching: return "active.searchingDetail"
        case .assigned: return "active.assignedDetail"
        case .arrived: return "active.arrivedDetail"
        case .inProgress: return "active.inProgressDetail"
        case .completed: return "active.completedDetail"
        case .cancelled: return "active.cancelledDetail"
        }
    }
}
