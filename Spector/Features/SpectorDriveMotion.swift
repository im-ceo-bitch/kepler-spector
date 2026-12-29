import Foundation

/// The controls issue pedal and steering requests. Only the fixed-step model
/// owns speed, wheel travel, load, vehicle attitude and transmission state.
struct DriveMotion {
    static let finish: Float = SD_FINISH
    static let length = Int(sd_remaining(0).rounded())
    private(set) var traffic = sd_traffic_initial()
    var passes: Int { Int(traffic.passes) }
    var brakeLights: Bool { brake || traffic.assist > 0.065 || vehicle.brake > 0.08 }

    /// No allocations or object identity in the solver. Build just the
    /// vehicles within the camera frustum. Negative direction uses the same
    /// wheel spin and indicator conventions relative to the oncoming driver.
    func visibleCars(_ vectors: [SIMD4<Float>]) -> [RoadUser] {
        var visible: [RoadUser] = []
        visible.reserveCapacity(12)
        let eye = vectors[0], f = vectors[1], r = vectors[2]
        withUnsafePointer(to: traffic) { flow in
            for index in 0..<Int32(SD_CAP) {
                let a = sd_actor(flow, index)
                let dy = a.y - eye.y
                if abs(dy) >= 195 { continue }
                let worldX = sd_center(a.y) + a.lane
                let dx = worldX - eye.x
                let depth = dx*f.x + dy*f.y + (0.89-eye.z)*f.z
                guard depth > -5, abs(dx*r.x+dy*r.y) < (max(0, depth)+5)*r.w+5 else { continue }
                let heading = atan(sd_slope(a.y)) + a.yaw
                let d = Float(a.dir)
                let pose = SIMD4(worldX, a.y, d*cos(heading), d*sin(heading))
                let wheels = SIMD4(cos(a.spin), sin(a.spin), a.brake, a.signal)
                let roll = max(-0.03, min(0.03, -0.00165 * a.speed * a.speed * tan(a.steer)))
                let chassis = SIMD4(a.steer, 0.003 * a.acceleration, roll, Float(1))
                visible.append(RoadUser(slot: Int(a.model), tint: Int(a.color),
                                        distant: abs(dy) > 49, pose: pose, lamps: wheels, chassis: chassis))
            }
        }
        return visible
    }

    var gas = false
    var brake = false
    var left = false
    var right = false
    var gasLevel: Float = 1
    var brakeLevel: Float = 1
    var steeringLevel: Float = 1
    var headlights = true
    var hazards = false {
        didSet {
            if oldValue != hazards {
                blink = 0
                manualSignal = 0
            }
        }
    }
    private(set) var manualSignal = 0
    private var flashRemaining: Float = 0
    var mode = 0
    private(set) var vehicle = sd_initial()
    private var turn: Float = 0
    private var signalTime: Float = 0
    private var blink: Float = 0
    var reduceMotion = false
    private var camera = DriveCamera()

    var speed: Float { vehicle.speed }
    var rpm: Float { vehicle.rpm }
    var gear: Int { Int(vehicle.gear) }
    var y: Float { vehicle.y }
    var lane: Float { vehicle.lane }
    var elapsed: Float { vehicle.elapsed }
    var started: Bool { vehicle.started != 0 }
    var finished: Bool { vehicle.finished != 0 }
    var lightLevel: Float { flashRemaining > 0 ? 2 : (headlights ? 1 : 0) }
    var signal: Float {
        guard blink < 0.41 else { return 0 }
        if hazards { return 2 }
        return manualSignal == 0 ? turn : Float(manualSignal)
    }

    mutating func flash() { flashRemaining = 0.34 }

    mutating func chooseSignal(_ direction: Int) {
        guard direction == -1 || direction == 1 else { return }
        hazards = false
        manualSignal = manualSignal == direction ? 0 : direction
        signalTime = 0
        turn = 0
        blink = 0
    }

    mutating func clearPedals() {
        gas = false
        brake = false
        left = false
        right = false
        gasLevel = 1
        brakeLevel = 1
        steeringLevel = 1
        turn = 0
        signalTime = 0
        flashRemaining = 0
        manualSignal = 0
        blink = 0
    }

    mutating func advance(_ delta: Float) {
        guard !finished, delta > 0, delta.isFinite else { return }
        let dt = min(delta, 0.1)
        flashRemaining = max(0, flashRemaining - dt)
        let wasStarted = started
        let axis: Float = left == right ? 0 : (right ? 1 : -1)
        let throttleRequest: Float = gas && !brake ? gasLevel : 0
        let brakeRequest: Float = brake ? brakeLevel : 0
        let direction = axis * steeringLevel
        sd_drive(&vehicle, &traffic, Double(dt), throttleRequest, brakeRequest, direction)
        if !wasStarted && started { mode = 1 }
        if axis != 0 {
            if axis != turn && !hazards && manualSignal == 0 { blink = 0 }
            turn = axis
            signalTime = 1.05
        } else {
            signalTime -= dt
            if signalTime <= 0 { turn = 0 }
        }
        blink = (blink + dt).truncatingRemainder(dividingBy: 0.78)
        camera.follow(vehicle, mode: mode, reduceMotion: reduceMotion, dt: dt)
    }

