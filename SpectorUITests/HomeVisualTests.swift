import XCTest

/// These journeys use bundled places and local demo offers. Neither remote
/// search results nor a location permission prompt is required to continue.
final class HomeVisualTests: XCTestCase {
    override func setUpWithError() throws { continueAfterFailure = false }

    @MainActor
    func testNavigatorRoundTripWithoutBooking() {
        let app = XCUIApplication()
        app.launchArguments = ["-AppleLanguages", "(ru)", "-AppleLocale", "ru_RU", "-language", "ru",
                               "-isolatedUnpairedUITest"]
        app.launch()
        XCTAssertTrue(app.buttons["booking.search"].waitForExistence(timeout: 10))
        let tile = visibleButton("home.card.navigator", in: app, scroll: true)
        XCTAssertEqual(tile.label, "Навигатор")
        capture("navigator-home", in: app)
        tile.tap()
        XCTAssertTrue(app.buttons["atlas.close"].waitForExistence(timeout: 12))
        capture("navigator-city", in: app)
        tap("atlas.close", in: app)
        XCTAssertTrue(app.buttons["booking.search"].waitForExistence(timeout: 8))
        XCTAssertTrue(app.buttons["home.call"].exists)
        XCTAssertFalse(app.buttons["launch.connect"].exists)
    }

    @MainActor
    private func openNavigator() -> XCUIApplication {
        let app = XCUIApplication()
        app.launchArguments = ["-AppleLanguages", "(en)", "-AppleLocale", "en_US", "-language", "en",
                               "-isolatedUnpairedUITest"]
        app.launch()
        XCTAssertTrue(app.buttons["booking.search"].waitForExistence(timeout: 10))
        tap("home.card.navigator", in: app, scroll: true)
        let map = app.buttons["atlas.attribution"]
        let rendered = XCTNSPredicateExpectation(
            predicate: NSPredicate(format: "exists == true AND value CONTAINS '.json|'"), object: map)
        XCTAssertEqual(XCTWaiter.wait(for: [rendered], timeout: 25), .completed)
        return app
    }

    @MainActor
    private func openNavigatorSearch(_ query: String) -> XCUIApplication {
        let app = openNavigator()
        tap("atlas.search", in: app)
        let input = app.textFields["atlas.query"]
        XCTAssertTrue(input.waitForExistence(timeout: 8))
        input.tap()
        input.typeText(query)
        return app
    }

    // DEBUG publishes region|style|longitude,latitude,zoom|routeVertexCount
    // only after the current map has rendered. Reject loading and error text.
    private struct RenderedCamera: Equatable {
        let region: String
        let style: String
        let longitude: Double
        let latitude: Double
        let zoom: Double

        init?(_ value: String) {
            let parts = value.components(separatedBy: "|")
            guard parts.count == 4, parts[1].hasSuffix(".json"), parts[3] == "0" else { return nil }
            let position = parts[2].components(separatedBy: ",")
            guard position.count == 3, let x = Double(position[0]), let y = Double(position[1]),
                  let level = Double(position[2]), x.isFinite, y.isFinite, level.isFinite else { return nil }
            region = parts[0]
            style = parts[1]
            longitude = x
            latitude = y
            zoom = level
        }
    }

    @MainActor
    private func camera(in app: XCUIApplication, after action: String,
                        matching: (RenderedCamera) -> Bool = { _ in true }) async throws -> RenderedCamera {
        let map = app.buttons["atlas.attribution"]
        let clock = ContinuousClock()
        let deadline = clock.now.advanced(by: .seconds(25))
        var candidate: RenderedCamera?
        var since = clock.now
        var last = ""
        var settled: RenderedCamera?
        while clock.now < deadline {
            last = map.exists ? (map.value as? String ?? "") : ""
            if let sample = RenderedCamera(last), matching(sample) {
                if sample != candidate {
                    candidate = sample
                    since = clock.now
                } else if since.duration(to: clock.now) >= .milliseconds(700) {
                    // Wait beyond the longest programmatic ease. A target
                    // echoed before a late camera callback is not a pass.
                    settled = sample
                    break
                }
            } else {
                candidate = nil
            }
            try await Task.sleep(for: .milliseconds(120))
        }
        return try XCTUnwrap(settled, "Camera did not settle after " + action + ". Last value " + last)
    }

    @MainActor
    private func layerAction(_ id: String, in app: XCUIApplication) {
        tap("atlas.layers", in: app)
        // The system can expose menu commands as buttons or menu items.
        if id == "atlas.zoom.in" {
            // At initial north-up the reset command can be disabled.
            let north = app.descendants(matching: .any).matching(identifier: "atlas.north").firstMatch
            XCTAssertTrue(north.waitForExistence(timeout: 8), "North reset missing from camera controls")
        }
        let item = app.descendants(matching: .any).matching(identifier: id).firstMatch
        let enabled = XCTNSPredicateExpectation(
            predicate: NSPredicate(format: "exists == true AND enabled == true AND hittable == true"),
            object: item)
        XCTAssertEqual(XCTWaiter.wait(for: [enabled], timeout: 10), .completed, id)
        item.tap()
    }

