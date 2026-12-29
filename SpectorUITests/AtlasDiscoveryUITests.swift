import XCTest

@MainActor
final class AtlasDiscoveryUITests: XCTestCase {
    private func launch(_ language: String = "en") -> XCUIApplication {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["-language", language, "-isolatedUnpairedUITest"]
        app.launch()
        XCTAssertTrue(app.buttons["home.atlas"].waitForExistence(timeout: 12))
        app.buttons["home.atlas"].tap()
        ready(app.buttons["atlas.search"])
        return app
    }

    private func ready(_ element: XCUIElement) {
        XCTAssertTrue(element.waitForExistence(timeout: 15))
        let enabled = XCTNSPredicateExpectation(predicate: NSPredicate(format: "enabled == true AND hittable == true"),
                                                 object: element)
        XCTAssertEqual(XCTWaiter.wait(for: [enabled], timeout: 12), .completed)
    }

    private func tap(_ app: XCUIApplication, _ id: String) {
        let element = app.buttons[id].firstMatch
        ready(element)
        element.tap()
    }

    private func waitForLabel(_ element: XCUIElement, _ value: String) {
        let expectation = XCTNSPredicateExpectation(predicate: NSPredicate(format: "label CONTAINS %@", value), object: element)
        XCTAssertEqual(XCTWaiter.wait(for: [expectation], timeout: 12), .completed)
    }

    private func search(_ app: XCUIApplication, _ text: String) {
        tap(app, "atlas.search")
        let input = app.textFields["atlas.query"]
        ready(input)
        input.tap()
        input.typeText(text)
    }

    private func capture(_ app: XCUIApplication, _ name: String) {
        let shot = XCTAttachment(screenshot: app.screenshot())
        shot.lifetime = .keepAlways
        shot.name = "product04-" + name
        add(shot)
    }

    func testCorrectionRequiresConfirmationAndPreservesTerminalNumber() {
        let app = launch()
        search(app, "RUH Termianl 1")
        let choice = app.buttons["atlas.suggestion"].firstMatch
        ready(choice)
        XCTAssertTrue(choice.label.contains("Terminal 1"))
        XCTAssertTrue((app.textFields["atlas.query"].value as? String)?.contains("Termianl") == true)
        XCTAssertFalse(app.buttons["journey.from"].exists)
        choice.tap()
        tap(app, "atlas.result.way:80575197")
        waitForLabel(app.staticTexts["atlas.name"], "Terminal 1")
        XCTAssertTrue(app.descendants(matching: .any)["atlas.card.noDoors"].firstMatch.waitForExistence(timeout: 8))
    }

    func testSavedEntranceRestoresCoordinatesAfterRemovalAndUndo() {
        let app = launch()
        search(app, "Amr Bin Umaia Azzamri Road 7054")
        tap(app, "atlas.result.way:330086856")
        tap(app, "atlas.door.node:3370529349")
        waitForLabel(app.staticTexts["atlas.coordinates"], "24.677459")
        tap(app, "atlas.favorite.toggle")
        let selected = XCTNSPredicateExpectation(predicate: NSPredicate(format: "selected == true"),
                                                 object: app.buttons["atlas.favorite.toggle"])
        XCTAssertEqual(XCTWaiter.wait(for: [selected], timeout: 10), .completed)
        tap(app, "atlas.card.close")
        tap(app, "atlas.favorites")
        tap(app, "atlas.favorite.menu.0")
        tap(app, "atlas.favorite.remove")
        tap(app, "atlas.favorite.undo")
        tap(app, "atlas.favorite.row.0")
        waitForLabel(app.staticTexts["atlas.coordinates"], "24.677459")
        XCTAssertTrue(app.buttons["atlas.door.node:3370529349"].isSelected)
        XCTAssertFalse(app.buttons["booking.confirm"].exists)
    }

    func testCoffeeListMapAndReturnInThreeLanguages() {
        for language in ["en", "ar", "ru"] {
            let app = launch(language)
            tap(app, "atlas.nearby")
            tap(app, "atlas.near.coffee")
            let paws = "atlas.near.result.60e3d79e-64f4-46f9-9cc6-b4e21cc6c18b"
            ready(app.buttons[paws])
            capture(app, "coffee-" + language)
            tap(app, "atlas.near.show")
            tap(app, "atlas.near.list")
            tap(app, paws)
            tap(app, "atlas.card.back")
            ready(app.buttons[paws])
            XCTAssertTrue(app.buttons["atlas.near.coffee"].isSelected)
            app.terminate()
        }
    }
}
