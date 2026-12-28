import Foundation
import XCTest
@testable import Spector

/// Script the two mobile reads and the clock. A callback can invalidate the
/// generation or advance time at the exact point a response is delivered.
@MainActor
private final class EstimateScenario {
    enum Read { case preview, prices, retry }
    let draft = TripDraft(
        pickup: RidePlace(name: "A", point: .init(latitude: 24.700000, longitude: 46.680000)),
        destination: RidePlace(name: "B", point: .init(latitude: 24.700546, longitude: 46.680000)))
    var now = Date(timeIntervalSince1970: 1_800_000_000)
    var generation = UUID()
    var supported: [FareClass] = [.standard]
    private(set) var reads: [Read] = []
    var responding: ((Read) throws -> Void)?

    func route(meters: Double = 60.716, seconds: Double = 4, points: [GeoPoint]? = nil) -> RouteSummary {
        RouteSummary(coordinates: points ?? draft.places.map(\.point),
                     distanceMeters: meters, durationSeconds: seconds)
    }

    func quote(_ fare: FareClass = .standard, id: UUID = UUID(), ttl: TimeInterval = 60,
               meters: Double? = 61, seconds: Double? = 4, pickup: Int = 0,
               price: Int = 1900, currency: String = "SAR") -> FareQuote {
        FareQuote(id: id, fare: fare, total: Money(minorUnits: price, currency: currency),
                  pickupMinutes: pickup, expiresAt: now.addingTimeInterval(ttl),
                  serverDistanceMeters: meters, serverDrivingSeconds: seconds)
    }

    func fetch(_ first: RouteSummary, retry: RouteSummary? = nil,
               offers: [FareQuote], input: TripDraft? = nil) async throws -> JourneyEstimate {
        let requestID = generation
        let requestDraft = input ?? draft
        return try await JourneyEstimate.fetch(id: requestID, draft: requestDraft, supported: supported,
            isCurrent: { self.generation == requestID },
            route: { value in
                XCTAssertEqual(value, requestDraft)
                let step: Read = self.reads.isEmpty ? .preview : .retry
                self.reads.append(step)
                try self.responding?(step)
                if step == .preview { return first }
                guard self.reads.count == 3, let retry else {
                    XCTFail("Unexpected route retry")
                    throw RideError.serviceUnavailable
                }
                return retry
            }, quotes: { value in
                XCTAssertEqual(value, requestDraft)
                self.reads.append(.prices)
                try self.responding?(.prices)
                return offers
            }, now: { self.now })
    }
}

final class JourneyEstimateTests: XCTestCase {
    @MainActor
    func testExactServerRoundingAndCompleteBatchInAnyOrder() async throws {
        let s = EstimateScenario()
        s.supported = [.standard, .comfort, .business, .xl]
        let offers = s.supported.reversed().map { s.quote($0) }
        let route = s.route()
        let value = try await s.fetch(route, offers: offers)
        XCTAssertEqual(s.reads, [.preview, .prices])
        XCTAssertEqual(value.id, s.generation)
        XCTAssertEqual(value.draft, s.draft)
        XCTAssertEqual(value.route, route)
        XCTAssertEqual(value.offers, offers)
    }

    @MainActor
    func testDistanceRoundsUpEvenBelowHalfAMeter() async throws {
        let s = EstimateScenario()
        let route = s.route(meters: 60.1)
        let value = try await s.fetch(route, offers: [s.quote()])
        XCTAssertEqual(value.route, route)
        XCTAssertEqual(s.reads, [.preview, .prices])
    }

    @MainActor
    func testTrafficChangeReconcilesOnlyTheRoute() async throws {
        let s = EstimateScenario()
        let updated = s.route(seconds: 21)
        let quote = s.quote(seconds: 21)
        let value = try await s.fetch(s.route(), retry: updated, offers: [quote])
        XCTAssertEqual(value.route, updated)
        XCTAssertEqual(value.offers, [quote])
        XCTAssertEqual(s.reads, [.preview, .prices, .retry])
    }

