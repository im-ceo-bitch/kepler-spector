import XCTest

final class AtlasUITests: XCTestCase {
    @MainActor
    func testLocalMapBeforePairing() {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["-AppleLanguages", "(en)", "-AppleLocale", "en_US", "-isolatedUnpairedUITest"]
        app.launch()
        let open = app.buttons["atlas.open"]
        XCTAssertTrue(open.waitForExistence(timeout: 15))
        open.tap()
        let find = app.buttons["atlas.search"]
        XCTAssertTrue(find.waitForExistence(timeout: 10))
        expectation(for: NSPredicate(format: "enabled == true"), evaluatedWith: find)
        waitForExpectations(timeout: 15)
        find.tap()
        let field = app.textFields["atlas.query"]
        XCTAssertTrue(field.waitForExistence(timeout: 10))
        field.tap()
        field.typeText("Fidoiylar 29")
        let result = app.buttons["atlas.result.relation:13068899"]
        XCTAssertTrue(result.waitForExistence(timeout: 8))
        result.tap()
        let entrance = app.buttons["atlas.door.node:8990335511"]
        XCTAssertTrue(entrance.waitForExistence(timeout: 10))
        entrance.tap()
        let coords = app.staticTexts["atlas.coordinates"]
        XCTAssertTrue(coords.waitForExistence(timeout: 8))
        XCTAssertTrue(coords.label.contains("41.241554"))
        XCTAssertFalse(app.buttons["booking.search"].exists)
        XCTAssertFalse(app.buttons["launch.submit"].exists)
    }
}
