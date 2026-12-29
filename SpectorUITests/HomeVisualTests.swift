import XCTest

/// These journeys use bundled places and local demo offers. Neither remote
/// search results nor a location permission prompt is required to continue.
final class HomeVisualTests: XCTestCase {
    override func setUpWithError() throws { continueAfterFailure = false }

    @MainActor
    func testUnpairedLaunchDoesNotEnterDemo() {
        let app = XCUIApplication()
        app.launchArguments = ["-AppleLanguages", "(en)", "-AppleLocale", "en_US", "-isolatedUnpairedUITest"]
        app.launch()
        XCTAssertTrue(app.buttons["booking.search"].waitForExistence(timeout: 10))
        XCTAssertTrue(app.buttons["home.card.comfort"].exists)
        XCTAssertTrue(app.buttons["home.card.business"].exists)
        XCTAssertTrue(app.buttons["home.call"].exists)
        XCTAssertFalse(app.buttons["atlas.region"].exists)
        XCTAssertFalse(app.buttons["launch.connect"].exists)
        XCTAssertFalse(app.secureTextFields["launch.code"].exists)
        app.buttons["settings.open"].tap()
        let connect = app.buttons["launch.connect"]
        XCTAssertTrue(connect.waitForExistence(timeout: 10))
        XCTAssertFalse(app.textFields["launch.origin"].exists)
        XCTAssertFalse(app.secureTextFields["launch.code"].exists)
        connect.tap()
        let code = app.secureTextFields["launch.code"]
        XCTAssertTrue(code.waitForExistence(timeout: 5))
        XCTAssertFalse(app.textFields["launch.origin"].exists)
        XCTAssertFalse(app.buttons["launch.submit"].isEnabled)
        code.tap()
        code.typeText("invalid")
        XCTAssertFalse(app.buttons["launch.submit"].isEnabled)
        app.buttons["launch.close"].tap()
        XCTAssertTrue(connect.waitForExistence(timeout: 5))
        XCTAssertFalse(code.exists)
        connect.tap()
        XCTAssertTrue(code.waitForExistence(timeout: 5))
        XCTAssertFalse(app.descendants(matching: .any)["launch.format"].exists)
        XCTAssertFalse(app.buttons["launch.submit"].isEnabled)
        app.buttons["launch.close"].tap()
    }

    @MainActor
    func testInlineMapSwitchKeepsClassAndDraft() {
        let app = XCUIApplication()
        app.launchArguments = ["-AppleLanguages", "(en)", "-AppleLocale", "en_US", "-language", "en",
                               "-isolatedUnpairedUITest", "-spector.passenger.basemap", "spector"]
        app.launch()
        let request = app.buttons["home.call"]
        XCTAssertTrue(request.waitForExistence(timeout: 10))
        request.tap()
        let business = app.buttons["fare.business"]
        XCTAssertTrue(business.waitForExistence(timeout: 8))
        business.tap()
        XCTAssertTrue(business.isSelected)
        let picker = app.segmentedControls["ride.provider"]
        XCTAssertTrue(picker.waitForExistence(timeout: 8))
        picker.buttons.element(boundBy: 1).tap()
        XCTAssertTrue(app.descendants(matching: .any)["ride.appleMap"].waitForExistence(timeout: 10))
        XCTAssertTrue(business.isSelected)
        XCTAssertTrue(app.buttons["booking.call"].exists)
        XCTAssertFalse(app.buttons["apple.return"].exists)
        XCTAssertFalse(app.secureTextFields["launch.code"].exists)
        picker.buttons.element(boundBy: 0).tap()
        XCTAssertTrue(app.descendants(matching: .any)["atlas.canvas"].waitForExistence(timeout: 16))
        XCTAssertTrue(business.isSelected)
        app.buttons["booking.call"].tap()
        XCTAssertTrue(app.textFields["address.query"].waitForExistence(timeout: 8))
        XCTAssertFalse(app.secureTextFields["launch.code"].exists)
        app.buttons["guest.center"].tap()
        XCTAssertTrue(app.buttons["booking.call"].waitForExistence(timeout: 8))
        XCTAssertTrue(business.isSelected)
        app.buttons["booking.call"].tap()
        XCTAssertTrue(app.textFields["address.query"].waitForExistence(timeout: 8))
        XCTAssertFalse(app.secureTextFields["launch.code"].exists)
    }