    @MainActor
    private func checkCenter(_ actual: RenderedCamera, matches expected: RenderedCamera) {
        XCTAssertEqual(actual.region, expected.region)
        // Values are rounded to five decimal places in the DEBUG readout.
        XCTAssertEqual(actual.longitude, expected.longitude, accuracy: 0.00003)
        XCTAssertEqual(actual.latitude, expected.latitude, accuracy: 0.00003)
    }

    @MainActor
    func testNavigatorGuestRouteTransfersOnlyStopsToDraft() {
        let app = plannedNavigatorRoute()
        tap("taxi.start", in: app, scroll: true)
        _ = visibleButton("booking.home", in: app)
        let pickup = visibleButton("booking.pickup", in: app)
        let destination = visibleButton("booking.destination", in: app)
        XCTAssertTrue(pickup.label.contains("Riyadh"), pickup.label)
        XCTAssertTrue(destination.label.contains("Diriyah"), destination.label)
        XCTAssertFalse(app.buttons["booking.confirm"].exists)
        XCTAssertFalse(app.secureTextFields["launch.code"].exists)
        XCTAssertFalse(app.buttons["drive.end"].exists)
        capture("navigator-guest-handoff", in: app)
        tap("booking.home", in: app)
        _ = visibleButton("home.card.navigator", in: app, scroll: true)
        XCTAssertFalse(app.buttons["booking.confirm"].exists)
    }

