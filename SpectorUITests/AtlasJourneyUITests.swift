import XCTest

final class AtlasJourneyUITests: XCTestCase {
    @MainActor
    func testRouteBeforePairingAndRegionReset() {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["-AppleLanguages", "(en)", "-AppleLocale", "en_US", "-language", "en", "-isolatedUnpairedUITest"]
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

        press("atlas.region")
        press("Tashkent")
        search("Fidoiylar 29", "relation:13068899")
        press("atlas.door.node:8990335511")
        press("journey.from")
        search("Tuzel 1 mavzesi 37a", "relation:10463661")
        press("journey.to")
        let result = app.buttons["journey.priority.time"]
        XCTAssertTrue(result.waitForExistence(timeout: 20))
        let first = result.value as? String ?? ""
        XCTAssertTrue(first.contains("km"))
        let arrival = app.descendants(matching: .any)["journey.arrival"].firstMatch
        XCTAssertTrue(arrival.waitForExistence(timeout: 8))
        XCTAssertTrue(arrival.label.contains("Arrival"), arrival.label)
        XCTAssertTrue(arrival.label.contains("Without traffic"), arrival.label)
        func ready(_ name: String) -> [String] {
            let button = app.buttons["atlas.attribution"]
            let predicate = NSPredicate(format: "value CONTAINS %@", name)
            let settled = XCTNSPredicateExpectation(predicate: predicate, object: button)
            XCTAssertEqual(XCTWaiter.wait(for: [settled], timeout: 30), .completed)
            return (button.value as? String ?? "").components(separatedBy: "|")
        }
        press("atlas.layers")
        press("mode.standard")
        press("atlas.layers")
        press("theme.day")
        let baseline = ready("style-en.json")
        XCTAssertEqual(baseline.count, 4)
        XCTAssertGreaterThan(Int(baseline.last ?? "") ?? 0, 2)
        for (option, file) in [("mode.driving", "drive-en.json"), ("theme.night", "drive-en-dark.json"),
                               ("mode.standard", "style-en-dark.json"), ("theme.day", "style-en.json")] {
            press("atlas.layers")
            press(option)
            let state = ready(file)
            XCTAssertEqual(Array(state.suffix(2)), Array(baseline.suffix(2)), "Camera or route changed")
            XCTAssertEqual(result.value as? String, first)
            XCTAssertTrue(app.buttons["journey.stops"].exists)
        }
        press("atlas.region")
        press("atlas.offline")
        let offlineStatus = app.descendants(matching: .any)["offline.status.uz-tashkent"].firstMatch
        XCTAssertTrue(offlineStatus.waitForExistence(timeout: 8))
        if !app.buttons["offline.refresh"].exists {
            XCTAssertFalse(app.buttons["offline.remove.uz-tashkent"].exists)
            XCTAssertFalse(app.buttons["offline.download.uz-tashkent"].exists)
            XCTAssertFalse(app.buttons["offline.import.uz-tashkent"].exists)
        }
        press("offline.close")
        XCTAssertEqual(Array(ready("style-en.json").suffix(2)), Array(baseline.suffix(2)))
        XCTAssertEqual(result.value as? String, first)
        // Pairing is optional. Closing it leaves the selected entrance and route alone.
        press("taxi.start")
        XCTAssertTrue(app.secureTextFields["launch.code"].waitForExistence(timeout: 6))
        XCTAssertFalse(app.buttons["launch.submit"].isEnabled)
        XCTAssertFalse(app.buttons["booking.search"].exists)
        press("launch.close")
        XCTAssertTrue(result.waitForExistence(timeout: 6))
        XCTAssertEqual(result.value as? String, first)
        press("launch.connect")
        XCTAssertTrue(app.secureTextFields["launch.code"].waitForExistence(timeout: 6))
        XCTAssertFalse(app.descendants(matching: .any)["taxi.pair"].exists)
        press("launch.close")
        press("journey.swap")
        let changed = XCTNSPredicateExpectation(
            predicate: NSPredicate(format: "exists == true AND selected == true AND value != %@ AND value CONTAINS 'km'", first), object: result)
        XCTAssertEqual(XCTWaiter.wait(for: [changed], timeout: 20), .completed)
        let reverse = result.value as? String ?? ""
        press("journey.priority.distance")
        let shorter = XCTNSPredicateExpectation(
            predicate: NSPredicate(format: "exists == true AND selected == true AND value != %@ AND value CONTAINS 'km'", reverse), object: app.buttons["journey.priority.distance"])
        XCTAssertEqual(XCTWaiter.wait(for: [shorter], timeout: 20), .completed)
        press("journey.fit")
        press("atlas.region")
        press("Riyadh")
        XCTAssertTrue(app.buttons["journey.begin"].waitForExistence(timeout: 15))
        XCTAssertFalse(result.exists)
        XCTAssertFalse(app.buttons["journey.verify"].exists)
        XCTAssertFalse(app.buttons["booking.search"].exists)
        XCTAssertTrue(app.buttons["launch.connect"].waitForExistence(timeout: 10))
    }

