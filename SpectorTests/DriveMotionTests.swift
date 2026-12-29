import CoreGraphics
import XCTest
@testable import Spector

final class DriveMotionTests: XCTestCase {
    func testBrakeWinsAndWheelStops() {
        var motion = DriveMotion()
        motion.gas = true
        for _ in 0..<120 { motion.advance(1 / 60) }
        XCTAssertGreaterThan(motion.speed, 7.0)
        XCTAssertLessThan(motion.speed, 9.0)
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
        XCTAssertLessThan(motion.lane, 1.9)
        XCTAssertGreaterThanOrEqual(motion.lane, 1.17)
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

    func testLightPriorityAndFlashReturn() {
        var m = DriveMotion()
        XCTAssertEqual(m.uniforms(aspect: 0.5)[6].w, 1)
        m.headlights = false
        m.flash()
        XCTAssertEqual(m.uniforms(aspect: 0.5)[6].w, 2)
        for _ in 0..<4 { m.advance(0.1) }
        XCTAssertEqual(m.lightLevel, 0)
        m.chooseSignal(-1)
        m.right = true
        m.advance(0.02)
        XCTAssertEqual(m.signal, -1)
        m.hazards = true
        XCTAssertEqual(m.signal, 2)
        XCTAssertEqual(m.manualSignal, 0)
        m.chooseSignal(1)
        XCTAssertFalse(m.hazards)
        XCTAssertEqual(m.signal, 1)
        m.chooseSignal(1)
        XCTAssertEqual(m.signal, 0)
        m.headlights = true
        m.flash()
        m.clearPedals()
        XCTAssertEqual(m.lightLevel, 1)
    }

    func testFinishAndCameraData() {
        for fps in [30, 60, 120] {
            var motion = DriveMotion()
            motion.gas = true
            motion.right = true
            for frame in 0..<(360 * fps) {
                if motion.finished { break }
                motion.advance(1 / Float(fps))
                if frame % fps == 0 {
                    motion.mode = (frame / fps) % 4
                    let values = motion.uniforms(aspect: 0.46)
                    XCTAssertEqual(values.count, 7)
                    for v in values {
                        XCTAssertTrue(v.x.isFinite && v.y.isFinite && v.z.isFinite && v.w.isFinite)
                    }
                }
            }
            XCTAssertTrue(motion.finished)
            XCTAssertEqual(motion.y, DriveMotion.finish)
            XCTAssertGreaterThan(motion.speed, 0)
            XCTAssertGreaterThan(motion.lane, 5.6)
            XCTAssertLessThanOrEqual(motion.lane, 5.84)
            let lineSpeed = motion.speed
            motion.advance(1 / 60)
            XCTAssertEqual(motion.speed, lineSpeed)
        }
    }
    func testUniformsAndFixedStep() {
        var results: [DriveMotion] = []
        for rate in [30, 60, 120] {
            var car = DriveMotion()
            car.gas = true
            for frame in 0..<(rate * 7) {
                car.left = (4*rate..<5*rate).contains(frame)
                car.advance(1 / Float(rate))
            }
            XCTAssertEqual(car.gear, 3)
            XCTAssertLessThan(car.lane, 2.35)
            XCTAssertGreaterThan(car.rpm, 3_000)
            results.append(car)
        }
        for car in results.dropFirst() {
            XCTAssertEqual(car.y, results[0].y, accuracy: 0.001)
            XCTAssertEqual(car.speed, results[0].speed, accuracy: 0.001)
            XCTAssertEqual(car.lane, results[0].lane, accuracy: 0.001)
            XCTAssertEqual(car.rpm, results[0].rpm, accuracy: 0.1)
        }
        var parked = DriveMotion()
        parked.right = true
        for _ in 0..<30 { parked.advance(1 / 60) }
        XCTAssertGreaterThan(parked.uniforms(aspect: 0.5)[6].x, 0.2)
        XCTAssertEqual(parked.y, 0)
    }

    @MainActor
    func testConcurrentInputsAndCancellation() {
        let session = DriveSession()
        let old = session.generation
        session.set(.gas, level: 1, generation: old)
        session.set(.left, level: 0.5, generation: old)
        for frame in 0...120 { session.tick(Double(frame) / 60) }
        XCTAssertGreaterThan(session.motion.speed, 7)
        XCTAssertLessThan(session.motion.lane, 5.4)
        XCTAssertFalse(session.soundOn)
        session.suspend()
        let y = session.motion.y
        session.tick(120)
        XCTAssertEqual(session.motion.y, y)
        session.resume()
        session.set(.brake, level: 1, generation: old)
        session.tick(121)
        XCTAssertEqual(session.motion.y, y)
        XCTAssertFalse(session.motion.brake || session.motion.left || session.motion.gas)
        session.restart()
        XCTAssertEqual(session.motion.speed, 0)
        XCTAssertEqual(session.motion.gear, 1)
        XCTAssertTrue(session.input.isEmpty)
    }

    func testTouchTravel() {
        let rect = CGRect(x: 0, y: 0, width: 52, height: 70)
        let p = CGPoint(x: 20, y: 30)
        XCTAssertEqual(DriveControl.demand(start: p, now: p, bounds: rect), 1)
        XCTAssertEqual(DriveControl.demand(start: p, now: CGPoint(x: 20, y: -14), bounds: rect), 0.5)
        XCTAssertEqual(DriveControl.demand(start: p, now: CGPoint(x: 90, y: 0), bounds: rect), 0)
    }

    func testTrafficReplay() {
        var motion = DriveMotion()
        XCTAssertEqual(motion.passes, 0)
        motion.gas = true
        for i in 0..<(60 * 190) {
            motion.left = (300..<383).contains(i)
            motion.advance(1/60)
            if i % 12 == 0 {
                let cars = motion.visibleCars(motion.uniforms(aspect: 0.462))
                XCTAssertTrue(cars.count <= 24 && cars.allSatisfy { (0...3).contains($0.slot) })
            }
            if motion.finished { break }
        }
        XCTAssertTrue(motion.finished)
        XCTAssertGreaterThan(motion.passes, 3)
        XCTAssertEqual(motion.traffic.contacts, 0)
        XCTAssertGreaterThan(motion.traffic.returns, 0)
        XCTAssertGreaterThan(motion.traffic.changes, 0)
    }

    func testPortraitCompositionAndCameraChanges() {
        func dot(_ a: SIMD4<Float>, _ b: SIMD4<Float>) -> Float {
            a.x * b.x + a.y * b.y + a.z * b.z
        }
        var motion = DriveMotion()
        let aspect: Float = 390 / 844
        var last = motion.uniforms(aspect: aspect)
        motion.gas = true
        var maxChange: Float = 0
        var maxSkew: Float = 0
        for frame in 0..<900 {
            motion.left = (330..<411).contains(frame)
            if frame >= 120 && frame % 120 == 0 { motion.mode = (motion.mode + 1) % 4 }
            motion.advance(1 / 60)
            let u = motion.uniforms(aspect: aspect)
            let angle = acos(max(-1, min(1, dot(last[1], u[1]))))
            if frame == 0 { XCTAssertLessThan(angle, 0.005) }
            maxChange = max(maxChange, angle)
            maxSkew = max(maxSkew, abs(dot(u[1], u[2])), abs(dot(u[2], u[3])), abs(dot(u[1], u[3])))
            if frame % 15 == 0 {
                XCTAssertEqual(u[2].w / u[3].w, aspect, accuracy: 0.0001)
                let centre = SIMD4<Float>(u[4].x, u[4].y, 0.8, 0) - u[0]
                let depth = dot(centre, u[1])
                XCTAssertGreaterThan(depth, 6)
                let y = 0.5 - 0.5 * dot(centre, u[3]) / (depth * u[3].w)
                XCTAssertTrue((0.51...0.61).contains(y))
            }
            last = u
        }
        XCTAssertLessThan(maxChange, 0.055)
        XCTAssertLessThan(maxSkew, 0.00001)
    }

    func testReducedMotionLocksLensWithoutChangingPhysics() {
        var normal = DriveMotion()
        var reduced = normal
        reduced.reduceMotion = true
        normal.gas = true
        reduced.gas = true
        for frame in 0..<750 {
            normal.left = (330..<411).contains(frame)
            reduced.left = normal.left
            normal.advance(1 / 60)
            reduced.advance(1 / 60)
            if frame % 30 == 0 {
                let u = reduced.uniforms(aspect: 0.46)
                XCTAssertEqual(u[0].z, 3.88, accuracy: 0.001)
                XCTAssertEqual(u[2].w, 0.296, accuracy: 0.001)
                XCTAssertEqual(reduced.y, normal.y)
                XCTAssertEqual(reduced.lane, normal.lane)
                XCTAssertEqual(reduced.passes, normal.passes)
            }
        }
        reduced.mode = 3
        reduced.advance(1 / 60)
        let front = reduced.uniforms(aspect: 2.16)
        XCTAssertLessThan(front[1].y, 0)
        XCTAssertTrue(front[1].z.isFinite)
    }
}
