import XCTest
@testable import Spector

final class DriveDeckTests: XCTestCase {
    func testPhoneInsetsAndDrivingArea() {
        for (width,height,top,bottom) in [(320,568,0,0),(375,667,0,0),(375,812,44,34),
                                          (390,844,47,34),(393,852,59,34),(402,874,62,34),
                                          (414,896,44,34),(430,932,59,34),(440,956,62,34)] {
            let g = DriveDeck(width: CGFloat(width), height: CGFloat(height),
                              top: CGFloat(top), bottom: CGFloat(bottom))
            XCTAssertGreaterThanOrEqual(min(g.keyWidth, g.keyHeight), 44)
            XCTAssertGreaterThanOrEqual(g.buttonSize, 44)
            XCTAssertGreaterThanOrEqual(g.margins, 10)
            XCTAssertLessThanOrEqual(2 * g.railWidth + 44, g.width)
            XCTAssertGreaterThanOrEqual(g.deckY, g.height * 0.75)
            XCTAssertEqual(g.upper + g.headerHeight + g.menuHeight + g.lower, g.height)
            XCTAssertLessThanOrEqual(g.messageY + 26, g.deckY)
            XCTAssertGreaterThanOrEqual(g.messageY, g.selectY + 44)
            XCTAssertGreaterThanOrEqual(g.selectY, g.titleY + (g.compact ? 72 : 83))
            XCTAssertLessThan(g.selectY + 44, g.height * 0.45)
            XCTAssertLessThanOrEqual(g.deckY + g.bottomHeight, g.height - CGFloat(bottom))
        }
    }

    func testProgressAndUnits() {
        XCTAssertEqual(DriveDeck.kilometres(3637, separator: ","), "3,64")
        XCTAssertEqual(DriveDeck.kilometres(1012, separator: "."), "1.01")
        XCTAssertEqual(DriveDeck.progress(remaining: 350, total: 700), 0.5)
        XCTAssertEqual(DriveDeck.progress(remaining: -1, total: 3637), 1)
        XCTAssertEqual(DriveDeck.progress(remaining: 3700, total: 3637), 0)
        XCTAssertEqual(DriveDeck.progress(remaining: 0, total: 0), 0)
    }

    func testFramePolicy() {
        for maxFPS in [30,60,120] {
            for flags in 0..<8 {
                let fps = DriveFramePolicy.requestedRate(maximum: maxFPS, lowPower: flags & 1 != 0,
                                                         hot: flags & 2 != 0, parked: flags & 4 != 0)
                XCTAssertEqual(fps, min(maxFPS, flags == 0 ? 60 : 30))
            }
        }
    }

    func testAccessibleDemandAndExactRelease() {
        var level: Float = 0
        for i in 1...5 {
            level = DriveDeck.adjustedLevel(level, increasing: true)
            XCTAssertEqual(level, Float(i) / 5)
        }
        XCTAssertEqual(DriveDeck.adjustedLevel(level, increasing: true), 1)
        for i in (0..<5).reversed() {
            level = DriveDeck.adjustedLevel(level, increasing: false)
            XCTAssertEqual(level, Float(i) / 5)
        }
        XCTAssertEqual(level, 0)
        XCTAssertEqual(DriveDeck.adjustedLevel(0, increasing: false), 0)
        XCTAssertEqual(DriveDeck.adjustedLevel(0.51, increasing: false), 0.4)
        XCTAssertEqual(DriveDeck.adjustedLevel(0.51, increasing: true), 0.6)
        XCTAssertEqual(DriveDeck.adjustedLevel(.nan, increasing: true), 0)
    }

    @MainActor func testSelectionCancelAndPlaybackEpoch() {
        let session = DriveSession()
        session.reduceMotion(true)
        let initial = session.generation
        session.set(.left, level: 1, generation: initial)
        session.stepCar(-1)
        XCTAssertEqual(session.selected, .comfort)
        XCTAssertTrue(session.input.isEmpty)
        session.set(.gas, level: 1, generation: initial)
        XCTAssertFalse(session.motion.gas)
        session.set(.gas, level: 1, generation: session.generation)
        session.stepCar(1)
        XCTAssertEqual(session.selected, .comfort)
        session.cover(true)
        XCTAssertFalse(session.motion.gas)
        session.set(.gas, level: 1, generation: session.generation)
        session.tick(1.0)
        XCTAssertFalse(session.motion.gas)
        XCTAssertFalse(session.motion.started)
        session.cover(false)
        session.stepCar(1)
        XCTAssertEqual(session.selected, .camry)
        session.set(.gas, level: 1, generation: session.generation)
        for i in 0...180 { session.tick(Double(i)/60) }
        XCTAssertGreaterThan(session.peakSpeed, 10)
        session.suspend()
        session.chooseVehicle(.rover)
        XCTAssertTrue(session.motion.reduceMotion)
        XCTAssertEqual(session.peakSpeed, 0)
        XCTAssertEqual(session.hud.passes, 0)
        XCTAssertFalse(session.motion.started)
        XCTAssertFalse(session.paused)
    }

    @MainActor func testCoveredSceneIgnoresLateButtons() {
        let s = DriveSession()
        s.cover(true)
        let epoch = s.generation
        s.chooseVehicle(.rover)
        s.toggleLights()
        s.toggleHazards()
        s.flash()
        s.cycleCamera()
        s.chooseSignal(-1)
        s.horn()
        XCTAssertEqual(s.selected, .camry)
        XCTAssertEqual(s.motion.mode, 0)
        XCTAssertEqual(s.motion.lightLevel, 1)
        XCTAssertEqual(s.motion.signal, 0)
        XCTAssertFalse(s.soundOn)
        s.restart()
        XCTAssertEqual(s.generation, epoch)
        s.suspend()
        s.resume()
        XCTAssertTrue(s.paused)
        s.cover(false)
        XCTAssertTrue(s.paused)
        s.resume()
        XCTAssertFalse(s.paused)
    }

    @MainActor func testReleaseAtZeroAllowsThrottle() {
        let rect = CGRect(x: 0, y: 0, width: 64, height: 75)
        let p = CGPoint(x: 15, y: 60)
        let nearZero = DriveControl.demand(start: p, now: CGPoint(x: 20, y: -21.8), bounds: rect)
        XCTAssertEqual(nearZero, 0)
        XCTAssertFalse(DriveControl.contains(CGPoint(x: 81, y: 20), in: rect))
        XCTAssertFalse(DriveControl.contains(CGPoint(x: 10, y: 96), in: rect))
        XCTAssertTrue(DriveControl.contains(CGPoint(x: 10, y: -120), in: rect))
        XCTAssertFalse(DriveControl.contains(CGPoint(x: CGFloat.nan, y: 22), in: rect))
        let s = DriveSession()
        s.set(.gas, level: 1, generation: s.generation, at: 10)
        s.set(.brake, level: 1, generation: s.generation, at: 10)
        s.set(.brake, level: nearZero, generation: s.generation, at: 10.1)
        XCTAssertFalse(s.motion.brake)
        s.tick(10.2)
        XCTAssertGreaterThan(s.motion.speed, 0)
    }
}