    @MainActor
    func testNavigatorRaisedMarkerRestoresOnePlaceWithoutReplacingIt() {
        let app = openNavigatorCard("Pampa Grill", id: "0073a194-5697-45c9-a8b5-48ca7ce2bfd7")
        let markers = app.descendants(matching: .any).matching(identifier: "atlas.selectedMarker")
        let marker = markers.firstMatch
        XCTAssertTrue(marker.waitForExistence(timeout: 8))
        let expected = marker.label
        let originalTitle = app.staticTexts["atlas.name"].label
        XCTAssertEqual(originalTitle, "Pampa Grill")
        XCTAssertTrue(expected.contains("Pampa Grill"), expected)
        // A short pan leaves the original place inside the exposed viewport.
        let drag = app.coordinate(withNormalizedOffset: CGVector(dx: 0.28, dy: 0.31))
        drag.press(forDuration: 0.12, thenDragTo: app.coordinate(withNormalizedOffset: CGVector(dx: 0.41, dy: 0.31)),
                   withVelocity: .slow, thenHoldForDuration: 0.25)
        waitForCardHeight("compact", in: app)
        XCTAssertEqual(markers.count, 1)
        // The upper disc occupies the first 60 points of the 150 pt annotation.
        marker.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.20)).tap()
        waitForCardHeight("middle", in: app)
        XCTAssertEqual(markers.count, 1)
        XCTAssertEqual(marker.label, expected)
        XCTAssertEqual(app.staticTexts["atlas.name"].label, originalTitle)
        _ = visibleButton("journey.to", in: app)
        tap("atlas.card.back", in: app)
        assertSearchRestored("Pampa Grill", result: "0073a194-5697-45c9-a8b5-48ca7ce2bfd7", in: app)
        XCTAssertFalse(app.buttons["booking.confirm"].exists)
    }

    @MainActor
    func testNavigatorArabicTileAndBackWithLargeType() {
        let app = XCUIApplication()
        app.launchArguments = ["-AppleLanguages", "(en)", "-AppleLocale", "en_US", "-language", "ar",
                               "-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryAccessibilityXL",
                               "-isolatedUnpairedUITest"]
        app.launch()
        XCTAssertTrue(app.buttons["booking.search"].waitForExistence(timeout: 10))
        let tile = visibleButton("home.card.navigator", in: app, scroll: true)
        XCTAssertEqual(tile.label, "الملاحة")
        tile.tap()
        tap("atlas.search", in: app)
        let field = app.textFields["atlas.query"]
        XCTAssertTrue(field.waitForExistence(timeout: 8))
        field.tap()
        field.typeText("Pampa Grill")
        let id = "0073a194-5697-45c9-a8b5-48ca7ce2bfd7"
        tap("atlas.result." + id, in: app)
        waitForCardHeight("large", in: app)
        let title = app.staticTexts["atlas.name"].firstMatch
        XCTAssertTrue(title.waitForExistence(timeout: 6))
        XCTAssertFalse(title.label.isEmpty)
        capture("navigator-large-rtl", in: app)
        tap("atlas.card.back", in: app)
        assertSearchRestored("Pampa Grill", result: id, in: app)
        tap("atlas.sheet.close", in: app)
        tap("atlas.close", in: app)
        XCTAssertTrue(app.buttons["booking.search"].waitForExistence(timeout: 10))
        XCTAssertFalse(app.buttons["booking.confirm"].exists)
    }

    @MainActor
    func testNavigatorZoomStepsKeepFractionalScaleAndCenter() async throws {
        let app = openNavigator()
        let start = try await camera(in: app, after: "opening the city")
        layerAction("atlas.zoom.in", in: app)
        let closer = try await camera(in: app, after: "zoom in") { abs($0.zoom - start.zoom - 1) <= 0.02 }
        XCTAssertEqual(closer.zoom, start.zoom + 1, accuracy: 0.02)
        checkCenter(closer, matches: start)
        XCTAssertEqual(closer.style, start.style)
        capture("navigator-zoom-in", in: app)

        layerAction("atlas.zoom.out", in: app)
        let restored = try await camera(in: app, after: "zoom out") { abs($0.zoom - start.zoom) <= 0.02 }
        XCTAssertEqual(restored.zoom, start.zoom, accuracy: 0.02)
        checkCenter(restored, matches: start)
        XCTAssertFalse(app.buttons["atlas.card.close"].exists)
        tap("atlas.close", in: app)
        _ = visibleButton("booking.search", in: app)
        XCTAssertFalse(app.buttons["booking.confirm"].exists)
    }

    @MainActor
    func testNavigatorPanAndStyleReloadPreserveManualViewport() async throws {
        let app = openNavigator()
        let start = try await camera(in: app, after: "opening the city")
        let origin = app.coordinate(withNormalizedOffset: CGVector(dx: 0.31, dy: 0.31))
        let end = app.coordinate(withNormalizedOffset: CGVector(dx: 0.65, dy: 0.31))
        origin.press(forDuration: 0.08, thenDragTo: end)
        // A vertical inset adjustment alone must not count as a horizontal pan.
        let moved = try await camera(in: app, after: "horizontal pan") {
            abs($0.longitude - start.longitude) > 0.0002
        }
        XCTAssertEqual(moved.zoom, start.zoom, accuracy: 0.02)
        XCTAssertFalse(app.buttons["atlas.card.close"].exists)
        capture("navigator-manual-pan", in: app)

        let driving = moved.style.contains("drive-")
        layerAction(driving ? "mode.standard" : "mode.driving", in: app)
        let switched = try await camera(in: app, after: "changing map style") {
            $0.style.contains("drive-") != driving
        }
        checkCenter(switched, matches: moved)
        XCTAssertEqual(switched.zoom, moved.zoom, accuracy: 0.02)
        layerAction(driving ? "mode.driving" : "mode.standard", in: app)
        let restored = try await camera(in: app, after: "restoring map style") { $0.style == moved.style }
        checkCenter(restored, matches: moved)
        XCTAssertEqual(restored.zoom, moved.zoom, accuracy: 0.02)
        XCTAssertFalse(app.buttons["atlas.card.close"].exists)
        tap("atlas.close", in: app)
        _ = visibleButton("booking.search", in: app)
        XCTAssertFalse(app.buttons["booking.confirm"].exists)
    }

    // Both paths are built from bundled place IDs and do not require location
    // permission, pairing or an order. Do not advance through start consent.
    @MainActor
    private func plannedNavigatorRoute() -> XCUIApplication {
        let app = openNavigatorSearch("Riyadh")
        tap("atlas.result.node:315358390", in: app)
        tap("journey.from", in: app)
        tap("atlas.search", in: app)
        let query = app.textFields["atlas.query"]
        XCTAssertTrue(query.waitForExistence(timeout: 10))
        query.tap()
        query.typeText("Diriyah")
        tap("atlas.result.node:1236703790", in: app)
        tap("journey.to", in: app)
        let distance = app.buttons["journey.priority.distance"]
        let result = XCTNSPredicateExpectation(
            predicate: NSPredicate(format: "exists == true AND enabled == true AND value CONTAINS '22.9'"),
            object: distance)
        XCTAssertEqual(XCTWaiter.wait(for: [result], timeout: 25), .completed)
        tap("journey.priority.distance", in: app)
        XCTAssertTrue(distance.isSelected)
        return app
    }

    @MainActor
    func testNavigatorPanAndSearchRetainRouteAndSelectedPriority() {
        let app = plannedNavigatorRoute()
        let option = app.buttons["journey.priority.distance"]
        let value = option.value as? String
        capture("navigator-route-options", in: app)
        let start = app.coordinate(withNormalizedOffset: CGVector(dx: 0.32, dy: 0.29))
        let finish = app.coordinate(withNormalizedOffset: CGVector(dx: 0.62, dy: 0.29))
        start.press(forDuration: 0.08, thenDragTo: finish)
        _ = visibleButton("journey.compact", in: app)
        XCTAssertFalse(app.buttons["drive.launch"].exists)
        capture("navigator-route-compact", in: app)
        tap("journey.compact", in: app)
        _ = visibleButton("journey.stops", in: app)
        tap("atlas.search", in: app)
        tap("atlas.sheet.close", in: app)
        _ = visibleButton("journey.priority.distance", in: app)
        XCTAssertTrue(option.isSelected)
        XCTAssertEqual(option.value as? String, value)
        tap("journey.fit", in: app)
        tap("drive.launch", in: app)
        let consent = app.alerts.firstMatch
        XCTAssertTrue(consent.waitForExistence(timeout: 8))
        consent.buttons["Back"].tap()
        XCTAssertTrue(option.isSelected)
        XCTAssertFalse(app.buttons["drive.end"].exists)
        XCTAssertFalse(app.buttons["booking.confirm"].exists)
    }

    @MainActor
    func testNavigatorExpandedRoadReturnsToSelectedOption() {
        let app = plannedNavigatorRoute()
        let option = app.buttons["journey.priority.distance"]
        let expected = option.value as? String
        let stops = visibleButton("journey.stops", in: app)
        let start = stops.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
        start.press(forDuration: 0.06, thenDragTo:
            app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.15)))
        let segment = visibleButton("journey.part.0", in: app, scroll: true)
        XCTAssertTrue(segment.label.contains("From route start"), segment.label)
        capture("navigator-expanded-roads", in: app)
        segment.tap()
        _ = visibleButton("road.part.close", in: app)
        capture("navigator-highlighted-road", in: app)
        tap("road.part.close", in: app)
        _ = visibleButton("journey.priority.distance", in: app)
        XCTAssertTrue(option.isSelected)
        XCTAssertEqual(option.value as? String, expected)
        tap("journey.clear", in: app)
        _ = visibleButton("atlas.search", in: app)
        XCTAssertFalse(option.exists)
        XCTAssertFalse(app.buttons["drive.launch"].exists)
        XCTAssertFalse(app.buttons["booking.confirm"].exists)
    }

    @MainActor
    private func openNavigatorCard(_ query: String, id: String) -> XCUIApplication {
        let app = openNavigatorSearch(query)
        tap("atlas.result." + id, in: app)
        waitForCardHeight("middle", in: app)
        return app
    }

    @MainActor
    private func waitForRemoval(_ element: XCUIElement, _ id: String) {
        let removed = XCTNSPredicateExpectation(predicate: NSPredicate(format: "exists == false"), object: element)
        XCTAssertEqual(XCTWaiter.wait(for: [removed], timeout: 8), .completed, id)
    }

    @MainActor
    private func assertSearchRestored(_ query: String, result: String, in app: XCUIApplication) {
        let restored = XCTNSPredicateExpectation(
            predicate: NSPredicate(format: "exists == true AND hittable == true AND value == %@", query),
            object: app.textFields["atlas.query"])
        XCTAssertEqual(XCTWaiter.wait(for: [restored], timeout: 10), .completed)
        _ = visibleButton("atlas.result." + result, in: app)
        waitForRemoval(app.buttons["journey.to"], "journey.to")
        XCTAssertFalse(app.buttons["booking.confirm"].exists)
    }

    @MainActor
    func testNavigatorEditingDiscardsCorrectionAndBackRestoresResults() {
        let app = openNavigatorSearch("RUH Termianl 1")
        let field = app.textFields["atlas.query"]
        let suggestion = app.buttons["atlas.suggestion"].firstMatch
        let correction = XCTNSPredicateExpectation(
            predicate: NSPredicate(format: "exists == true AND hittable == true AND label CONTAINS %@", "Terminal 1"),
            object: suggestion)
        XCTAssertEqual(XCTWaiter.wait(for: [correction], timeout: 10), .completed)
        XCTAssertEqual(field.value as? String, "RUH Termianl 1")
        XCTAssertFalse(app.buttons["journey.from"].exists)

        // Continue editing without accepting the proposed terminal.
        field.typeText(" zzzzzz")
        waitForRemoval(suggestion, "atlas.suggestion")
        tap("atlas.query.clear", in: app)
        waitForRemoval(app.buttons["atlas.query.clear"], "atlas.query.clear")
        let id = "0073a194-5697-45c9-a8b5-48ca7ce2bfd7"
        field.typeText("Pampa Grill")
        tap("atlas.result." + id, in: app)
        waitForCardHeight("middle", in: app)
        XCTAssertEqual(app.staticTexts["atlas.name"].label, "Pampa Grill")
        tap("atlas.card.back", in: app)
        assertSearchRestored("Pampa Grill", result: id, in: app)
        XCTAssertFalse(suggestion.exists)
        XCTAssertFalse(app.buttons["atlas.result.way:80575197"].exists)
        capture("navigator-search-restored", in: app)
    }

    @MainActor
    func testNavigatorCategoryChangeAndReturnThroughMap() {
        let app = openNavigatorSearch("Coffee")
        let cafe = "60e3d79e-64f4-46f9-9cc6-b4e21cc6c18b"
        let restaurant = "057b7a9d-d1cf-4862-89d9-58dd822ed610"
        tap("atlas.categoryShortcut", in: app)
        _ = visibleButton("atlas.near.result." + cafe, in: app)
        XCTAssertTrue(app.buttons["atlas.near.coffee"].isSelected)
        tap("atlas.near.food", in: app)
        _ = visibleButton("atlas.near.result." + restaurant, in: app)
        waitForRemoval(app.buttons["atlas.near.result." + cafe], "previous coffee result")
        XCTAssertTrue(app.buttons["atlas.near.food"].isSelected)
        tap("atlas.near.show", in: app)
        let mapRow = "atlas.map.result." + restaurant
        tap(mapRow, in: app)
        waitForCardHeight("middle", in: app)
        XCTAssertTrue(app.staticTexts["atlas.name"].label.contains("Raising Cane"))
        tap("atlas.card.back", in: app)
        _ = visibleButton(mapRow, in: app)
        XCTAssertFalse(app.buttons["atlas.map.result." + cafe].exists)
        capture("navigator-food-map-restored", in: app)
        tap("atlas.near.list", in: app)
        _ = visibleButton("atlas.near.result." + restaurant, in: app)
        XCTAssertTrue(app.buttons["atlas.near.food"].isSelected)
        XCTAssertFalse(app.buttons["atlas.near.result." + cafe].exists)
        XCTAssertFalse(app.buttons["booking.confirm"].exists)
    }

    @MainActor
    func testNavigatorKeyboardSubmitShowsResultsOnMapAndRestoresQuery() {
        let id = "0073a194-5697-45c9-a8b5-48ca7ce2bfd7"
        let app = openNavigatorSearch("Pampa Grill")
        _ = visibleButton("atlas.result." + id, in: app)
        app.textFields["atlas.query"].typeText("\n")
        _ = visibleButton("atlas.map.result." + id, in: app)
        XCTAssertFalse(app.buttons["atlas.card.close"].exists)
        XCTAssertFalse(app.buttons["journey.from"].exists)
        capture("navigator-query-map", in: app)
        tap("atlas.near.list", in: app)
        assertSearchRestored("Pampa Grill", result: id, in: app)
        tap("atlas.result." + id, in: app)
        waitForCardHeight("middle", in: app)
        tap("atlas.card.back", in: app)
        assertSearchRestored("Pampa Grill", result: id, in: app)
        tap("atlas.sheet.close", in: app)
        _ = visibleButton("atlas.map.result." + id, in: app)
        XCTAssertFalse(app.buttons["booking.confirm"].exists)
    }

    @MainActor
    private func waitForCardHeight(_ height: String, in app: XCUIApplication) {
        let settled = XCTNSPredicateExpectation(
            predicate: NSPredicate(format: "exists == true AND hittable == true AND value == %@", height),
            object: app.buttons["atlas.card.expand"])
        XCTAssertEqual(XCTWaiter.wait(for: [settled], timeout: 10), .completed, height)
    }

    @MainActor
    func testNavigatorPanKeepsPlaceAndSearchCancelRestoresCard() {
        let app = openNavigatorCard("Pampa Grill", id: "0073a194-5697-45c9-a8b5-48ca7ce2bfd7")
        let name = app.staticTexts["atlas.name"]
        XCTAssertTrue(name.waitForExistence(timeout: 10))
        let expected = name.label
        XCTAssertTrue(expected.contains("Pampa Grill"))
        _ = visibleButton("journey.to", in: app)
        let marker = app.descendants(matching: .any)["atlas.selectedMarker"].firstMatch
        XCTAssertTrue(marker.waitForExistence(timeout: 6))
        XCTAssertTrue(marker.label.contains("Pampa Grill"))
        let oneBadge = app.descendants(matching: .any).matching(identifier: "atlas.selectedMarker")
        XCTAssertEqual(oneBadge.count, 1)
        capture("navigator-place", in: app)

        // Drag a clear area of the map. This must not create a new pin.
        let origin = app.coordinate(withNormalizedOffset: CGVector(dx: 0.30, dy: 0.31))
        let end = app.coordinate(withNormalizedOffset: CGVector(dx: 0.66, dy: 0.32))
        origin.press(forDuration: 0.08, thenDragTo: end)
        let hidden = XCTNSPredicateExpectation(predicate: NSPredicate(format: "exists == false"),
                                                object: app.buttons["journey.to"])
        XCTAssertEqual(XCTWaiter.wait(for: [hidden], timeout: 5), .completed)
        waitForCardHeight("compact", in: app)
        XCTAssertTrue(name.exists)
        XCTAssertEqual(name.label, expected)
        capture("navigator-compact", in: app)
        tap("atlas.card.expand", in: app)
        _ = visibleButton("journey.to", in: app)
        waitForCardHeight("middle", in: app)
        tap("atlas.card.expand", in: app)
        waitForCardHeight("large", in: app)
        capture("navigator-expanded", in: app)
        tap("atlas.card.expand", in: app)
        waitForCardHeight("middle", in: app)
        tap("atlas.search", in: app)
        tap("atlas.sheet.close", in: app)
        XCTAssertTrue(name.waitForExistence(timeout: 8))
        XCTAssertEqual(name.label, expected)
        XCTAssertTrue(marker.waitForExistence(timeout: 6))
        XCTAssertEqual(oneBadge.count, 1)
        tap("atlas.card.close", in: app)
        let retired = XCTNSPredicateExpectation(predicate: NSPredicate(format: "exists == false"), object: marker)
        XCTAssertEqual(XCTWaiter.wait(for: [retired], timeout: 5), .completed)
        _ = visibleButton("atlas.favorites", in: app)
        tap("atlas.close", in: app)
        XCTAssertTrue(app.buttons["booking.search"].waitForExistence(timeout: 10))
        XCTAssertFalse(app.buttons["booking.confirm"].exists)
    }

    @MainActor
    func testNavigatorBackRestoresExpandedVenueWithoutBuildingEntrance() {
        let app = openNavigatorCard("Pampa Grill", id: "0073a194-5697-45c9-a8b5-48ca7ce2bfd7")
        tap("atlas.card.expand", in: app)
        waitForCardHeight("large", in: app)
        let noDoors = app.descendants(matching: .any)["atlas.card.noDoors"].firstMatch
        XCTAssertTrue(noDoors.waitForExistence(timeout: 6))
        let building = "atlas.building.way:1380326963"
        let row = app.buttons[building]
        let scroll = app.scrollViews["atlas.card.scroll"]
        XCTAssertTrue(scroll.waitForExistence(timeout: 6))
        for _ in 0..<4 {
            if row.exists && row.isHittable { break }
            let start = scroll.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.75))
            start.press(forDuration: 0.06, thenDragTo: scroll.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.4)))
        }
        tap(building, in: app)
        let door = "atlas.door.node:14429136628"
        tap(door, in: app)
        let selected = XCTNSPredicateExpectation(predicate: NSPredicate(format: "selected == true"),
                                                 object: app.buttons[door])
        XCTAssertEqual(XCTWaiter.wait(for: [selected], timeout: 8), .completed)
        waitForCardHeight("large", in: app)
        tap("atlas.card.expand", in: app)
        waitForCardHeight("middle", in: app)
        tap("atlas.card.back", in: app)
        waitForCardHeight("large", in: app)
        // Do not scroll here. Returning must restore the row that opened the building.
        _ = visibleButton(building, in: app)
        XCTAssertEqual(app.staticTexts["atlas.name"].label, "Pampa Grill")
        XCTAssertTrue(noDoors.exists)
        XCTAssertFalse(app.buttons[door].exists)
        capture("navigator-venue-return", in: app)
    }

    @MainActor
    func testNavigatorEntranceListUpdatesCoordinatesAndSurvivesSearchWithoutBooking() {
        let app = openNavigatorCard("7054 Amr Bin Umaia Azzamri Road", id: "way:330086856")
        let coordinates = app.staticTexts["atlas.coordinates"]
        let firstDoor = "3370529349"
        let secondDoor = "14060887993"
        let list = app.buttons["atlas.door.list"]
        let resize = app.buttons["atlas.card.expand"]
        for (node, latitude) in [(firstDoor, "24.677459"), (secondDoor, "24.677008")] {
            if (!list.exists || !list.isHittable), resize.value as? String == "middle" {
                tap("atlas.card.expand", in: app)
                waitForCardHeight("large", in: app)
            }
            tap("atlas.door.list", in: app)
            let reset = visibleButton("atlas.door.reset", in: app)
            let entry = "atlas.entrance.node:" + node
            let option = app.buttons[entry]
            if !option.exists || !option.isHittable { reset.swipeUp() }
            tap(entry, in: app)
            let dismissed = XCTNSPredicateExpectation(predicate: NSPredicate(format: "exists == false"), object: option)
            XCTAssertEqual(XCTWaiter.wait(for: [dismissed], timeout: 8), .completed)
            let changed = XCTNSPredicateExpectation(
                predicate: NSPredicate(format: "exists == true AND label BEGINSWITH %@", latitude), object: coordinates)
            XCTAssertEqual(XCTWaiter.wait(for: [changed], timeout: 8), .completed, node)
            XCTAssertTrue(app.buttons["atlas.door.node:" + node].isSelected)
        }
        XCTAssertFalse(app.buttons["atlas.door.node:" + firstDoor].isSelected)
        let chosen = coordinates.label
        if resize.value as? String == "large" {
            tap("atlas.card.expand", in: app)
        }
        waitForCardHeight("middle", in: app)
        tap("atlas.search", in: app)
        XCTAssertTrue(app.textFields["atlas.query"].waitForExistence(timeout: 8))
        tap("atlas.sheet.close", in: app)
        waitForCardHeight("middle", in: app)
        XCTAssertEqual(coordinates.label, chosen)
        XCTAssertTrue(app.buttons["atlas.door.node:" + secondDoor].isSelected)
        _ = visibleButton("journey.to", in: app)
        capture("navigator-entrance-return", in: app)
        tap("atlas.card.close", in: app)
        _ = visibleButton("atlas.favorites", in: app)
        tap("atlas.close", in: app)
        _ = visibleButton("booking.search", in: app)
        XCTAssertFalse(app.buttons["booking.review"].exists)
        XCTAssertFalse(app.buttons["booking.confirm"].exists)
        XCTAssertFalse(app.staticTexts["booking.activeStatus"].exists)
    }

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

