import XCTest
import SwiftUI
import UIKit
@testable import Spector

final class BrandArtworkTests: XCTestCase {
    func testLightAndDarkArtworkSelection() {
        XCTAssertEqual(SpectorArtwork.mark(for: .light), "SpectorMark")
        XCTAssertEqual(SpectorArtwork.mark(for: .dark), "SpectorMarkDark")
        XCTAssertEqual(SpectorArtwork.splashMark(for: .light), "SpectorSplashMarkLight")
        XCTAssertEqual(SpectorArtwork.splashMark(for: .dark), "SpectorSplashMarkDark")
        XCTAssertEqual(SpectorArtwork.wordmark(for: .light), "SpectorWordmarkLight")
        XCTAssertEqual(SpectorArtwork.wordmark(for: .dark), "SpectorWordmarkDark")
    }

    @MainActor
    func testBundledPresentationArtworkLoads() {
        for scheme: ColorScheme in [.light, .dark] {
            for name in [
                SpectorArtwork.mark(for: scheme),
                SpectorArtwork.splashMark(for: scheme),
                SpectorArtwork.wordmark(for: scheme)
            ] {
                XCTAssertNotNil(UIImage(named: name), "Missing bundled asset: \(name)")
            }
        }
    }
}