    @MainActor
    func testPersistentDistanceOrTimeMismatchStopsAfterOneRetry() async throws {
        for quote in [EstimateScenario().quote(meters: 60), EstimateScenario().quote(seconds: 21)] {
            let s = EstimateScenario()
            do {
                _ = try await s.fetch(s.route(), retry: s.route(), offers: [quote])
                XCTFail("Contradictory route and quote were published")
            } catch RideError.incorrectQuote {}
            XCTAssertEqual(s.reads, [.preview, .prices, .retry])
        }
    }

    @MainActor
    func testInvalidDraftAndUnsupportedStopsDoNotStartReads() async throws {
        for input in [TripDraft(destination: nil), TripDraft(destination: .olaya), TripDraft(stops: [.airport])] {
            let s = EstimateScenario()
            do {
                _ = try await s.fetch(s.route(), offers: [s.quote()], input: input)
                XCTFail("Invalid journey was accepted")
            } catch RideError.invalidRoute {}
            XCTAssertTrue(s.reads.isEmpty)
        }
    }

    @MainActor
    func testUnusableRoadPreviewStopsBeforePrices() async throws {
        let fixture = EstimateScenario()
        let points = fixture.draft.places.map(\.point)
        let far = GeoPoint(latitude: 24.71, longitude: 46.68)
        let invalid = GeoPoint(latitude: .nan, longitude: 46.68)
        let previews = [
            fixture.route(points: [far, points[1]]), fixture.route(points: [points[0], far]),
            fixture.route(points: [points[0], invalid, points[1]]), fixture.route(points: [points[0]]),
            fixture.route(meters: 0, seconds: 0), fixture.route(meters: .infinity),
            fixture.route(seconds: 4.5), fixture.route(seconds: 0)
        ]
        for preview in previews {
            let s = EstimateScenario()
            do {
                _ = try await s.fetch(preview, offers: [s.quote()])
                XCTFail("Invalid road preview was accepted")
            } catch let failure as JourneyEstimate.RouteFailure {
                XCTAssertEqual(failure.reason, .invalidRoute)
            }
            XCTAssertEqual(s.reads, [.preview])
        }
    }

    @MainActor
    func testRouteFailureOnRetryPreservesReason() async throws {
        let s = EstimateScenario()
        s.responding = { if $0 == .retry { throw RideError.unauthorized } }
        do {
            _ = try await s.fetch(s.route(), retry: s.route(seconds: 21), offers: [s.quote(seconds: 21)])
            XCTFail("Route retry failed but a price was published")
        } catch let failure as JourneyEstimate.RouteFailure {
            XCTAssertEqual(failure.reason, .unauthorized)
        }
        XCTAssertEqual(s.reads, [.preview, .prices, .retry])
    }

    @MainActor
    func testMissingDuplicateUnexpectedAndInconsistentClassesNeverTriggerRepricing() async throws {
        let fixture = EstimateScenario()
        let standard = fixture.quote()
        let invalid: [[FareQuote]] = [
            [], [standard], [standard, fixture.quote(.business)],
            [standard, fixture.quote(), fixture.quote(.comfort)],
            [standard, fixture.quote(.comfort, id: standard.id)],
            [standard, fixture.quote(.comfort, meters: 62)],
            [standard, fixture.quote(.comfort, seconds: 21)]
        ]
        for offers in invalid {
            let s = EstimateScenario()
            s.supported = [.standard, .comfort]
            do {
                _ = try await s.fetch(s.route(seconds: 21), offers: offers)
                XCTFail("Invalid fare batch was accepted")
            } catch RideError.incorrectQuote {}
            XCTAssertEqual(s.reads, [.preview, .prices])
        }
    }

    @MainActor
    func testMalformedServerOfferIsRejected() async throws {
        let s = EstimateScenario()
        let zeroID = try XCTUnwrap(UUID(uuidString: "00000000-0000-0000-0000-000000000000"))
        let malformed = [
            s.quote(id: zeroID), s.quote(ttl: .infinity), s.quote(pickup: 4), s.quote(price: -1),
            s.quote(currency: "USD"), s.quote(meters: nil), s.quote(seconds: nil),
            s.quote(meters: .nan), s.quote(meters: 60.716), s.quote(seconds: 4.5),
            s.quote(seconds: 0), s.quote(meters: 0), s.quote(.electric)
        ]
        for quote in malformed {
            XCTAssertThrowsError(try JourneyEstimate.validate([quote], supported: [quote.fare])) {
                XCTAssertEqual($0 as? RideError, .incorrectQuote)
            }
        }
    }

