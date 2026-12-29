import XCTest
@testable import Spector

final class DriveMotionTests: XCTestCase {
    func testBrakeWinsAndWheelStops() {
        var motion = DriveMotion()
        motion.gas = true
        for _ in 0..<120 { motion.advance(1 / 60) }
        XCTAssertGreaterThan(motion.speed, 8)
        motion.brake = true
        for _ in 0..<120 { motion.advance(1 / 60) }
        XCTAssertEqual(motion.speed, 0)
        XCTAssertEqual(motion.uniforms(aspect: 0.5)[5].z, 1)
        let atRest = motion.y
        motion.advance(0.05)
        XCTAssertEqual(motion.y, atRest)
    }

    func testControlsAndSignals() {
        var motion = DriveMotion()
        motion.gas = true
        motion.left = true
        motion.advance(0.05)
        XCTAssertEqual(motion.signal, -1)
        for _ in 0..<240 { motion.advance(1 / 60) }
        XCTAssertEqual(motion.lane, -5.78, accuracy: 0.001)
        motion.clearPedals()
        XCTAssertEqual(motion.signal, 0)
        motion.hazards = true
        var values = Set<Float>()
        for _ in 0..<60 {
            motion.advance(1 / 60)
            values.insert(motion.signal)
        }
        XCTAssertEqual(values, Set<Float>([0, 2]))
    }

    func testFinishAndCameraData() {
        for fps in [30, 60, 120] {
            var motion = DriveMotion()
            motion.gas = true
            motion.right = true
            for frame in 0..<(20 * fps) {
                motion.advance(1 / Float(fps))
                if frame % fps == 0 {
                    motion.mode = (frame / fps) % 4
                    let values = motion.uniforms(aspect: 0.46)
                    XCTAssertEqual(values.count, 6)
                    for v in values {
                        XCTAssertTrue(v.x.isFinite && v.y.isFinite && v.z.isFinite && v.w.isFinite)
                    }
                }
            }
            XCTAssertTrue(motion.finished)
            XCTAssertEqual(motion.y, 275)
            XCTAssertEqual(motion.speed, 0)
            XCTAssertEqual(motion.lane, 5.78, accuracy: 0.001)
        }
    }
}
