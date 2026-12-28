import Foundation
import XCTest
@testable import Spector

final class RideSyncTests: XCTestCase {
    private let created = Date(timeIntervalSince1970: 1_800_000_000)

    private func ride(_ phase: RidePhase = .assigned, revision: Int? = 2) -> Ride {
        let quote = FareQuote(id: UUID(), fare: .comfort, total: .init(minorUnits: 1800, currency: "SAR"),
                              pickupMinutes: 0, expiresAt: created.addingTimeInterval(60))
        let request = BookingRequest(idempotencyKey: UUID(), draft: TripDraft(), quote: quote,
                                     payment: .cash, preferences: [])
        return Ride(id: UUID(), request: request, phase: phase, createdAt: created,
                    phaseChangedAt: created.addingTimeInterval(5), serverRevision: revision)
    }

    private func fix(_ seconds: TimeInterval) -> RideTelemetry {
        RideTelemetry(recordedAt: created.addingTimeInterval(seconds), point: RidePlace.olaya.point,
                      estimatedArrival: nil)
    }

    func testHigherRevisionCannotReplaceCreationTime() {
        let current = ride()
        let other = Ride(id: current.id, request: current.request, phase: .assigned,
                         createdAt: created.addingTimeInterval(1), phaseChangedAt: current.phaseChangedAt,
                         serverRevision: 3)
        XCTAssertFalse(current.accepts(other))
    }

    func testRevisionAndTransitionTimeMustBothBeMonotonic() {
        let current = ride(revision: 3)
        var next = current
        next.serverRevision = 2
        next.phaseChangedAt = created.addingTimeInterval(6)
        XCTAssertFalse(current.accepts(next))
        next.phase = .arrived
        next.serverRevision = 4
        next.phaseChangedAt = created.addingTimeInterval(4)
        XCTAssertFalse(current.accepts(next))
        next.phaseChangedAt = current.phaseChangedAt
        XCTAssertTrue(current.accepts(next))
    }

    func testSameRevisionCannotChangePhaseOrTransitionTime() {
        let current = ride()
        var next = current
        next.phase = .arrived
        XCTAssertFalse(current.accepts(next))
        next.phase = current.phase
        next.phaseChangedAt = created.addingTimeInterval(6)
        XCTAssertFalse(current.accepts(next))
    }

    func testSameRevisionAllowsNewFixButRejectsOlderOne() {
        var current = ride()
        current.telemetry = fix(9)
        var next = current
        XCTAssertTrue(current.accepts(next))
        next.telemetry = fix(10)
        XCTAssertTrue(current.accepts(next))
        next.telemetry = fix(8)
        XCTAssertFalse(current.accepts(next))
    }

    func testLosingGPSDoesNotInvalidateConfirmedRideState() {
        var current = ride()
        current.telemetry = fix(9)
        var next = current
        next.telemetry = nil
        XCTAssertTrue(current.accepts(next))
    }

    func testOperatorCanReleaseVehicleEvenAfterArrival() {
        for current in [ride(), ride(.arrived, revision: 4)] {
            var released = current
            released.phase = .searching
            released.serverRevision = current.serverRevision.map { $0 + 1 }
            released.phaseChangedAt = created.addingTimeInterval(10)
            XCTAssertTrue(current.accepts(released))
            XCTAssertFalse(released.accepts(current))
        }
    }

    func testSkippedReleaseAndReassignmentCanStartAnotherGPSTimeline() {
        var current = ride()
        current.telemetry = fix(12)
        var reassigned = current
        reassigned.serverRevision = 4
        reassigned.phaseChangedAt = created.addingTimeInterval(8)
        reassigned.telemetry = fix(9)
        XCTAssertTrue(current.accepts(reassigned))
    }

    func testInProgressOnlyAcceptsSameRevisionUpdatesOrClosure() {
        let current = ride(.inProgress, revision: 5)
        var next = current
        next.telemetry = fix(9)
        XCTAssertTrue(current.accepts(next))
        next.telemetry = nil
        next.serverRevision = 6
        next.phaseChangedAt = created.addingTimeInterval(10)
        for phase in RidePhase.allCases {
            next.phase = phase
            XCTAssertEqual(current.accepts(next), phase.isTerminal, phase.rawValue)
        }
    }

    func testTerminalRevisionCannotAdvanceOrReopen() {
        for phase in [RidePhase.completed, .cancelled] {
            let current = ride(phase, revision: 6)
            XCTAssertTrue(current.accepts(current))
            var next = current
            next.serverRevision = 7
            for candidate in RidePhase.allCases {
                next.phase = candidate
                XCTAssertFalse(current.accepts(next), candidate.rawValue)
            }
        }
    }

    func testDemoStillAllowsForwardProgressButNotRemoteRelease() {
        let current = ride(revision: nil)
        var next = current
        next.phase = .arrived
        XCTAssertTrue(current.accepts(next))
        next.phase = .searching
        XCTAssertFalse(current.accepts(next))
        next.phase = .assigned
        next.serverRevision = 2
        XCTAssertFalse(current.accepts(next))
        XCTAssertFalse(next.accepts(current))
    }

