import Foundation
import XCTest
@testable import Spector

final class SpectorDrivePolicyTests: XCTestCase {
    func testOnlyPassengerWaitingPhasesPermitDrive() {
        XCTAssertTrue(SpectorDriveLaunch.permitted(.searching))
        XCTAssertTrue(SpectorDriveLaunch.permitted(.assigned))
        for phase: RidePhase in [.arrived, .inProgress, .completed, .cancelled] {
            XCTAssertFalse(SpectorDriveLaunch.permitted(phase))
        }
    }

    func testLaunchBoundToCurrentOrderAndConnection() {
        let ticket = SpectorDriveLaunch(id: UUID())
        for phase in RidePhase.allCases {
            for current in [nil, UUID(), ticket.id] {
                for flags in 0..<4 {
                    let allowed = ticket.permits(rideID: current, phase: phase,
                                                 expired: flags & 1 != 0, changing: flags & 2 != 0)
                    XCTAssertEqual(allowed, current == ticket.id && flags == 0 &&
                                   (phase == .searching || phase == .assigned))
                }
            }
        }
        XCTAssertFalse(ticket.permits(rideID: ticket.id, phase: nil, expired: false, changing: false))
    }

    func testOnlyMatchingLiveActivityReturnsToOrder() throws {
        let ticket = SpectorDriveLaunch(id: UUID())
        let id = ticket.id.uuidString
        for text in ["spector://ride/" + id, "SPECTOR://RIDE/" + id.lowercased()] {
            XCTAssertTrue(ticket.opensOrder(try XCTUnwrap(URL(string: text))))
        }
        for text in ["spector://ride/" + UUID().uuidString, "spector://ride/" + id + "?cancel=1",
                     "spector://ride/" + id + "/extra", "https://ride/" + id] {
            XCTAssertFalse(ticket.opensOrder(try XCTUnwrap(URL(string: text))))
        }
    }

    func testEstimatesNeverImplyArrivalOrPersistWhileStale() {
        let now = Date(timeIntervalSince1970: 10_000)
        let future = now.addingTimeInterval(120)
        for phase in RidePhase.allCases {
            for stale in [false, true] {
                for time in [nil, now.addingTimeInterval(-1), now, future] {
                    let display = SpectorDriveLaunch.pickup(phase: phase, stale: stale, eta: time, now: now)
                    XCTAssertEqual(display, !stale && phase == .assigned && time == future ? future : nil)
                }
            }
        }
    }

    func testFallbackDoesNotPollOverFreshStatus() {
        let now = Date(timeIntervalSince1970: 10_000)
        for offset in [-1, 0, 3, 6, 8, 9, 10, 29, 30, 60] {
            for failed in [false, true] {
                let due = SpectorDriveLaunch.fallbackDue(confirmed: now.addingTimeInterval(-Double(offset)),
                                                         failed: failed, now: now)
                XCTAssertEqual(due, offset < 0 || offset >= (failed ? 30 : 9))
            }
        }
        XCTAssertTrue(SpectorDriveLaunch.fallbackDue(confirmed: nil, failed: false, now: now))
    }

    func testSameDemoBookingFromSearchToArrival() async throws {
        let service = DemoRideService()
        let draft = TripDraft()
        let quotes = try await service.quotes(for: draft)
        let quote = try XCTUnwrap(quotes.first)
        let order = try await service.book(.init(idempotencyKey: UUID(), draft: draft, quote: quote,
                                                 payment: .cash, preferences: [.quiet]))
        let launch = SpectorDriveLaunch(id: order.id)
        for expected: RidePhase in [.searching, .assigned, .arrived, .inProgress, .completed] {
            let ride = try await service.status(id: order.id)
            XCTAssertEqual(ride.phase, expected)
            XCTAssertEqual(ride.request, order.request)
            XCTAssertEqual(launch.permits(rideID: ride.id, phase: ride.phase, expired: false, changing: false),
                           expected == .searching || expected == .assigned)
            if expected != .completed { _ = try await service.advance(id: order.id) }
        }
    }
}
