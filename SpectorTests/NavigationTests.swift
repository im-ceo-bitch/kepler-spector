import Foundation
import XCTest
@testable import Spector

final class NavigationTests: XCTestCase {
    private func regions() throws -> [AtlasCatalog.Region] {
        try AtlasCatalog(root: XCTUnwrap(AtlasCatalog.resourceDirectory)).regions
    }

    func testDrivingSpeedRequiresReliableFreshMeasurement() throws {
        let area = try XCTUnwrap(regions().first { $0.id == "sa-riyadh-ruh" })
        let point = GeoPoint(latitude: 24.69065, longitude: 46.67533)
        let goal = GeoPoint(latitude: 24.9628409, longitude: 46.7005984)
        var session = AtlasDriveSession(region: area, destination: goal, priority: .time)
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        XCTAssertNil(AtlasDriveSpeed.measured(-1, accuracy: 0))
        XCTAssertNil(AtlasDriveSpeed.measured(20, accuracy: -1))
        XCTAssertNil(AtlasDriveSpeed.measured(20, accuracy: 8))
        XCTAssertNil(AtlasDriveSpeed.measured(.infinity, accuracy: 0.5))
        let good = try XCTUnwrap(AtlasDriveSpeed.measured(20, accuracy: 0.3))
        session.consume(.init(point: point, timestamp: now, accuracy: 5, speed: good, course: -1), now: now)
        XCTAssertEqual(session.speedKPH(at: now), 72)
        XCTAssertNil(session.speedKPH(at: now.addingTimeInterval(3)))
        let stop = now.addingTimeInterval(1)
        session.consume(.init(point: point, timestamp: stop, accuracy: 5, speed: 0, course: -1), now: stop)
        XCTAssertEqual(session.speedKPH(at: stop), 0)
        session.suspend()
        XCTAssertNil(session.speedKPH(at: stop))
    }

    func testLocalCarGuidanceFromAppBundle() async throws {
        let root = try XCTUnwrap(AtlasCatalog.resourceDirectory)
        let catalog = try AtlasCatalog(root: root)
        let planner = AtlasRouting(directory: root.deletingLastPathComponent()
            .appendingPathComponent("SpectorRouting", isDirectory: true))
        let area = try XCTUnwrap(catalog.regions.first { $0.id == "sa-riyadh-ruh" })
        let point = GeoPoint(latitude: 24.69065, longitude: 46.67533)
        let goal = GeoPoint(latitude: 24.9628409, longitude: 46.7005984)
        var trip = AtlasDriveSession(region: area, destination: goal, priority: .time)
        let stamp = Date(timeIntervalSince1970: 1_800_000_000)
        trip.consume(.init(point: point, timestamp: stamp, accuracy: 5, speed: 0, course: -1), now: stamp)
        let request = try XCTUnwrap(trip.request)
        let route = try await request.calculate(planner: planner, catalog: catalog, region: area, language: "ar")
        XCTAssertEqual(route.plan.source, .localCar)
        XCTAssertEqual(route.plan.metres, 40_230.619, accuracy: 0.01)
        XCTAssertEqual(route.plan.segments.count, route.plan.path.count - 1)
        XCTAssertEqual(route.directions.steps.last?.kind, .arrive)
        trip.complete(request.id, result: .success(route), now: stamp)
        let start = try XCTUnwrap(route.plan.path.first)
        let next = stamp.addingTimeInterval(1)
        trip.consume(.init(point: start, timestamp: next, accuracy: 5, speed: 0, course: -1), now: next)
        XCTAssertEqual(trip.state, .tracking)
        let step = try XCTUnwrap(trip.next)
        for code in ["ar", "ru", "en"] {
            let words = AtlasGuideText(locale: Locale(identifier: code))
            XCTAssertFalse(words.instruction(step, in: 300).contains("{"))
            XCTAssertTrue(words.voice.hasPrefix(code))
        }
        trip.expire(now: next.addingTimeInterval(9))
        XCTAssertNil(trip.next)
        XCTAssertNil(trip.speech)
        trip.suspend()
        trip.complete(request.id, result: .success(route), now: next)
        XCTAssertEqual(trip.state, .paused)
    }

    func testPinnedSimulationsWithholdUncertainDirections() throws {
        for region in try regions() {
            if region.overview {
                XCTAssertThrowsError(try NavigationReplay.load(region: region))
                continue
            }
            let clips = try NavigationReplay.load(region: region)
            XCTAssertEqual(clips.count, 3)
            for clip in clips {
                XCTAssertEqual(clip.graph_sha256, region.graph_sha256)
                XCTAssertEqual(clip.frames.last?.state, .arrived)
                XCTAssertFalse(clip.routes[0].pickup.stopping_verified)
                XCTAssertFalse(clip.routes[0].dropoff.stopping_verified)
                for (i, frame) in clip.frames.enumerated() {
                    if frame.matched == nil || !frame.state.permitsPreview { XCTAssertNil(clip.preview(at: i)) }
                }
                if clip.id == .detour {
                    let update = try XCTUnwrap(clip.frames.firstIndex(where: { $0.state == .rerouted }))
                    XCTAssertGreaterThan(update, 0)
                    if update > 0 {
                        XCTAssertEqual(clip.frames[update - 1].route, 0)
                        XCTAssertEqual(clip.frames[update].route, 1)
                    }
                }
            }
        }
    }

    func testNoFieldEventsWithoutConsentOrAfterPause() throws {
        let region = try XCTUnwrap(regions().first(where: { !$0.overview }))
        let now = Date()
        XCTAssertThrowsError(try FieldJournal(consent: false, region: region, at: now, build: "test", language: "en"))
        var log = try FieldJournal(consent: true, region: region, at: now, build: "test", language: "en")
        _ = try log.append(.start, received: now, ms: 0)
        _ = try log.append(.inactive, received: now, ms: 1)
        XCTAssertThrowsError(try log.append(.outside, received: now, ms: 2))
        XCTAssertFalse(log.header.isCurrent(at: now.addingTimeInterval(86400)))
        _ = try log.append(.revoked, received: now, ms: 3)
        XCTAssertThrowsError(try log.append(.resume, received: now, ms: 4))
        XCTAssertEqual(log.samples, 0)
    }
}