    func testCancellationSheetSurvivesGPSChangeButNotReassignment() {
        let current = ride()
        let intent = RideCancellationIntent(current)
        var next = current
        next.telemetry = fix(9)
        XCTAssertTrue(intent.permits(next, freshness: .current, busy: false))
        next.serverRevision = 4
        XCTAssertFalse(intent.permits(next, freshness: .current, busy: false))
        XCTAssertTrue(RideCancellationIntent(next).permits(next, freshness: .current, busy: false))
    }

    func testFreshIntentStillRequiresConfirmedAndIdleRide() {
        let current = ride(.arrived, revision: 4)
        let intent = RideCancellationIntent(current)
        XCTAssertTrue(intent.permits(current, freshness: .current, busy: false))
        XCTAssertFalse(intent.permits(current, freshness: .stale, busy: false))
        XCTAssertFalse(intent.permits(current, freshness: .current, busy: true))
    }

    func testLocalCancellationRemainsBoundToRideWithoutServerRevision() {
        let current = ride(.searching, revision: nil)
        let intent = RideCancellationIntent(current)
        var next = current
        next.phase = .arrived
        XCTAssertTrue(intent.permits(next, freshness: .local, busy: false))
        next.phase = .inProgress
        XCTAssertFalse(intent.permits(next, freshness: .local, busy: false))
    }

    // The status payload can contain a GPS fix recorded before the current
    // vehicle or leg was confirmed. Keep the order even if the fix is unusable.
    private func status(_ state: String, revision: Int, fixOffsetMS: Int64) throws -> Ride {
        let updated: Int64 = 1_800_000_005_000
        let payload: [String: Any] = [
            "id": UUID().uuidString, "booking_id": UUID().uuidString,
            "state": state, "revision": revision,
            "created_at_ms": updated - 5_000, "updated_at_ms": updated,
            "pickup": ["lat": 24.70, "lon": 46.6705], "dropoff": ["lat": 24.70, "lon": 46.6718],
            "quote": ["id": UUID().uuidString, "service_class": "comfort", "total_halalas": 1800,
                      "currency": "SAR", "expires_at_ms": updated + 60_000,
                      "distance_m": 150, "driving_seconds": 20] as [String: Any],
            "telemetry": ["recorded_at_ms": updated + fixOffsetMS,
                          "coordinate": ["lat": 24.70, "lon": 46.6707],
                          "estimated_arrival_at_ms": updated + 30_000] as [String: Any]
        ]
        let body = try JSONSerialization.data(withJSONObject: payload)
        return try JSONDecoder().decode(PassengerRideDTO.self, from: body).ride(request: nil)
    }

    func testReleasedRideDiscardsVehicleAndArrivalEstimate() throws {
        let released = try status("requested", revision: 3, fixOffsetMS: 1_000)
        XCTAssertEqual(released.phase, .searching)
        XCTAssertNil(released.telemetry)
        XCTAssertNil(released.estimatedArrival(demo: false, duration: nil))
    }

    func testTerminalResponsesDiscardGPSIncludingOperatorAbort() throws {
        for state in ["completed", "cancelled", "aborted"] {
            let closed = try status(state, revision: 6, fixOffsetMS: 1_000)
            XCTAssertTrue(closed.phase.isTerminal)
            XCTAssertNil(closed.telemetry, state)
        }
    }

    func testFixOneMillisecondBeforeTransitionDoesNotHideTheOrder() throws {
        for (state, revision) in [("assigned", 2), ("accepted", 3), ("arrived", 4), ("in_progress", 5)] {
            let current = try status(state, revision: revision, fixOffsetMS: -1)
            XCTAssertEqual(current.serverRevision, revision)
            XCTAssertNil(current.telemetry, state)
        }
    }

    func testFixAtTransitionBoundaryOrLaterCanBeDisplayed() throws {
        for (state, revision) in [("assigned", 2), ("accepted", 3), ("arrived", 4), ("in_progress", 5)] {
            for offset in [Int64(0), 1_000] {
                let current = try status(state, revision: revision, fixOffsetMS: offset)
                let observation = try XCTUnwrap(current.telemetry, state)
                let transition = try XCTUnwrap(current.phaseChangedAt)
                XCTAssertEqual(observation.recordedAt, transition.addingTimeInterval(Double(offset) / 1_000))
                XCTAssertEqual(observation.freshPoint(at: observation.recordedAt),
                               GeoPoint(latitude: 24.70, longitude: 46.6707))
                XCTAssertNil(observation.freshPoint(at: observation.validUntil))
            }
        }
    }

    func testHealthyPollingUsesTheCurrentPhase() {
        XCTAssertEqual(RideSyncPolicy.delay(phase: .searching, failures: 0), 3)
        XCTAssertEqual(RideSyncPolicy.delay(phase: .assigned, failures: 0), 3)
        XCTAssertEqual(RideSyncPolicy.delay(phase: .inProgress, failures: 0), 5)
        XCTAssertEqual(RideSyncPolicy.delay(phase: .arrived, failures: 0), 8)
    }

    func testRetryBackoffOverridesPhaseAndSaturatesWithoutOverflow() {
        let phases: [RidePhase?] = [nil, .searching, .assigned, .arrived, .inProgress, .cancelled, .completed]
        for phase in phases {
            let delays = (1...7).map { RideSyncPolicy.delay(phase: phase, failures: $0) }
            XCTAssertEqual(delays, [2, 4, 8, 16, 30, 30, 30])
            XCTAssertEqual(RideSyncPolicy.delay(phase: phase, failures: Int.max), 30)
        }
    }
}
