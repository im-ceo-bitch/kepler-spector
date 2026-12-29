import XCTest

final class AtlasUITests: XCTestCase {
    @MainActor
    func testAppleMapRequiresConfirmationAndReturnsToSpector() {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["-AppleLanguages", "(en)", "-AppleLocale", "en_US", "-language", "en", "-isolatedUnpairedUITest"]
        app.launch()
        XCTAssertTrue(app.buttons["home.atlas"].waitForExistence(timeout: 12))
        app.buttons["home.atlas"].tap()
        let menu = app.buttons["atlas.layers"]
        XCTAssertTrue(menu.waitForExistence(timeout: 12))
        XCTAssertFalse(app.textFields["launch.origin"].exists)
        XCTAssertFalse(app.secureTextFields["launch.code"].exists)
        menu.tap()
        let apple = app.buttons["external.apple"]
        XCTAssertTrue(apple.waitForExistence(timeout: 5))
        apple.tap()
        let alert = app.alerts.firstMatch
        XCTAssertTrue(alert.waitForExistence(timeout: 5))
        XCTAssertTrue(alert.buttons["external.confirm"].exists || alert.buttons["Open in Maps"].exists)
        XCTAssertFalse(app.buttons["apple.return"].exists)
        alert.buttons["Back"].tap()
        XCTAssertTrue(menu.waitForExistence(timeout: 5))
        XCTAssertTrue(app.buttons["atlas.region"].exists)
        XCTAssertFalse(app.secureTextFields["launch.code"].exists)
        menu.tap()
        XCTAssertTrue(apple.waitForExistence(timeout: 5))
        apple.tap()
        XCTAssertTrue(alert.waitForExistence(timeout: 5))
        let preview = alert.buttons["apple.preview"]
        (preview.exists ? preview : alert.buttons["View in Spector"]).tap()
        let back = app.buttons["apple.return"]
        XCTAssertTrue(back.waitForExistence(timeout: 8))
        XCTAssertTrue(app.buttons["apple.launch"].exists)
        back.tap()
        XCTAssertTrue(menu.waitForExistence(timeout: 5))
        XCTAssertFalse(app.textFields["launch.origin"].exists)
    }

    @MainActor
    func testLocalMapBeforePairing() {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["-AppleLanguages", "(en)", "-AppleLocale", "en_US", "-language", "en", "-isolatedUnpairedUITest"]
        app.launch()
        XCTAssertTrue(app.buttons["home.atlas"].waitForExistence(timeout: 12))
        app.buttons["home.atlas"].tap()
        let region = app.buttons["atlas.region"]
        XCTAssertTrue(region.waitForExistence(timeout: 15))
        region.tap()
        app.buttons["Tashkent"].tap()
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
        let entranceLabel = coords.label
        app.buttons["atlas.layers"].tap()
        app.buttons["theme.night"].tap()
        let map = app.buttons["atlas.attribution"]
        expectation(for: NSPredicate(format: "value CONTAINS %@", "-dark.json"), evaluatedWith: map)
        waitForExpectations(timeout: 25)
        XCTAssertEqual(coords.label, entranceLabel)
        map.tap()
        let resultLabel = app.descendants(matching: .any)["coverage.local"].firstMatch
        XCTAssertTrue(resultLabel.waitForExistence(timeout: 8))
        app.buttons["coverage.close"].tap()
        XCTAssertTrue(coords.waitForExistence(timeout: 5))
        XCTAssertEqual(coords.label, entranceLabel)
        XCTAssertFalse(app.buttons["booking.search"].exists)
        XCTAssertFalse(app.buttons["launch.submit"].exists)
    }