    @MainActor
    func testSaudiCoverageAndDirection() {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["-AppleLanguages", "(en)", "-AppleLocale", "en_US", "-language", "en", "-isolatedUnpairedUITest"]
        app.launch()
        func ready(_ element: XCUIElement) {
            let predicate = NSPredicate(format: "exists == true AND enabled == true AND hittable == true")
            let available = XCTNSPredicateExpectation(predicate: predicate, object: element)
            XCTAssertEqual(XCTWaiter.wait(for: [available], timeout: 20), .completed)
        }
        func tap(_ id: String) {
            let item = app.buttons[id].firstMatch
            ready(item)
            item.tap()
        }
        func assign(_ query: String, _ id: String, _ action: String) {
            tap("atlas.search")
            let field = app.textFields["atlas.query"]
            ready(field)
            field.tap()
            field.typeText(query)
            tap("atlas.result." + id)
            tap(action)
        }
        assign("Riyadh", "node:315358390", "journey.from")
        assign("Diriyah", "node:1236703790", "journey.to")
        let time = app.buttons["journey.priority.time"]
        let distance = app.buttons["journey.priority.distance"]
        ready(distance)
        XCTAssertTrue((time.value as? String)?.contains("26.2") == true)
        XCTAssertTrue((distance.value as? String)?.contains("22.9") == true)
        distance.tap()
        XCTAssertTrue(distance.isSelected)
        XCTAssertTrue(app.descendants(matching: .any)["journey.arrival"].firstMatch.exists)
        tap("drive.launch")
        let consent = app.alerts.firstMatch
        XCTAssertTrue(consent.waitForExistence(timeout: 8))
        consent.buttons["Back"].tap()
        XCTAssertTrue(distance.isSelected)
        tap("road.details")
        tap("road.list")
        tap("road.part.0")
        tap("road.part.close")
        XCTAssertTrue(distance.isSelected)
        tap("road.details")
        let startPoint = app.buttons["road.focus.start"]
        if !startPoint.isHittable { app.swipeUp() }
        tap("road.focus.start")
        tap("journey.fit")
        tap("journey.swap")
        let rerouted = XCTNSPredicateExpectation(
            predicate: NSPredicate(format: "exists == true AND value CONTAINS '21.6'"), object: distance)
        XCTAssertEqual(XCTWaiter.wait(for: [rerouted], timeout: 20), .completed)
        tap("journey.clear")
        assign("Riyadh", "node:315358390", "journey.from")
        assign("Jeddah", "n1933393717", "journey.to")
        let unavailable = app.staticTexts["journey.problem"]
        XCTAssertTrue(unavailable.waitForExistence(timeout: 20))
        XCTAssertTrue(unavailable.label.contains("road data"))
        XCTAssertFalse(time.exists)
        XCTAssertFalse(app.descendants(matching: .any)["journey.arrival"].firstMatch.exists)
        XCTAssertFalse(app.buttons["drive.launch"].exists)
        XCTAssertFalse(distance.exists)
        XCTAssertFalse(app.buttons["journey.verify"].exists)
        XCTAssertTrue(app.buttons["journey.stops"].exists)
        tap("journey.clear")
        assign("Diriyah", "n1236703790", "journey.to")
        assign("Riyadh", "n315358390", "journey.from")
        ready(distance)
        XCTAssertTrue((time.value as? String)?.contains("26.2") == true)
        XCTAssertFalse(app.buttons["booking.confirm"].exists)
    }
}