    func uniforms(aspect: Float) -> [SIMD4<Float>] {
        let (eye, forward, rightAxis, up) = camera.basis(vehicle, aspect: aspect)
        let x = sd_center(y) + lane
        let b = atan(sd_slope(y)) + vehicle.yaw
        let car = SIMD4<Float>(x, y, cos(b), sin(b))
        let lamps = SIMD4<Float>(cos(vehicle.spin), sin(vehicle.spin), brakeLights ? 1 : 0, signal)
        let chassis = SIMD4<Float>(vehicle.steering, vehicle.pitch, vehicle.roll, lightLevel)
        return [eye, forward, rightAxis, up, car, lamps, chassis]
    }
}


struct RoadUser {
    let slot: Int
    let tint: Int
    let distant: Bool
    let pose, lamps, chassis: SIMD4<Float>
}


/// Road-relative boom with a damped orbit and lens. The body is always projected
/// from the latest simulation tick; damping the car's position itself would
/// create a multi-metre camera error during emergency braking.
private struct DriveCamera {
    // Orbit (degrees), height, horizontal distance, blend toward chase framing.
    private var boom = SIMD4<Float>(26, 2.44, 7.58, 0)
    private var velocity = SIMD4<Float>.zero
    private var cue = SIMD4<Float>.zero
    private var cueVelocity = SIMD4<Float>.zero

    /// Closed form critical damping. Carry velocity through a mid-flight camera
    /// change and keep zero initial angular velocity on the first accelerator tap.
    private static func settle(_ p: inout SIMD4<Float>, _ v: inout SIMD4<Float>,
                               _ target: SIMD4<Float>, angularRate k: Float, dt: Float) {
        let d = p - target
        let c = v + d * k
        let decay = exp(-k * dt)
        p = target + (d + c * dt) * decay
        v = (v - c * (k * dt)) * decay
    }

    mutating func follow(_ car: SDState, mode: Int, reduceMotion: Bool, dt: Float) {
        let speed = reduceMotion ? 0 : sd_smooth(car.speed / 42)
        let elevated: Float = car.started != 0 ? 1 : 0
        var target: SIMD4<Float>
        switch mode {
        case 0: target = SIMD4(26, 2.44 + 1.94 * elevated, 7.58, 0)
        case 2: target = SIMD4(94, 2.46 + 3.12 * elevated, 9.15, 0)
        case 3: target = SIMD4(145, 2.58 + 2.13 * elevated, 8.12, 0)
        default: target = SIMD4(0, 3.88 + 0.18 * speed, 8.08 + 0.21 * speed, 1)
        }
        if reduceMotion {
            boom = target
            velocity = .zero
            cue = .zero
            cueVelocity = .zero
            return
        }

        // Look through the bend instead of turning only when the car is already
        // in it. At parking speeds wheel steering must not pan the whole scene.
        let ahead: Float = 22 + 1.08 * car.speed
        let turn = atan((sd_center(car.y + ahead) - sd_center(car.y)) / ahead)
                      - atan(sd_slope(car.y))
        let slip = car.yaw * sd_smooth(car.speed / 9)
        let accel = max(-1, min(1, car.acceleration / 7))
        let intent = SIMD4<Float>(turn, slip, accel, speed)
        Self.settle(&cue, &cueVelocity, intent, angularRate: 8.2, dt: dt)
        // A long move across the grille takes more time than leaving the
        // opening three-quarter view, without resetting spring velocity.
        target.x = boom.x + min(49, max(-49, target.x - boom.x))
        Self.settle(&boom, &velocity, target, angularRate: 5.15, dt: dt)
    }

    func basis(_ car: SDState, aspect: Float) -> (SIMD4<Float>, SIMD4<Float>, SIMD4<Float>, SIMD4<Float>) {
        let ratio = aspect.isFinite ? max(0.25, min(4, aspect)) : 1
        let road = atan(sd_slope(car.y))
        let x = sd_center(car.y) + car.lane
        let chase = max(0, min(1, boom.w))
        let orbit = boom.x * (.pi / 180)
        let lag = (0.73 * cue.x + 0.48 * cue.y) * chase
        let q = road + orbit + lag
        let radius = boom.z
        // Keep the lens wide until the flank clears the portrait safe area.
        let profile = sin(orbit)
        let lateral = sd_smooth(abs(profile) / 0.62)
        let portrait: Float = 0.296 + 0.010 * cue.w + lateral * 0.041 + 0.021 * profile * profile
        let t = max(portrait, (0.43 + 0.06 * chase) * ratio)
        let vertical = t / ratio
        let u = q + 0.042 * sin(2 * orbit) + (0.22 * cue.x + 0.105 * cue.y) * chase
        // In a short viewport lower the boom slightly behind the car. This
        // preserves the horizon instead of pointing the lens at the pavement
        // to get the rear bumper clear of the throttle and brake controls.
        let wide = sd_smooth((ratio - 0.46) / 0.28)
        let height = boom.y - (cue.z * 0.044 + wide * 0.58) * chase
        let offset = 0.071 + 0.091 * chase - wide * (0.132 - 0.021 * chase)
        let r = atan((height - 0.80) / radius) - atan(offset * vertical)
        let eye = SIMD4<Float>(x - sin(q) * radius, car.y - cos(q) * radius, height, 0)
        let forward = SIMD4<Float>(sin(u) * cos(r), cos(u) * cos(r), -sin(r), 0)
        let right = SIMD4<Float>(cos(u), -sin(u), 0, t)
        let up = SIMD4<Float>(sin(u) * sin(r), cos(u) * sin(r), cos(r), vertical)
        return (eye, forward, right, up)
    }
}