#if DEBUG && SPECTOR_NAVIGATOR_PERFORMANCE
/// Opt in on a physical iPhone via SpectorVisualQA. Debug enables the isolated
/// guest and the rendered-camera readout. Use the same optimization and device
/// settings for both builds. Keep screenshots and setup out of each interval.
final class NavigatorPerformanceTests: XCTestCase {
    private let restaurantID = "0073a194-5697-45c9-a8b5-48ca7ce2bfd7"

    override func setUpWithError() throws { continueAfterFailure = false }

    @MainActor
    private func waitUntil(_ element: XCUIElement,
                           _ condition: NSPredicate = NSPredicate(format: "exists == true AND enabled == true AND hittable == true"),
                           timeout: TimeInterval = 12, file: StaticString = #filePath, line: UInt = #line) {
        let ready = XCTNSPredicateExpectation(predicate: condition, object: element)
        XCTAssertEqual(XCTWaiter.wait(for: [ready], timeout: timeout), .completed,
                       condition.predicateFormat, file: file, line: line)
    }

    @MainActor
    private func launchNavigator() -> XCUIApplication {
        let app = XCUIApplication()
        app.launchArguments = ["-AppleLanguages", "(en)", "-AppleLocale", "en_US", "-language", "en",
                               "-isolatedUnpairedUITest", "-verifyNavigatorCartography",
                               "-spector.cartography.theme", "day", "-spector.cartography.drive", "NO"]
        app.launch()
        XCTAssertTrue(app.buttons["booking.search"].waitForExistence(timeout: 10))
        let tile = app.buttons["home.card.navigator"]
        for _ in 0..<3 {
            if tile.exists && tile.isHittable { break }
            let start = app.coordinate(withNormalizedOffset: CGVector(dx: 0.48, dy: 0.79))
            let end = app.coordinate(withNormalizedOffset: CGVector(dx: 0.48, dy: 0.33))
            start.press(forDuration: 0.06, thenDragTo: end)
        }
        waitUntil(tile)
        tile.tap()
        waitUntil(app.buttons["atlas.attribution"], NSPredicate(
            format: "exists == true AND value BEGINSWITH 'sa-riyadh-ruh|navigator-03/style-en.json|'"), timeout: 25)
        return app
    }

