import ActivityKit
import Foundation
import XCTest
@testable import Spector

final class ActiveRideTests: XCTestCase {
    private func ride(_ service: DemoRideService) async throws -> Ride {
        let draft = TripDraft()
        let quotes = try await service.quotes(for: draft)
        let quote = try XCTUnwrap(quotes.first)
        return try await service.book(.init(idempotencyKey: UUID(), draft: draft, quote: quote,
                                            payment: .cash, preferences: [.quiet]))
    }

    func testSnapshotPrivacyAndStaleness() async throws {
        let service = DemoRideService()
        let order = try await ride(service)
        let assigned = try await service.advance(id: order.id)
        let now = try XCTUnwrap(assigned.phaseChangedAt)
        let eta = try XCTUnwrap(assigned.estimatedArrival(demo: true, duration: nil))
        let payload = RideActivitySnapshot(ride: assigned, demo: true, language: "ar", eta: eta, verified: now)
        XCTAssertEqual(payload.content.staleDate, eta)
        XCTAssertEqual(payload.content.state.phase, "assigned")
        XCTAssertEqual(payload.content.state.language, "ar")
        let encoded = try JSONEncoder().encode(payload.state)
        XCTAssertLessThan(encoded.count, 1024)
        let object = try XCTUnwrap(JSONSerialization.jsonObject(with: encoded) as? [String: Any])
        XCTAssertEqual(Set(object.keys), Set(["phase", "language", "fare", "eta"]))
        let live = RideActivitySnapshot(ride: assigned, demo: false, language: "ru", eta: eta, verified: now)
        XCTAssertEqual(live.deadline, now.addingTimeInterval(120))
        XCTAssertNil(assigned.estimatedArrival(demo: false, duration: 45))
    }

    func testTerminalSnapshotCannotKeepCountdown() async throws {
        let service = DemoRideService()
        let order = try await ride(service)
        let cancelled = try await service.cancel(id: order.id)
        let snapshot = RideActivitySnapshot(ride: cancelled, demo: true, language: "en",
                                            eta: Date().addingTimeInterval(30), verified: Date())
        XCTAssertNil(snapshot.state.eta)
        XCTAssertNil(snapshot.deadline)
        XCTAssertFalse(cancelled.accepts(order))
    }

    func testDeepLinkIsStrictlyReadOnly() throws {
        let attrs = RideActivityAttributes(rideID: UUID(), isDemo: false)
        let url = try XCTUnwrap(attrs.rideURL)
        XCTAssertEqual(RideLink.id(from: url), attrs.rideID)
        XCTAssertNil(RideLink.id(from: url.appendingPathComponent("cancel")))
        XCTAssertNil(RideLink.id(from: try XCTUnwrap(URL(string: url.absoluteString + "?rate=5"))))
        XCTAssertNil(RideLink.id(from: try XCTUnwrap(URL(string: "https://ride/\(attrs.rideID)"))))
    }

    func testRestoreMaintainsIdentityAndClearsCancelledRide() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let archive = ActiveRideArchive(file: directory.appendingPathComponent("current.json"))
        let original = DemoRideService(archive: archive)
        let order = try await ride(original)
        let assigned = try await original.advance(id: order.id)
        let restarted = DemoRideService(archive: archive)
        let resumed = try await restarted.recoverActiveRide()
        XCTAssertEqual(resumed, assigned)
        let replay = try await restarted.book(order.request)
        XCTAssertEqual(replay.id, assigned.id)
        _ = try await restarted.cancel(id: order.id)
        XCTAssertNil(try archive.restore())
        XCTAssertFalse(FileManager.default.fileExists(atPath: archive.file.path))
    }

    func testTelemetryIsFreshOnlyInItsOwnTimeWindow() {
        let now = Date()
        let telemetry = RideTelemetry(recordedAt: now, point: RidePlace.olaya.point, estimatedArrival: nil)
        XCTAssertEqual(telemetry.freshPoint(at: now), RidePlace.olaya.point)
        XCTAssertNil(telemetry.freshPoint(at: now.addingTimeInterval(-1)))
        XCTAssertNil(telemetry.freshPoint(at: now.addingTimeInterval(90)))
    }

    func testNoCancellationDuringRideAndNoPhaseRollback() {
        XCTAssertTrue(RidePhase.arrived.canCancel)
        XCTAssertFalse(RidePhase.inProgress.canCancel)
        XCTAssertFalse(RidePhase.inProgress.permits(.assigned))
        XCTAssertTrue(RidePhase.searching.permits(.inProgress))
        XCTAssertFalse(RidePhase.cancelled.permits(.completed))
    }

    func testReducedMotionSuppressesCustomAnimations() {
        XCTAssertNil(SpectorMotion.panel(reduceMotion: true))
        XCTAssertNil(SpectorMotion.selection(reduceMotion: true))
        XCTAssertNil(SpectorMotion.reveal(reduceMotion: true))
        XCTAssertNil(SpectorMotion.touch(down: true, reduceMotion: true))
    }
}
