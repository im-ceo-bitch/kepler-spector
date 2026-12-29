import XCTest

final class NavigationUITests: XCTestCase {
    @MainActor
    func testSimulationControlsBeforePairing() {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["-AppleLanguages", "(en)", "-AppleLocale", "en_US", "-language", "en", "-isolatedUnpairedUITest"]
        app.launch()
        XCTAssertTrue(app.buttons["home.atlas"].waitForExistence(timeout: 12))
        app.buttons["home.atlas"].tap()
        let tools = app.buttons["nav.tools"]
        XCTAssertTrue(tools.waitForExistence(timeout: 12))
        let search = app.buttons["atlas.search"]
        expectation(for: NSPredicate(format: "enabled == true"), evaluatedWith: search)
        waitForExpectations(timeout: 12)
        tools.tap()
        let preview = app.buttons["Route simulation"]
        XCTAssertTrue(preview.waitForExistence(timeout: 6))
        preview.tap()
        let play = app.buttons["nav.play"]
        XCTAssertTrue(play.waitForExistence(timeout: 15))
        expectation(for: NSPredicate(format: "enabled == true"), evaluatedWith: play)
        waitForExpectations(timeout: 15)
        play.tap()
        let pause = app.buttons["nav.pause"]
        XCTAssertTrue(pause.waitForExistence(timeout: 5))
        pause.tap()
        app.buttons["nav.stop"].tap()
        XCTAssertFalse(app.buttons["field.start"].exists)
        app.buttons["nav.close"].tap()
    }
}
