import XCTest
import SwiftUI
import UIKit
@testable import Spector

final class HomeCatalogTests: XCTestCase {
    func testArtworkDecodesEverySourceAndExcludesSeams() throws {
        let decoded = HomeArtwork.decode()
        XCTAssertEqual(decoded.count, 6)
        var samples = Set<Data>()
        for category in HomeCategory.allCases {
            let image = try XCTUnwrap(decoded[category])
            let photo = try XCTUnwrap(image.cgImage)
            XCTAssertEqual(photo.width, 557)
            XCTAssertEqual(photo.height, 463)
            XCTAssertEqual(image.scale, 3)
            samples.insert(try XCTUnwrap(image.pngData()))
        }
        XCTAssertEqual(samples.count, 6)
    }

    func testComfortBusinessXLAndAirportLeadTheGrid() throws {
        XCTAssertEqual(HomeCategory.allCases.map(\.identifier),
                       ["comfort", "business", "xl", "airport", "standard", "electric"])
        let draft = TripDraft(destination: nil)
        for category in HomeCategory.allCases {
            let result = try HomeChoice(place: .kingdom, category: category)
                .resolve(in: draft, selected: .electric)
            XCTAssertEqual(result.fare, category.fare ?? .electric)
            XCTAssertEqual(result.draft.destination, .kingdom)
        }
        XCTAssertNil(draft.destination)
        XCTAssertThrowsError(try HomeChoice(place: .olaya, category: .xl).resolve(in: draft, selected: .comfort))
    }

    func testNoThirdRowSliverAtRegularPortraitHeights() {
        for (width, height, header) in [(375, 380, 144), (393, 475, 144), (402, 487, 153), (430, 533, 144)] {
            let layout = HomeGridLayout(width: CGFloat(width), height: CGFloat(height),
                                        enlarged: false, header: CGFloat(header))
            XCTAssertEqual(layout.columns, 2)
            let secondEnd = CGFloat(header) + 2 * layout.tileHeight + HomeGridLayout.gap
            XCTAssertLessThanOrEqual(secondEnd, CGFloat(height))
            XCTAssertGreaterThanOrEqual(secondEnd + HomeGridLayout.gap, CGFloat(height))
        }
        XCTAssertEqual(HomeGridLayout(width: 402, height: 780, enlarged: true).columns, 1)
    }

    func testSheetSelectionCanSurviveModeChange() {
        let home = RidePanelPosition.detents(home: true)
        let booking = RidePanelPosition.detents(home: false)
        XCTAssertEqual(home.intersection(booking), [RidePanelPosition.expanded.detent, .large])
        XCTAssertTrue(home.contains(RidePanelPosition.homeCompact))
        XCTAssertFalse(booking.contains(RidePanelPosition.homeCompact))
    }

    @MainActor
    func testDraftOnlyChangesOnCommitAndClearsBackToHome() async {
        let store = TripStore()
        await store.start()
        XCTAssertTrue(store.isHome)
        XCTAssertNil(store.selectedQuote)
        let choice = HomeChoice(place: .kingdom, category: .business)
        XCTAssertNil(store.validate(choice))
        XCTAssertEqual(store.selectedFare, .comfort)
        XCTAssertTrue(store.isHome)
        store.choose(choice)
        XCTAssertFalse(store.isHome)
        XCTAssertEqual(store.selectedFare, .business)
        XCTAssertEqual(store.draft.destination, .kingdom)
        store.choose(HomeChoice(place: .airport, category: .xl))
        XCTAssertEqual(store.draft.destination, .kingdom)
        store.clearDestination()
        XCTAssertTrue(store.isHome)
        XCTAssertNil(store.makeReview())
        XCTAssertNil(store.ride)
        XCTAssertEqual(store.recentPlaces.first, .kingdom)
    }
}
