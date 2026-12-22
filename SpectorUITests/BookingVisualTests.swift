import XCTest

/// Runs on a real iOS simulator. Attachments are actual native screenshots,
/// not generated mockups. The default unit-test scheme remains separate.
final class BookingVisualTests: XCTestCase {
    override func setUpWithError() throws { continueAfterFailure = false }

    @MainActor
    func testLightBookingFlow() { exercise(theme: "light", complete: true) }

    @MainActor
    func testDarkBookingReview() { exercise(theme: "dark", complete: false) }

    @MainActor
    private func exercise(theme: String, complete: Bool) {
        let app = XCUIApplication()
        app.launchArguments = ["-appearance", theme, "-language", "en",
                               "-AppleLanguages", "(en)", "-AppleLocale", "en_US", "-isolatedUITest"]
        app.launch()
        let comfort = app.buttons["home.card.comfort"]
        XCTAssertTrue(comfort.waitForExistence(timeout: 25))
        XCTAssertTrue(app.buttons["booking.search"].exists)
        XCTAssertFalse(app.buttons["booking.review"].exists)
        capture(app, name: "00-home-\(theme)")
        comfort.tap()
        let venue = app.buttons["address.example.kingdom"]
        XCTAssertTrue(venue.waitForExistence(timeout: 10))
        venue.tap()
        let review = app.buttons["booking.review"]
        XCTAssertTrue(review.waitForExistence(timeout: 25))
        let predicate = NSPredicate(format: "enabled == true AND hittable == true")
        let ready = XCTNSPredicateExpectation(predicate: predicate, object: review)
        XCTAssertEqual(XCTWaiter.wait(for: [ready], timeout: 15), .completed)
        capture(app, name: "01-vehicle-picker-\(theme)")

        // Changing fare must update the reviewed class and price, while
        // requiring the separate confirmation screen.
        let standard = app.buttons["fare.standard"]
        XCTAssertTrue(standard.waitForExistence(timeout: 8))
        if !standard.isHittable {
            let current = app.buttons["fare.comfort"]
            if current.exists && current.isHittable { current.swipeRight() }
            if !standard.isHittable { app.swipeUp() }
        }
        XCTAssertTrue(standard.isHittable)
        standard.tap()
        review.tap()
        let button = app.buttons["booking.confirm"]
        XCTAssertTrue(button.waitForExistence(timeout: 12))
        XCTAssertTrue(button.isEnabled)
        XCTAssertTrue(app.staticTexts["18 SAR"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.staticTexts["Standard"].exists)
        capture(app, name: "02-booking-review-\(theme)")
        if complete {
            button.tap()
            let status = app.staticTexts["booking.activeStatus"]
            XCTAssertTrue(status.waitForExistence(timeout: 12))
            capture(app, name: "03-active-ride-\(theme)")
        }
    }

    @MainActor
    func testRussianSettingsAndAccount() {
        let app = openSettings(language: "ru", locale: "ru_RU", theme: "light")
        XCTAssertTrue(app.navigationBars["Настройки"].waitForExistence(timeout: 8))
        capture(app, name: "04-settings-ru")
        openRow("settings.account", in: app)
        XCTAssertTrue(app.textFields.firstMatch.waitForExistence(timeout: 8))
        XCTAssertTrue(app.navigationBars["Spector ID"].exists)
        capture(app, name: "05-account-ru")
    }

    @MainActor
    func testLiveActivityPreferenceAndSystemPermission() {
        let app = openSettings(language: "en", locale: "en_US", theme: "dark")
        openRow("settings.link.notifications", in: app)
        let preference = app.switches.matching(identifier: "settings.liveActivity").firstMatch
        XCTAssertTrue(preference.waitForExistence(timeout: 8))
        capture(app, name: "06-live-activity-settings")
        if !preference.isEnabled {
            // Check the real restricted state without trying to change iOS
            // permissions or opening Settings on the user's behalf.
            XCTAssertTrue(app.buttons["Open system settings"].waitForExistence(timeout: 5))
            return
        }
        guard let initial = preference.value as? String, initial == "0" || initial == "1" else {
            XCTFail("Live Activities has no readable switch value")
            return
        }
        let opposite = initial == "0" ? "1" : "0"
        preference.tap()
        let changed = XCTNSPredicateExpectation(predicate: NSPredicate(format: "value == %@", opposite), object: preference)
        XCTAssertEqual(XCTWaiter.wait(for: [changed], timeout: 5), .completed)
        capture(app, name: "07-live-activity-toggled")
        preference.tap()
        let restored = XCTNSPredicateExpectation(predicate: NSPredicate(format: "value == %@", initial), object: preference)
        XCTAssertEqual(XCTWaiter.wait(for: [restored], timeout: 5), .completed)
    }

    @MainActor
    func testArabicSettingsAndLanguageSelection() {
        let app = openSettings(language: "ar", locale: "ar_SA", theme: "dark")
        XCTAssertTrue(app.navigationBars["الإعدادات"].waitForExistence(timeout: 8))
        capture(app, name: "08-settings-rtl")
        openRow("settings.link.language", in: app)
        XCTAssertTrue(app.navigationBars["اللغة"].waitForExistence(timeout: 8))
        let arabic = app.buttons["العربية"]
        XCTAssertTrue(arabic.waitForExistence(timeout: 8))
        XCTAssertTrue(arabic.isSelected)
        XCTAssertTrue(app.buttons["English"].exists)
        XCTAssertTrue(app.buttons["Русский"].exists)
        capture(app, name: "09-language-rtl")
    }

    @MainActor
    private func openSettings(language: String, locale: String, theme: String) -> XCUIApplication {
        let app = XCUIApplication()
        app.launchArguments = ["-appearance", theme, "-language", language,
                               "-AppleLanguages", "(\(language))", "-AppleLocale", locale, "-isolatedUITest"]
        app.launch()
        // Wait for the persistent sheet to finish mounting before tapping the
        // avatar on the exposed map.
        XCTAssertTrue(app.buttons["booking.search"].waitForExistence(timeout: 25))
        let avatar = app.buttons["settings.open"]
        let available = XCTNSPredicateExpectation(predicate: NSPredicate(format: "exists == true AND hittable == true"),
                                                 object: avatar)
        XCTAssertEqual(XCTWaiter.wait(for: [available], timeout: 12), .completed)
        capture(app, name: "00-home-\(language)-\(theme)")
        avatar.tap()
        XCTAssertTrue(app.descendants(matching: .any).matching(identifier: "settings.account")
            .firstMatch.waitForExistence(timeout: 10))
        return app
    }

    @MainActor
    private func openRow(_ identifier: String, in app: XCUIApplication) {
        let row = app.descendants(matching: .any).matching(identifier: identifier).firstMatch
        for _ in 0..<4 {
            if row.exists && row.isHittable { break }
            app.swipeUp()
        }
        XCTAssertTrue(row.exists && row.isHittable, "Settings row unavailable: \(identifier)")
        row.tap()
    }

    @MainActor
    private func capture(_ app: XCUIApplication, name: String) {
        let attachment = XCTAttachment(screenshot: app.screenshot())
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
    }
}
