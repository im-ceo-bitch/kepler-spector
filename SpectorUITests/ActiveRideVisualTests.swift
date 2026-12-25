import XCTest

final class ActiveRideVisualTests: XCTestCase {
    override func setUpWithError() throws { continueAfterFailure = false }

    @MainActor
    func testFromSearchToRating() {
        let app = start(theme: "dark")
        status("Finding your driver", in: app, name: "10-search")
        tap("active.advance", in: app)
        status("Driver assigned", in: app, name: "11-assigned")
        XCTAssertTrue(app.staticTexts["DEMO 042"].waitForExistence(timeout: 5))
        tap("active.safety", in: app)
        XCTAssertTrue(app.buttons["active.safetyDone"].waitForExistence(timeout: 5))
        capture("12-vehicle-check", app)
        tap("active.safetyDone", in: app)
        tap("active.advance", in: app)
        status("Driver has arrived", in: app, name: "13-arrived")
        tap("active.advance", in: app)
        status("On your way", in: app, name: "14-en-route")
        XCTAssertFalse(app.buttons["active.cancel"].exists)
        tap("active.advance", in: app)
        status("Trip complete", in: app, name: "15-complete")
        tap("active.rate.5", in: app)
        XCTAssertTrue(app.staticTexts["Thanks for your rating"].waitForExistence(timeout: 5))
        capture("16-rated", app)
        tap("active.new", in: app)
        XCTAssertTrue(app.buttons["booking.search"].waitForExistence(timeout: 5))
    }

    @MainActor
    func testCancelNeedsExplicitConfirmation() {
        let app = start(theme: "light")
        status("Finding your driver", in: app, name: "17-cancel-before")
        tap("active.cancel", in: app)
        let keep = app.buttons["active.keepRide"]
        let destructive = app.buttons["active.confirmCancel"]
        XCTAssertTrue(keep.waitForExistence(timeout: 8))
        XCTAssertTrue(destructive.exists)
        capture("18-confirm", app)
        keep.tap()
        status("Finding your driver", in: app, name: "18-keep-ride")
        tap("active.cancel", in: app)
        XCTAssertTrue(destructive.waitForExistence(timeout: 8))
        destructive.tap()
        status("Trip cancelled", in: app, name: "19-cancelled")
        XCTAssertFalse(app.buttons["active.rate.5"].exists)
        tap("active.new", in: app)
        XCTAssertTrue(app.buttons["booking.search"].waitForExistence(timeout: 5))
    }

    @MainActor
    func testCancelledOrderHistoryAndRepeatDraft() {
        let app = start(theme: "light")
        tap("active.cancel", in: app)
        tap("active.confirmCancel", in: app)
        status("Trip cancelled", in: app, name: "stage06-history-cancellation")
        tap("active.new", in: app)
        tap("settings.open", in: app)
        tap("settings.link.history", in: app)
        let row = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@", "history.trip.")).firstMatch
        XCTAssertTrue(row.waitForExistence(timeout: 8))
        capture("stage06-history", app)
        row.tap()
        tap("history.repeatRoute", in: app)
        XCTAssertTrue(app.buttons["booking.review"].waitForExistence(timeout: 20))
        XCTAssertFalse(app.staticTexts["booking.activeStatus"].exists)
        capture("stage06-repeat-new-draft", app)
    }

    @MainActor
    func testRussianCancelLabelFollowsAppLanguage() {
        // The system stays English to verify the explicit Spector language.
        let app = start(theme: "light", language: "ru")
        let cancel = app.buttons["active.cancel"]
        XCTAssertTrue(cancel.waitForExistence(timeout: 10))
        XCTAssertEqual(cancel.label, "Отменить заказ")
        tap("active.cancel", in: app)
        let confirm = app.buttons["active.confirmCancel"]
        XCTAssertTrue(confirm.waitForExistence(timeout: 8))
        XCTAssertEqual(confirm.label, "Отменить заказ")
        let keep = app.buttons["active.keepRide"]
        XCTAssertTrue(keep.exists)
        XCTAssertEqual(keep.label, "Оставить заказ")
        keep.tap()
    }

    @MainActor
    private func start(theme: String, language: String = "en") -> XCUIApplication {
        let app = XCUIApplication()
        app.launchArguments = ["-appearance", theme, "-language", language, "-AppleLanguages", "(en)",
                               "-AppleLocale", "en_US", "-isolatedUITest"]
        app.launch()
        tap("booking.search", in: app)
        tap("address.example.kingdom", in: app)
        tap("booking.review", in: app)
        tap("booking.confirm", in: app)
        return app
    }

    @MainActor
    private func tap(_ id: String, in app: XCUIApplication) {
        let button = app.buttons[id]
        XCTAssertTrue(button.waitForExistence(timeout: 16), id)
        for _ in 0..<4 {
            if button.isHittable { break }
            let start = app.coordinate(withNormalizedOffset: CGVector(dx: 0.53, dy: 0.73))
            start.press(forDuration: 0.06, thenDragTo: app.coordinate(withNormalizedOffset: CGVector(dx: 0.53, dy: 0.28)))
        }
        let ready = XCTNSPredicateExpectation(predicate: NSPredicate(format: "enabled == true AND hittable == true"), object: button)
        XCTAssertEqual(XCTWaiter.wait(for: [ready], timeout: 10), .completed, id)
        button.tap()
    }

    @MainActor
    private func status(_ label: String, in app: XCUIApplication, name: String) {
        let status = app.staticTexts["booking.activeStatus"]
        let matches = XCTNSPredicateExpectation(predicate: NSPredicate(format: "exists == true AND label == %@", label), object: status)
        XCTAssertEqual(XCTWaiter.wait(for: [matches], timeout: 10), .completed)
        capture(name, app)
    }

    @MainActor
    private func capture(_ name: String, _ app: XCUIApplication) {
        let attachment = XCTAttachment(screenshot: app.screenshot())
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
    }
}