    @MainActor
    private func search(_ query: String, id: String, in app: XCUIApplication) -> XCUIElement {
        let search = app.buttons["atlas.search"]
        waitUntil(search)
        search.tap()
        let field = app.textFields["atlas.query"]
        waitUntil(field)
        field.tap()
        field.typeText(query)
        let row = app.buttons["atlas.result." + id]
        waitUntil(row)
        return row
    }

    @MainActor
    private func measureJourney(in app: XCUIApplication, prepare: @escaping () -> Void = {},
                                perform: @escaping () -> Void, verify: @escaping () -> Void) {
        // Wall time includes XCTest input delivery and UI synchronization.
        // All process-specific metrics explicitly target Spector, not the runner.
        var metrics: [any XCTMetric] = [
            XCTClockMetric(), XCTCPUMetric(application: app), XCTMemoryMetric(application: app)
        ]
        #if compiler(>=6.2)
        if #available(iOS 26.0, *) { metrics.append(XCTHitchMetric(application: app)) }
        #endif
        let options = XCTMeasureOptions()
        options.iterationCount = 5 // XCTest discards one additional warm-up.
        options.invocationOptions = [.manuallyStart, .manuallyStop]
        measure(metrics: metrics, options: options) {
            prepare()
            self.startMeasuring()
            perform()
            self.stopMeasuring()
            verify()
            XCTAssertFalse(app.buttons["booking.confirm"].exists)
        }
    }

