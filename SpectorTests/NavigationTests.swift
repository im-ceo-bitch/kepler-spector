import Foundation
import XCTest
@testable import Spector

final class NavigationTests: XCTestCase {
    private func regions() throws -> [AtlasCatalog.Region] {
        try AtlasCatalog(root: XCTUnwrap(AtlasCatalog.resourceDirectory)).regions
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
