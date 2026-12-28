import XCTest
@testable import Spector

final class RideServiceTests: XCTestCase {
    func testDemoQuotesAreFixturesAndStopUpdatesAreExplicit() async throws {
        let service = DemoRideService()
        let draft = TripDraft()
        let quotes = try await service.quotes(for: draft)
        XCTAssertEqual(quotes.map(\.fare), [.standard, .comfort, .business, .xl, .electric])
        XCTAssertEqual(quotes.map(\.total.minorUnits), [1800, 2400, 3900, 3200, 2700])
        XCTAssertEqual(quotes.map(\.pickupMinutes), [3, 4, 5, 6, 7])
        var withStop = draft; withStop.stops = [.kafd]
        let stopQuotes = try await service.quotes(for: withStop)
        XCTAssertEqual(stopQuotes.map(\.total.minorUnits), [2300, 2900, 4400, 3700, 3200])
    }

    func testEveryClassReachesAssignmentAndCanBeCancelled() async throws {
        let service = DemoRideService()
        let draft = TripDraft(destination: .airport)
        let offers = try await service.quotes(for: draft)
        for fare in FareClass.demoFares {
            let quote = try XCTUnwrap(offers.first { $0.fare == fare })
            let review = BookingReview(draft: draft, quote: quote, payment: .cash, preferences: [.luggage], route: nil)
            let ride = try await service.book(review.request(idempotencyKey: UUID()))
            let assigned = try await service.advance(id: ride.id)
            XCTAssertEqual(assigned.assignment?.vehicle, "Spector \(fare.title)")
            XCTAssertEqual(assigned.request.quote, quote)
            let restored = try JSONDecoder().decode(Ride.self, from: JSONEncoder().encode(assigned))
            XCTAssertEqual(restored, assigned)
            let cancelled = try await service.cancel(id: ride.id)
            XCTAssertEqual(cancelled.phase, .cancelled)
        }
    }

    func testPreviewQuotesCannotBeSubmitted() async throws {
        let service = DemoRideService()
        let draft = TripDraft()
        let previewOffers = DemoRideService.sampleQuotes(for: draft, expiresAt: Date().addingTimeInterval(300))
        let quote = try XCTUnwrap(previewOffers.first { $0.fare == .xl })
        do {
            _ = try await service.book(.init(idempotencyKey: UUID(), draft: draft, quote: quote,
                                             payment: .cash, preferences: []))
            XCTFail("Unregistered preview quote accepted")
        } catch RideError.incorrectQuote {}
    }
    func testBookingReplayDoesNotCreateDuplicate() async throws {
        let service = DemoRideService(), draft = TripDraft()
        let quote = (try await service.quotes(for: draft))[0]
        let request = BookingRequest(idempotencyKey: UUID(), draft: draft, quote: quote, payment: .cash, preferences: [])
        let first = try await service.book(request)
        let second = try await service.book(request)
        XCTAssertEqual(first.id, second.id)
        XCTAssertEqual(first.phase, .searching)
        let changed = BookingRequest(idempotencyKey: request.idempotencyKey, draft: draft, quote: quote, payment: .demoCard, preferences: [])
        do { _ = try await service.book(changed); XCTFail("Idempotency conflict expected") } catch RideError.conflict {} catch { XCTFail("Unexpected error: \(error)") }
    }
    func testQuoteCannotBeUsedForDifferentRoute() async throws {
        let service = DemoRideService(), draft = TripDraft()
        let quotes = try await service.quotes(for: draft)
        var changed = draft; changed.destination = .airport
        let request = BookingRequest(idempotencyKey: UUID(), draft: changed, quote: quotes[0], payment: .cash, preferences: [])
        do { _ = try await service.book(request); XCTFail("Wrong route should fail") } catch RideError.incorrectQuote {} catch { XCTFail("Unexpected error: \(error)") }
    }
    func testExpiredQuoteRejected() async throws {
        let service = DemoRideService(), draft = TripDraft()
        let quote = FareQuote(id: UUID(), fare: .comfort, total: Money(minorUnits: 2400, currency: "SAR"), pickupMinutes: 4, expiresAt: Date(timeIntervalSince1970: 0))
        let request = BookingRequest(idempotencyKey: UUID(), draft: draft, quote: quote, payment: .cash, preferences: [])
        do { _ = try await service.book(request); XCTFail("Expired quote should fail") } catch RideError.expiredQuote {} catch { XCTFail("Unexpected error: \(error)") }
    }
    func testInvalidDraftRejected() async throws {
        let service = DemoRideService()
        var draft = TripDraft(); draft.destination = draft.pickup
        XCTAssertFalse(draft.isValid)
        do { _ = try await service.quotes(for: draft); XCTFail("Invalid route expected") } catch RideError.invalidRoute {} catch { XCTFail("Unexpected error: \(error)") }
    }
    func testLifecycleAndRating() async throws {
        let service = DemoRideService(), draft = TripDraft()
        let quote = (try await service.quotes(for: draft))[1]
        var ride = try await service.book(.init(idempotencyKey: UUID(), draft: draft, quote: quote, payment: .cash, preferences: [.quiet]))
        for phase in [RidePhase.assigned, .arrived, .inProgress, .completed] {
            ride = try await service.advance(id: ride.id); XCTAssertEqual(ride.phase, phase)
        }
        let rated = try await service.rate(id: ride.id, stars: 5); XCTAssertEqual(rated.rating, 5)
        do { _ = try await service.advance(id: ride.id); XCTFail("Terminal ride must stay terminal") } catch RideError.invalidTransition {} catch { XCTFail("Unexpected error: \(error)") }
    }
    func testCancelIsIdempotentAndAllowsNextRide() async throws {
        let service = DemoRideService(), draft = TripDraft()
        let quote = (try await service.quotes(for: draft))[1]
        let request = BookingRequest(idempotencyKey: UUID(), draft: draft, quote: quote, payment: .cash, preferences: [])
        let ride = try await service.book(request)
        let cancelled = try await service.cancel(id: ride.id); XCTAssertEqual(cancelled.phase, .cancelled)
        let replay = try await service.cancel(id: ride.id); XCTAssertEqual(replay.id, cancelled.id)
        let next = try await service.book(.init(idempotencyKey: UUID(), draft: draft, quote: quote, payment: .cash, preferences: []))
        XCTAssertNotEqual(next.id, ride.id)
    }
}