    /// Preserve the screenshots in the xcresult for comparison with the same
    /// Labs coordinates. State is emitted only by an isolated Debug launch.
    @MainActor
    func testVisionScenes() throws {
        continueAfterFailure = false
        let app = XCUIApplication()
        func press(_ id: String) {
            let b = app.buttons[id]
            XCTAssertTrue(b.waitForExistence(timeout: 12), id)
            b.tap()
        }
        func capture(_ scene: String, _ lang: String, _ view: String) {
            let map = app.buttons["atlas.attribution"]
            let expected = NSPredicate(format: "value CONTAINS %@ AND value CONTAINS %@", lang + ".json|", view)
            let ready = XCTNSPredicateExpectation(predicate: expected, object: map)
            XCTAssertEqual(XCTWaiter.wait(for: [ready], timeout: 30), .completed, scene)
            let image = XCTAttachment(screenshot: app.screenshot())
            image.name = scene + "-" + lang
            image.lifetime = .keepAlways
            add(image)
        }
        for (scene, ui, lang, camera) in [
            ("riyadh", "ar", "ar", "46.67533,24.69065,15.40"),
            ("ruh", "en", "en", "46.70060,24.96284,16.60"),
            ("tashkent", "ru", "ru", "69.27238,41.31058,15.40"),
            ("house", "en", "uz-Latn", "69.36208,41.24167,17.80")
        ] {
            app.launchArguments = ["-language", ui, "-isolatedUnpairedUITest"]
            app.launch()
            XCTAssertTrue(app.buttons["home.atlas"].waitForExistence(timeout: 12))
            app.buttons["home.atlas"].tap()
            if scene == "tashkent" || scene == "house" {
                press("atlas.region")
                press(ui == "ru" ? "Ташкент" : "Tashkent")
            }
            press("atlas.region")
            press("scene." + scene)
            press("atlas.layers")
            press("mode.standard")
            press("atlas.layers")
            press("theme.day")
            capture(scene, "style-" + lang, camera)
            press("atlas.layers")
            press("mode.driving")
            capture(scene, "drive-" + lang, camera)
            press("atlas.layers")
            press("theme.night")
            capture(scene, "drive-" + lang + "-dark", camera)
            press("atlas.layers")
            press("mode.standard")
            capture(scene, "style-" + lang + "-dark", camera)
            app.terminate()
        }
    }

    @MainActor
    func testNationalSearchOpensOverviewAndReturnsToDetailedRiyadh() {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["-language", "en", "-isolatedUnpairedUITest"]
        app.launch()
        XCTAssertTrue(app.buttons["home.atlas"].waitForExistence(timeout: 12))
        app.buttons["home.atlas"].tap()
        func choose(_ text: String, id: String) {
            let button = app.buttons["atlas.search"]
            XCTAssertTrue(button.waitForExistence(timeout: 15))
            let ready = XCTNSPredicateExpectation(predicate: NSPredicate(format: "enabled == true"), object: button)
            XCTAssertEqual(XCTWaiter.wait(for: [ready], timeout: 15), .completed)
            button.tap()
            let field = app.textFields["atlas.query"]
            XCTAssertTrue(field.waitForExistence(timeout: 10))
            field.tap()
            field.typeText(text)
            let hit = app.buttons["atlas.result." + id]
            XCTAssertTrue(hit.waitForExistence(timeout: 12))
            hit.tap()
            let actual = app.staticTexts["atlas.name"]
            let found = XCTNSPredicateExpectation(predicate: NSPredicate(format: "label == %@", text), object: actual)
            XCTAssertEqual(XCTWaiter.wait(for: [found], timeout: 20), .completed)
        }
        choose("Jeddah", id: "n1933393717")
        XCTAssertTrue(app.buttons["journey.from"].exists)
        XCTAssertFalse(app.buttons["journey.verify"].exists)
        choose("Riyadh", id: "node:315358390")
        XCTAssertTrue(app.buttons["atlas.browseSelection"].waitForExistence(timeout: 10))
        app.buttons["atlas.browseSelection"].tap()
        XCTAssertTrue(app.buttons["atlas.scope.areas"].waitForExistence(timeout: 10))
        XCTAssertTrue(app.buttons["atlas.scope.areas"].isSelected)
    }

    @MainActor
    func testStreetToExactHouseInThreeInterfaceLanguages() {
        continueAfterFailure = false
        for language in ["en", "ru", "ar"] {
            let app = XCUIApplication()
            app.launchArguments = ["-language", language, "-isolatedUnpairedUITest"]
            app.launch()
            XCTAssertTrue(app.buttons["home.atlas"].waitForExistence(timeout: 12))
            app.buttons["home.atlas"].tap()
            let search = app.buttons["atlas.search"]
            XCTAssertTrue(search.waitForExistence(timeout: 15))
            let ready = XCTNSPredicateExpectation(predicate: NSPredicate(format: "enabled == true"), object: search)
            XCTAssertEqual(XCTWaiter.wait(for: [ready], timeout: 15), .completed)
            search.tap()
            let field = app.textFields["atlas.query"]
            XCTAssertTrue(field.waitForExistence(timeout: 10))
            field.tap()
            field.typeText("Amr Bin Umaia")
            let streets = app.buttons["atlas.scope.streets"]
            XCTAssertTrue(streets.waitForExistence(timeout: 10))
            if !streets.isHittable {
                let strip = app.scrollViews["atlas.scopes"]
                if language == "ar" { strip.swipeRight() } else { strip.swipeLeft() }
            }
            streets.tap()
            let group = app.buttons["atlas.streetGroup"].firstMatch
            XCTAssertTrue(group.waitForExistence(timeout: 10))
            group.tap()
            let number = app.textFields["atlas.number"]
            XCTAssertTrue(number.waitForExistence(timeout: 10))
            number.tap()
            number.typeText("7054")
            let house = app.buttons["atlas.result.way:330086856"]
            XCTAssertTrue(house.waitForExistence(timeout: 10))
            let capture = XCTAttachment(screenshot: app.screenshot())
            capture.name = "product-02-address-" + language
            capture.lifetime = .keepAlways
            add(capture)
            house.tap()
            let title = app.staticTexts["atlas.name"]
            XCTAssertTrue(title.waitForExistence(timeout: 12))
            XCTAssertTrue(title.label.contains("7054"))
            XCTAssertTrue(app.staticTexts["atlas.coordinates"].waitForExistence(timeout: 12))
            app.terminate()
        }
    }

