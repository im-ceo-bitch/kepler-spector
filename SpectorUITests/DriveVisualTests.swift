import XCTest

/// Use the project's isolated demo trip. This exercises the passenger entry
/// point, a real MTKView, touch cancellation and return to the same order.
final class DriveVisualTests: XCTestCase {
    override func setUpWithError() throws { continueAfterFailure = false }

    @MainActor func testEnglishDrive() { exercise("en") }
    @MainActor func testRussianDrive() { exercise("ru") }
    @MainActor func testArabicDrive() { exercise("ar") }

    @MainActor private func exercise(_ language: String) {
        let app = XCUIApplication()
        app.launchArguments = ["-appearance", "dark", "-language", language, "-AppleLanguages", "(en)",
                               "-AppleLocale", "en_US", "-isolatedUITest"]
        app.launch()
        for id in ["booking.search", "address.example.kingdom", "booking.review", "booking.confirm", "active.drive"] {
            let button = app.buttons[id]
            XCTAssertTrue(button.waitForExistence(timeout: 16), id)
            for _ in 0..<4 where !button.isHittable {
                app.coordinate(withNormalizedOffset: CGVector(dx: 0.51, dy: 0.75))
                    .press(forDuration: 0.06, thenDragTo: app.coordinate(withNormalizedOffset: CGVector(dx: 0.51, dy: 0.28)))
            }
            XCTAssertTrue(button.isHittable, id)
            button.tap()
        }
        let gas = app.descendants(matching: .any)["drive.gas"]
        let brake = app.descendants(matching: .any)["drive.brake"]
        let left = app.descendants(matching: .any)["drive.left"]
        let right = app.descendants(matching: .any)["drive.right"]
        XCTAssertTrue(gas.waitForExistence(timeout: 40))
        for item in [gas, brake, right, left, app.buttons["drive.close"]] {
            XCTAssertTrue(item.isHittable)
            XCTAssertGreaterThanOrEqual(min(item.frame.height,item.frame.width), 43.5)
        }
        XCTAssertLessThan(left.frame.maxX, right.frame.minX)
        XCTAssertLessThan(right.frame.maxX, brake.frame.minX)
        XCTAssertLessThan(brake.frame.maxX, gas.frame.minX)
        capture(app, language + "-grid")
        for name in ["Mercedes", "Range Rover"] {
            let button = app.buttons["drive.next"]
            XCTAssertTrue(button.waitForExistence(timeout: 20))
            button.tap()
            let changed = XCTNSPredicateExpectation(predicate: NSPredicate(format: "exists == true AND label CONTAINS %@", name),
                                                    object: app.buttons["drive.vehicle"])
            XCTAssertEqual(XCTWaiter.wait(for: [changed], timeout: 20), .completed)
            XCTAssertTrue(gas.waitForExistence(timeout: 20))
        }
        XCTAssertTrue(app.buttons["drive.vehicle"].label.contains("Range Rover"))
        gas.press(forDuration: 2.0)
        XCTAssertFalse(app.buttons["drive.vehicle"].exists)
        capture(app, language + "-driving")
        app.buttons["drive.pause"].tap()
        let resume = app.buttons["drive.resume"]
        XCTAssertTrue(resume.waitForExistence(timeout: 6))
        capture(app, language + "-pause")
        resume.tap()
        XCTAssertTrue(gas.waitForExistence(timeout: 6))
        let status = app.buttons["drive.rideStatus"]
        XCTAssertTrue(status.waitForExistence(timeout: 5))
        status.tap()
        let play = app.buttons["active.drive"]
        XCTAssertTrue(play.waitForExistence(timeout: 8))
        XCTAssertFalse(gas.exists)
        if language == "en" {
            // The isolated demo has no live server. Advance only via its ordinary
            // booking UI, then reopen over the same assigned order.
            let next = app.buttons["active.advance"]
            XCTAssertTrue(next.waitForExistence(timeout: 8))
            next.tap()
            XCTAssertTrue(app.staticTexts["Driver assigned"].waitForExistence(timeout: 8))
            for _ in 0..<4 where !play.isHittable {
                app.coordinate(withNormalizedOffset: CGVector(dx: 0.51, dy: 0.72))
                    .press(forDuration: 0.06, thenDragTo: app.coordinate(withNormalizedOffset: CGVector(dx: 0.51, dy: 0.34)))
            }
            XCTAssertTrue(play.isHittable)
            play.tap()
            XCTAssertTrue(gas.waitForExistence(timeout: 40))
            XCTAssertTrue(status.label.contains("Driver assigned"))
            capture(app, "assigned")
            app.buttons["drive.close"].tap()
            XCTAssertTrue(next.waitForExistence(timeout: 8))
            next.tap()
            XCTAssertTrue(app.staticTexts["Driver has arrived"].waitForExistence(timeout: 8))
            XCTAssertFalse(play.exists)
        }
    }

    @MainActor private func capture(_ app: XCUIApplication, _ name: String) {
        let shot = XCTAttachment(screenshot: app.screenshot())
        shot.name = "SpectorDrive-" + name
        shot.lifetime = .keepAlways
        add(shot)
    }
}