    @MainActor
    func testXLCardPreservesClassAndQuote() {
        let app = launch(theme: "dark")
        choose("xl", in: app)
        review(app, fare: "XL", total: "32 SAR")
        capture("20-xl-review", in: app)
    }

    @MainActor
    func testExpandedElectricCardKeepsItsOffer() {
        let app = launch(theme: "light")
        let electric = visibleButton("home.card.electric", in: app, scroll: true)
        XCTAssertTrue(app.buttons["home.card.standard"].exists)
        capture("21-expanded-grid", in: app)
        electric.tap()
        tap("address.example.kingdom", in: app)
        review(app, fare: "Electric", total: "27 SAR")
        capture("22-electric-review", in: app)
    }

    @MainActor
    func testAirportIsADestinationInsteadOfAFare() {
        let app = launch(theme: "dark")
        tap("home.card.airport", in: app, scroll: true)
        let airport = visibleButton("address.example.airport", in: app)
        XCTAssertTrue(app.buttons["address.mapPick"].exists)
        capture("23-airport-picker", in: app)
        airport.tap()
        tap("booking.review", in: app)
        XCTAssertTrue(app.buttons["booking.confirm"].waitForExistence(timeout: 8))
        XCTAssertTrue(app.staticTexts["King Khalid International Airport"].waitForExistence(timeout: 8))
        XCTAssertFalse(app.staticTexts["booking.activeStatus"].exists)
        capture("24-airport-review", in: app)
    }

    @MainActor
    func testDismissingAddressAndReturningFromQuoteDoNotBook() {
        let app = launch(theme: "light")
        tap("home.card.business", in: app, scroll: true)
        tap("address.close", in: app)
        _ = visibleButton("booking.search", in: app)
        XCTAssertFalse(app.buttons["booking.review"].exists)
        choose("business", in: app)
        _ = visibleButton("booking.review", in: app)
        XCTAssertTrue(app.buttons["fare.business"].isSelected)
        tap("booking.home", in: app)
        _ = visibleButton("booking.search", in: app)
        XCTAssertFalse(app.buttons["booking.review"].exists)
        XCTAssertFalse(app.staticTexts["booking.activeStatus"].exists)
        capture("25-back-to-grid", in: app)
    }

    @MainActor
    func testHomeShortcutUsesSavedDestinationOnSecondTap() {
        let app = launch(theme: "dark")
        XCTAssertTrue(app.buttons["home.work"].exists)
        tap("home.home", in: app)
        tap("address.example.kingdom", in: app)
        _ = visibleButton("booking.review", in: app)
        tap("booking.home", in: app)
        tap("home.home", in: app)
        _ = visibleButton("booking.review", in: app)
        XCTAssertFalse(app.buttons["address.close"].exists)
        tap("booking.review", in: app)
        XCTAssertTrue(app.buttons["booking.confirm"].waitForExistence(timeout: 8))
        XCTAssertTrue(app.staticTexts["Kingdom Centre"].waitForExistence(timeout: 8))
        capture("26-saved-home", in: app)
    }

    @MainActor
    func testCalendarSavesAndReopensLocalPlanWithoutBooking() {
        let app = launch(theme: "light")
        tap("home.plans", in: app)
        let destination = visibleButton("plan.destination", in: app)
        let save = app.buttons["plan.save"]
        XCTAssertTrue(save.waitForExistence(timeout: 8))
        XCTAssertFalse(save.isEnabled)
        capture("27-calendar", in: app)
        destination.tap()
        tap("address.example.kingdom", in: app)
        tap("plan.save", in: app, scroll: true)
        let plan = visibleButton("plan.open", in: app, scroll: true)
        XCTAssertFalse(app.staticTexts["booking.activeStatus"].exists)
        XCTAssertFalse(app.buttons["booking.confirm"].exists)
        capture("28-local-plan", in: app)
        plan.tap()
        tap("booking.review", in: app)
        XCTAssertTrue(app.buttons["booking.confirm"].waitForExistence(timeout: 8))
        XCTAssertTrue(app.staticTexts["Kingdom Centre"].waitForExistence(timeout: 8))
        XCTAssertFalse(app.staticTexts["booking.activeStatus"].exists)
        capture("29-plan-review", in: app)
    }