    @MainActor
    private func openCard(_ query: String, id: String) -> XCUIApplication {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["-language", "en", "-isolatedUnpairedUITest"]
        app.launch()
        XCTAssertTrue(app.buttons["home.atlas"].waitForExistence(timeout: 12))
        app.buttons["home.atlas"].tap()
        let search = app.buttons["atlas.search"]
        XCTAssertTrue(search.waitForExistence(timeout: 15))
        let ready = XCTNSPredicateExpectation(predicate: NSPredicate(format: "enabled == true"), object: search)
        XCTAssertEqual(XCTWaiter.wait(for: [ready], timeout: 15), .completed)
        search.tap()
        let field = app.textFields["atlas.query"]
        XCTAssertTrue(field.waitForExistence(timeout: 10))
        field.tap()
        field.typeText(query)
        let hit = app.buttons["atlas.result." + id]
        XCTAssertTrue(hit.waitForExistence(timeout: 12))
        hit.tap()
        XCTAssertTrue(app.staticTexts["atlas.name"].waitForExistence(timeout: 12))
        return app
    }

    @MainActor
    func testVenueAndHotelKeepSeparateEntrances() {
        let app = openCard("Pampa Grill", id: "0073a194-5697-45c9-a8b5-48ca7ce2bfd7")
        let hotelDoor = app.buttons["atlas.door.node:14429136628"]
        let noDoor = app.descendants(matching: .any)["atlas.card.noDoors"].firstMatch
        app.buttons["atlas.card.expand"].tap()
        XCTAssertTrue(noDoor.waitForExistence(timeout: 4))
        XCTAssertFalse(hotelDoor.exists)
        let hotel = app.buttons["atlas.building.way:1380326963"]
        let scroll = app.scrollViews["atlas.card.scroll"]
        for _ in 0..<4 {
            if hotel.exists && hotel.isHittable { break }
            scroll.swipeUp()
        }
        XCTAssertTrue(hotel.isHittable)
        hotel.tap()
        XCTAssertTrue(hotelDoor.waitForExistence(timeout: 10))
        hotelDoor.tap()
        XCTAssertTrue(hotelDoor.isSelected)
        app.buttons["atlas.card.back"].tap()
        XCTAssertTrue(noDoor.waitForExistence(timeout: 6))
        XCTAssertEqual(app.staticTexts["atlas.name"].label, "Pampa Grill")
        XCTAssertFalse(hotelDoor.exists)
    }

    @MainActor
    func testEntranceListUsesSelectedCoordinates() {
        let app = openCard("7054 Amr Bin Umaia Azzamri Road", id: "way:330086856")
        let coordinates = app.staticTexts["atlas.coordinates"]
        for (node, expected) in [("3370529349", "24.677459"), ("14060887993", "24.677008")] {
            let all = app.buttons["atlas.door.list"]
            XCTAssertTrue(all.waitForExistence(timeout: 5))
            all.tap()
            let button = app.buttons["atlas.entrance.node:" + node]
            XCTAssertTrue(button.waitForExistence(timeout: 6))
            if !button.isHittable { app.swipeUp() }
            button.tap()
            let changed = XCTNSPredicateExpectation(predicate: NSPredicate(format: "label CONTAINS %@", expected),
                                                     object: coordinates)
            XCTAssertEqual(XCTWaiter.wait(for: [changed], timeout: 8), .completed)
            XCTAssertTrue(app.buttons["atlas.door.node:" + node].isSelected)
        }
        app.buttons["journey.from"].tap()
        XCTAssertFalse(app.buttons["booking.search"].exists)
    }
}
