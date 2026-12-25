import XCTest
@testable import Spector

final class TripPresentationTests: XCTestCase {
    func testCheckoutNeverReviewsWithoutCurrentUsableOffer() {
        func action(pickup: Bool = true, canBook: Bool = false, recovery: Bool = false,
                    preparing: Bool = false, routeFailed: Bool = false,
                    routeLoading: Bool = false, quoteLoading: Bool = false) -> CheckoutAction {
            CheckoutAction.resolve(hasDestination: true, pickupConfirmed: pickup, connected: true,
                busy: false, quoteLoading: quoteLoading, routeLoading: routeLoading,
                routeUnavailable: routeFailed, recoveryRequired: recovery, recovering: preparing,
                ready: true, canBook: canBook, validDraft: true)
        }
        XCTAssertEqual(action(pickup: false, canBook: true), .choosePickup)
        XCTAssertEqual(action(routeFailed: true), .retryRoute)
        XCTAssertEqual(action(routeLoading: true, canBook: true), .waiting)
        XCTAssertEqual(action(quoteLoading: true, canBook: true), .waiting)
        XCTAssertEqual(action(), .retryQuote)
        XCTAssertEqual(action(canBook: true), .review)
        XCTAssertEqual(action(canBook: true, recovery: true), .recover)
        XCTAssertEqual(action(recovery: true, preparing: true), .waiting)
    }

    func testReplacementAndRecoveryAreNotSubmissions() {
        func action(_ status: BookingReviewStatus, canBook: Bool = true,
                    busy: Bool = false, recover: Bool = false, loading: Bool = false) -> ConfirmationAction {
            ConfirmationAction.resolve(status: status, busy: busy, recoveryRequired: recover,
                recovering: false, routeUnavailable: false, quoteLoading: loading,
                routeLoading: false, canBook: canBook, draftValid: true)
        }
        XCTAssertEqual(action(.ready), .submit)
        XCTAssertEqual(action(.expired), .showReplacement)
        XCTAssertEqual(action(.changed), .showReplacement)
        XCTAssertEqual(action(.expired, canBook: false), .retryQuote)
        XCTAssertEqual(action(.ready, recover: true), .recover)
        XCTAssertEqual(action(.ready, busy: true), .wait)
        XCTAssertEqual(action(.ready, loading: true), .wait)
        XCTAssertEqual(action(.alreadyBooked), .openRide)
        XCTAssertEqual(action(.connectionExpired), .closeExpired)
        XCTAssertFalse(action(.changed).acceptsReviewedPrice)
        XCTAssertFalse(action(.ready, recover: true).acceptsReviewedPrice)
    }

    func testStatusAgeAndCancellationIdentity() {
        let now = Date()
        XCTAssertEqual(RideStatusFreshness.resolve(connected: false, confirmedAt: nil, failed: false, now: now), .local)
        XCTAssertEqual(RideStatusFreshness.resolve(connected: true, confirmedAt: nil, failed: false, now: now), .stale)
        XCTAssertEqual(RideStatusFreshness.resolve(connected: true, confirmedAt: now.addingTimeInterval(-119), failed: false, now: now), .current)
        XCTAssertEqual(RideStatusFreshness.resolve(connected: true, confirmedAt: now.addingTimeInterval(-120), failed: false, now: now), .stale)
        XCTAssertEqual(RideStatusFreshness.resolve(connected: true, confirmedAt: now, failed: true, now: now), .stale)
        XCTAssertEqual(RideStatusFreshness.resolve(connected: true, confirmedAt: now.addingTimeInterval(1), failed: false, now: now), .stale)

        let draft = TripDraft()
        let quote = FareQuote(id: UUID(), fare: .comfort, total: Money(minorUnits: 1800, currency: "SAR"),
                              pickupMinutes: 4, expiresAt: now.addingTimeInterval(300))
        let request = BookingRequest(idempotencyKey: UUID(), draft: draft, quote: quote, payment: .cash, preferences: [])
        var ride = Ride(id: UUID(), request: request, phase: .searching, createdAt: now)
        let intent = RideCancellationIntent(ride)
        XCTAssertTrue(intent.permits(ride, freshness: .current, busy: false))
        XCTAssertFalse(intent.permits(ride, freshness: .stale, busy: false))
        XCTAssertFalse(intent.permits(ride, freshness: .current, busy: true))
        XCTAssertFalse(intent.permits(nil, freshness: .current, busy: false))
        XCTAssertFalse(intent.permits(Ride(id: UUID(), request: request, phase: .searching, createdAt: now), freshness: .current, busy: false))
        ride.phase = .arrived
        XCTAssertTrue(intent.permits(ride, freshness: .current, busy: false))
        ride.phase = .inProgress
        XCTAssertFalse(intent.permits(ride, freshness: .current, busy: false))
        ride.phase = .cancelled
        XCTAssertFalse(intent.permits(ride, freshness: .current, busy: false))
    }
}