    @MainActor
    func testRussianAddressSearchUsesAppLocaleAndClearRestoresSuggestions() {
        let app = launch(theme: "light", language: "ru")
        tap("booking.search", in: app)
        let field = app.textFields["address.query"]
        XCTAssertTrue(field.waitForExistence(timeout: 10))
        XCTAssertEqual(field.placeholderValue, "Поиск адреса")
        field.tap()
        field.typeText("x")
        let status = app.staticTexts["address.search.status"]
        XCTAssertTrue(status.waitForExistence(timeout: 5))
        XCTAssertEqual(status.label, "Введите хотя бы 2 символа")
        capture("30-address-search-ru", in: app)
        tap("address.query.clear", in: app)
        XCTAssertTrue(app.buttons["address.example.kingdom"].waitForExistence(timeout: 5))
        tap("address.close", in: app)
        XCTAssertTrue(app.buttons["booking.search"].waitForExistence(timeout: 8))
        XCTAssertFalse(app.buttons["booking.review"].exists)
    }

    @MainActor
    func testArabicAddressPickerUsesAppLanguageWithoutSystemLanguageChange() {
        let app = launch(theme: "dark", language: "ar")
        tap("booking.search", in: app)
        let field = app.textFields["address.query"]
        XCTAssertTrue(field.waitForExistence(timeout: 10))
        XCTAssertEqual(field.placeholderValue, "البحث عن عنوان")
        XCTAssertTrue(app.buttons["address.example.kingdom"].waitForExistence(timeout: 8))
        capture("31-address-rtl", in: app)
        tap("address.close", in: app)
        XCTAssertFalse(app.buttons["booking.review"].exists)
    }

    @MainActor
    private func launch(theme: String, language: String = "en") -> XCUIApplication {
        let app = XCUIApplication()
        app.launchArguments = ["-appearance", theme, "-language", language,
                               "-AppleLanguages", "(en)", "-AppleLocale", "en_US", "-isolatedUITest"]
        app.launch()
        XCTAssertTrue(app.buttons["booking.search"].waitForExistence(timeout: 25))
        _ = visibleButton("booking.search", in: app)
        XCTAssertFalse(app.buttons["booking.review"].exists)
        return app
    }

    @MainActor
    private func choose(_ id: String, in app: XCUIApplication) {
        tap("home.card.\(id)", in: app, scroll: true)
        tap("address.example.kingdom", in: app)
    }

    @MainActor
    private func review(_ app: XCUIApplication, fare: String, total: String) {
        tap("booking.review", in: app)
        XCTAssertTrue(app.buttons["booking.confirm"].waitForExistence(timeout: 10))
        XCTAssertTrue(app.staticTexts[fare].waitForExistence(timeout: 5))
        XCTAssertTrue(app.staticTexts[total].waitForExistence(timeout: 5))
        XCTAssertFalse(app.staticTexts["booking.activeStatus"].exists)
    }

    @MainActor
    private func tap(_ id: String, in app: XCUIApplication, scroll: Bool = false) {
        visibleButton(id, in: app, scroll: scroll).tap()
    }

    @MainActor
    private func visibleButton(_ id: String, in app: XCUIApplication, scroll: Bool = false) -> XCUIElement {
        let button = app.buttons[id]
        if scroll {
            // Some sheet sizes only materialize the last grid row after a swipe.
            _ = button.waitForExistence(timeout: 2)
            for _ in 0..<3 {
                if button.exists && button.isHittable { break }
                let start = app.coordinate(withNormalizedOffset: CGVector(dx: 0.48, dy: 0.79))
                start.press(forDuration: 0.06, thenDragTo: app.coordinate(withNormalizedOffset: CGVector(dx: 0.48, dy: 0.33)))
            }
        }
        let predicate = NSPredicate(format: "exists == true AND enabled == true AND hittable == true")
        let ready = XCTNSPredicateExpectation(predicate: predicate, object: button)
        XCTAssertEqual(XCTWaiter.wait(for: [ready], timeout: 12), .completed, id)
        return button
    }

    @MainActor
    private func capture(_ name: String, in app: XCUIApplication) {
        let attachment = XCTAttachment(screenshot: app.screenshot())
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
    }
}