    @MainActor
    private func expectHeight(_ height: String, on button: XCUIElement) {
        waitUntil(button, NSPredicate(format: "exists == true AND hittable == true AND value == %@", height))
    }

    @MainActor
    func testPlaceAndReturnToSearch() {
        let app = launchNavigator()
        let result = search("Pampa Grill", id: restaurantID, in: app)
        let resize = app.buttons["atlas.card.expand"]
        let back = app.buttons["atlas.card.back"]
        measureJourney(in: app, perform: {
            result.tap()
            self.expectHeight("middle", on: resize)
            back.tap()
            self.waitUntil(result)
        }, verify: {
            XCTAssertEqual(app.textFields["atlas.query"].value as? String, "Pampa Grill")
            XCTAssertFalse(app.buttons["journey.to"].exists)
        })
    }

    @MainActor
    func testMapDragAndSheetDetents() {
        let app = launchNavigator()
        let result = search("Pampa Grill", id: restaurantID, in: app)
        let resize = app.buttons["atlas.card.expand"]
        let origin = app.coordinate(withNormalizedOffset: CGVector(dx: 0.30, dy: 0.31))
        let end = app.coordinate(withNormalizedOffset: CGVector(dx: 0.66, dy: 0.32))
        let map = app.buttons["atlas.attribution"]
        func longitude() -> Double? {
            guard let value = map.value as? String else { return nil }
            let fields = value.components(separatedBy: "|")
            guard fields.count == 4, fields[3] == "0" else { return nil }
            return fields[2].components(separatedBy: ",").first.flatMap { Double($0) }
        }
        var initial: Double?
        var initialPrefix: String?
        measureJourney(in: app, prepare: {
            // Re-open the same place to reset the camera before every pan.
            result.tap()
            self.expectHeight("middle", on: resize)
            self.waitUntil(app.buttons["journey.to"])
            initial = longitude()
            initialPrefix = (map.value as? String)?.components(separatedBy: ",").first
            XCTAssertNotNil(initial)
            XCTAssertNotNil(initialPrefix)
        }, perform: {
            origin.press(forDuration: 0.08, thenDragTo: end)
            self.expectHeight("compact", on: resize)
            for height in ["middle", "large", "middle"] {
                resize.tap()
                self.expectHeight(height, on: resize)
            }
        }, verify: {
            // The settled viewport arrives independently of the sheet. Keep
            // this wait outside the measured gesture and detent transitions.
            if let prefix = initialPrefix {
                self.waitUntil(map, NSPredicate(format:
                    "exists == true AND value BEGINSWITH 'sa-riyadh-ruh|navigator-03/style-en.json|' AND NOT (value BEGINSWITH %@)",
                    prefix + ","))
            }
            let moved = longitude()
            XCTAssertNotNil(moved)
            XCTAssertNotEqual(moved, initial)
            XCTAssertEqual(app.staticTexts["atlas.name"].label, "Pampa Grill")
            app.buttons["atlas.card.back"].tap()
            self.waitUntil(result)
        })
    }

