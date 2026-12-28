import XCTest
import UIKit
@testable import Spector

final class BookingReviewTests: XCTestCase {
    private let now = Date(timeIntervalSince1970: 1_000)
    private var draft: TripDraft { TripDraft() }

    private func quote(_ expiry: Date, price: Int = 2400) -> FareQuote {
        FareQuote(id: UUID(), fare: .comfort, total: Money(minorUnits: price, currency: "SAR"),
                  pickupMinutes: 4, expiresAt: expiry)
    }

    private func snapshot() -> BookingReview {
        BookingReview(draft: draft, quote: quote(now.addingTimeInterval(60)), payment: .cash,
                      preferences: [.quiet], route: nil)
    }

    private func status(_ review: BookingReview, draft: TripDraft? = nil, quote: FareQuote? = nil,
                        payment: PaymentMethod? = nil, preferences: Set<RidePreference>? = nil,
                        busy: Bool = false, refreshing: Bool = false, active: Bool = false,
                        at: Date? = nil) -> BookingReviewStatus {
        BookingReviewStatus.validate(review: review, draft: draft ?? review.draft,
            quote: quote ?? review.quote, quoteDraft: review.draft, payment: payment ?? review.payment,
            preferences: preferences ?? review.preferences, rideExists: active, busy: busy,
            refreshing: refreshing, now: at ?? now)
    }

    func testReviewedOfferAndExpirationBoundary() {
        let review = snapshot()
        XCTAssertEqual(status(review), .ready)
        XCTAssertEqual(status(review, at: review.quote.expiresAt), .expired)
    }

    func testNewOfferCannotBeSilentlySubstituted() {
        let review = snapshot()
        XCTAssertEqual(status(review, quote: quote(now.addingTimeInterval(90), price: 2400)), .changed)
        XCTAssertEqual(status(review, quote: quote(now.addingTimeInterval(90), price: 3000)), .changed)
    }

    func testChangedRoutePaymentAndPreferencesRequireReview() throws {
        let review = snapshot()
        let changed = try review.draft.editing(.destination, place: .airport)
        XCTAssertEqual(status(review, draft: changed), .changed)
        XCTAssertEqual(status(review, payment: .demoCard), .changed)
        XCTAssertEqual(status(review, preferences: [.pet]), .changed)
    }

    func testBusyRefreshingAndAlreadyBooked() {
        let review = snapshot()
        XCTAssertEqual(status(review, busy: true), .submitting)
        XCTAssertEqual(status(review, refreshing: true), .missingQuote)
        XCTAssertEqual(status(review, active: true), .alreadyBooked)
        XCTAssertEqual(BookingReviewStatus.validate(review: review, draft: review.draft, quote: nil,
            quoteDraft: nil, payment: review.payment, preferences: review.preferences,
            rideExists: false, busy: false, refreshing: false, now: now), .missingQuote)
    }

    func testRequestUsesReviewedSnapshotExactly() {
        let review = snapshot(), key = UUID()
        let request = review.request(idempotencyKey: key)
        XCTAssertEqual(request.idempotencyKey, key)
        XCTAssertEqual(request.draft, review.draft)
        XCTAssertEqual(request.quote, review.quote)
        XCTAssertEqual(request.payment, review.payment)
        XCTAssertEqual(request.preferences, review.preferences)
    }

    func testRouteEditsRejectDuplicatesAndInvalidCoordinates() throws {
        let original = draft
        XCTAssertThrowsError(try original.editing(.destination, place: original.pickup)) {
            XCTAssertEqual($0 as? DraftEditError, .duplicatePoint)
        }
        let invalid = RidePlace(name: "Invalid", point: GeoPoint(latitude: 100, longitude: 0))
        XCTAssertThrowsError(try original.editing(.pickup, place: invalid))
        XCTAssertEqual(original, draft)
    }

    func testStopLimitsAndOrderOnReversal() throws {
        let extra = RidePlace(name: "Third", point: GeoPoint(latitude: 24.8, longitude: 46.7))
        let value = try draft.editing(.appendStop, place: .airport)
            .editing(.appendStop, place: .kafd).editing(.appendStop, place: extra)
        XCTAssertThrowsError(try value.editing(.appendStop, place: .olaya)) {
            XCTAssertEqual($0 as? DraftEditError, .stopLimit)
        }
        let reverse = try value.editing(.reverse)
        XCTAssertEqual(reverse.places, Array(value.places.reversed()))
        XCTAssertTrue(reverse.isValid)
        XCTAssertEqual(try reverse.editing(.removeStop(0)).stops.count, 2)
    }

    @MainActor
    func testDistinctVehicleArtworkIsBundled() {
        let names = FareClass.allCases.map(\.image)
        XCTAssertEqual(Set(names).count, FareClass.allCases.count)
        for name in Set(names + FareClass.allCases.map(\.detailImage)) {
            XCTAssertNotNil(UIImage(named: name), name)
        }
    }

    func testHomeClassesHaveLocalizedCapacityAndFeatures() throws {
        XCTAssertEqual(FareClass.allCases.map(\.title), ["Standard", "Comfort", "Business", "XL", "Electric", "Premium"])
        XCTAssertEqual(FareClass.allCases.map(\.seatCount), [4, 4, 4, 6, 4, 4])
        XCTAssertEqual(FareClass.xl.seatTitleKey, "fare.sixSeats")
        for code in ["en", "ru", "ar"] {
            let path = try XCTUnwrap(Bundle.main.path(forResource: code, ofType: "lproj"))
            let translations = try XCTUnwrap(Bundle(path: path))
            for fare in FareClass.allCases {
                for key in fare.featureKeys + [fare.descriptionKey, fare.seatTitleKey] {
                    let localized = translations.localizedString(forKey: key, value: nil, table: nil)
                    XCTAssertNotEqual(localized, key, "\(code) · \(key)")
                    XCTAssertFalse(localized.isEmpty)
                }
            }
        }
    }
}
