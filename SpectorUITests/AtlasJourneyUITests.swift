import XCTest

final class AtlasJourneyUITests: XCTestCase {
    @MainActor
    func testRouteBeforePairingAndRegionReset() {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["-AppleLanguages", "(en)", "-AppleLocale", "en_US", "-isolatedUnpairedUITest"]
        app.launch()

        func press(_ id: String) {
            let button = app.buttons[id]
            XCTAssertTrue(button.waitForExistence(timeout: 15), id)
            let active = XCTNSPredicateExpectation(predicate: NSPredicate(format: "enabled == true"), object: button)
            XCTAssertEqual(XCTWaiter.wait(for: [active], timeout: 15), .completed, id)
            button.tap()
        }
        func search(_ term: String, _ id: String) {
            press("atlas.search")
            let field = app.textFields["atlas.query"]
            XCTAssertTrue(field.waitForExistence(timeout: 8))
            field.tap()
            field.typeText(term)
            press("atlas.result." + id)
        }

        press("launch.planRoute")
        search("Fidoiylar 29", "relation:13068899")
        press("atlas.door.node:8990335511")
        press("journey.from")
        search("Tuzel 1 mavzesi 37a", "relation:10463661")
        press("journey.to")
        let result = app.staticTexts["journey.result"]
        XCTAssertTrue(result.waitForExistence(timeout: 20))
        let first = result.label
        XCTAssertTrue(first.contains("km"))
        press("journey.swap")
        let changed = XCTNSPredicateExpectation(
            predicate: NSPredicate(format: "exists == true AND label != %@", first), object: result)
        XCTAssertEqual(XCTWaiter.wait(for: [changed], timeout: 20), .completed)
        let reverse = result.label
        press("By distance")
        let shorter = XCTNSPredicateExpectation(
            predicate: NSPredicate(format: "exists == true AND label != %@", reverse), object: result)
        XCTAssertEqual(XCTWaiter.wait(for: [shorter], timeout: 20), .completed)
        press("journey.fit")
        press("atlas.region")
        press("Riyadh")
        XCTAssertTrue(app.buttons["journey.begin"].waitForExistence(timeout: 15))
        XCTAssertFalse(result.exists)
        XCTAssertFalse(app.buttons["journey.verify"].exists)
        XCTAssertFalse(app.buttons["booking.search"].exists)
        press("atlas.close")
        XCTAssertTrue(app.buttons["launch.planRoute"].waitForExistence(timeout: 10))
    }
}