    @MainActor
    func testSwitchCalculatedRoutes() {
        let app = launchNavigator()
        search("Riyadh", id: "node:315358390", in: app).tap()
        waitUntil(app.buttons["journey.from"])
        app.buttons["journey.from"].tap()
        search("Diriyah", id: "node:1236703790", in: app).tap()
        waitUntil(app.buttons["journey.to"])
        app.buttons["journey.to"].tap()
        let fastest = app.buttons["journey.priority.time"]
        let shortest = app.buttons["journey.priority.distance"]
        let calculated = NSPredicate(format: "exists == true AND enabled == true AND hittable == true AND value CONTAINS 'km'")
        waitUntil(fastest, calculated, timeout: 25)
        waitUntil(shortest, calculated, timeout: 25)
        XCTAssertTrue(fastest.isSelected)
        let fastestSummary = fastest.value as? String
        let shortestSummary = shortest.value as? String
        XCTAssertNotEqual(fastestSummary, shortestSummary)
        measureJourney(in: app, perform: {
            shortest.tap()
            XCTAssertTrue(shortest.isSelected)
            fastest.tap()
            XCTAssertTrue(fastest.isSelected)
        }, verify: {
            XCTAssertEqual(fastest.value as? String, fastestSummary)
            XCTAssertEqual(shortest.value as? String, shortestSummary)
            XCTAssertTrue(app.descendants(matching: .any)["journey.arrival"].firstMatch.exists)
            XCTAssertFalse(app.buttons["drive.end"].exists)
        })
    }
}
#endif