    @MainActor
    func testStaleGenerationAtEachResponseCannotPublishEvenForSameDraft() async throws {
        for boundary: EstimateScenario.Read in [.preview, .prices, .retry] {
            let s = EstimateScenario()
            s.responding = { [unowned s] step in
                if step == boundary { s.generation = UUID() }
            }
            do {
                _ = try await s.fetch(s.route(), retry: s.route(seconds: 21), offers: [s.quote(seconds: 21)])
                XCTFail("Stale generation was accepted")
            } catch is CancellationError {}
            XCTAssertEqual(s.reads.last, boundary)
        }
    }

    @MainActor
    func testTaskCancelledInsideRetryCannotPublishEvenWhenServiceReturnsNormally() async throws {
        let s = EstimateScenario()
        s.responding = { step in
            if step == .retry { withUnsafeCurrentTask { $0?.cancel() } }
        }
        let request = Task { @MainActor in
            try await s.fetch(s.route(), retry: s.route(seconds: 21), offers: [s.quote(seconds: 21)])
        }
        do {
            _ = try await request.value
            XCTFail("Cancelled retry published its result")
        } catch is CancellationError {}
        XCTAssertEqual(s.reads, [.preview, .prices, .retry])
    }

    @MainActor
    func testExpiredBatchDoesNotRetryAndExpiryDuringRetryDoesNotPublish() async throws {
        for boundary: EstimateScenario.Read in [.prices, .retry] {
            let s = EstimateScenario()
            let offer = s.quote(ttl: 10, seconds: 21)
            s.responding = { [unowned s] step in
                if step == boundary { s.now = offer.expiresAt }
            }
            do {
                _ = try await s.fetch(s.route(), retry: s.route(seconds: 21), offers: [offer])
                XCTFail("Price survived its exact expiration boundary")
            } catch RideError.expiredQuote {}
            XCTAssertEqual(s.reads.last, boundary)
        }
    }

    @MainActor
    func testMixedDeadlinesDropOnlyExpiredClassesWithoutChangingIdentity() async throws {
        let s = EstimateScenario()
        s.supported = [.standard, .comfort]
        let short = s.quote(ttl: 10)
        let long = s.quote(.comfort, ttl: 900)
        let batch = try await s.fetch(s.route(), offers: [long, short])
        XCTAssertEqual(batch.deadline, short.expiresAt)
        XCTAssertEqual(batch.live(at: short.expiresAt.addingTimeInterval(-0.001)), [long, short])
        let remaining = try XCTUnwrap(batch.removingExpired(at: short.expiresAt))
        XCTAssertEqual(remaining.id, batch.id)
        XCTAssertEqual(remaining.draft, batch.draft)
        XCTAssertEqual(remaining.route, batch.route)
        XCTAssertEqual(remaining.offers, [long])
        XCTAssertEqual(remaining.deadline, long.expiresAt)
        XCTAssertNil(remaining.removingExpired(at: long.expiresAt))
    }

    @MainActor
    func testReviewRequiresSameEstimateEvenWhenQuoteIsIdentical() async throws {
        let s = EstimateScenario()
        let offer = s.quote()
        let batch = try await s.fetch(s.route(), offers: [offer])
        let review = BookingReview(draft: batch.draft, quote: offer, payment: .cash, preferences: [],
                                   route: batch.route, estimateID: batch.id)
        func status(_ id: UUID?) -> BookingReviewStatus {
            BookingReviewStatus.validate(review: review, draft: batch.draft, quote: offer,
                quoteDraft: batch.draft, payment: .cash, preferences: [], rideExists: false,
                busy: false, refreshing: false, now: s.now, estimateID: id)
        }
        XCTAssertEqual(status(batch.id), .ready)
        XCTAssertEqual(status(UUID()), .changed)
        XCTAssertEqual(status(nil), .changed)
    }
}
