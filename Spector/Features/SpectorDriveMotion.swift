import Foundation

/// Right-handed coordinates in metres, Y along the road, Z up.
/// Only the forward bend is assisted. The player controls speed and lateral motion.
struct DriveMotion {
    static let finish: Float = 275
    var gas = false
    var brake = false
    var left = false
    var right = false
    var hazards = false
    var mode = 0
    private(set) var speed: Float = 0
    private(set) var y: Float = 0
    private(set) var lane: Float = 1.8
    private(set) var elapsed: Float = 0
    private(set) var started = false
    private var steering: Float = 0
    private var yaw: Float = 0
    private var turn: Float = 0
    private var signalTime: Float = 0
    private var blink: Float = 0
    private var spin: Float = 0
    private var camera = SIMD4<Float>(38,7.5,2.68,7.65)

    var finished: Bool { y >= Self.finish }
    var signal: Float { blink < 0.41 ? (hazards ? 2 : turn) : 0 }

    mutating func clearPedals() {
        gas = false
        brake = false
        left = false
        right = false
        turn = 0
        steering = 0
    }

    mutating func advance(_ delta: Float) {
        guard !finished, delta > 0, delta.isFinite else { return }
        let dt = min(delta, 0.09)
        if gas && !brake && !started {
            started = true
            mode = 1
        }
        if started { elapsed += dt }
        let resistance = 1.48 + 0.0025 * speed * speed
        let acceleration: Float = brake ? -10.8 : (gas ? 5.65 - 0.0019 * speed * speed : -resistance)
        let v = min(28, max(0, speed + acceleration * dt))
        let d = (speed + v) * 0.5 * dt
        speed = v
        let axis: Float = left == right ? 0 : (right ? 1 : -1)
        let alpha = 1 - exp(-9 * dt)
        steering += (axis - steering) * alpha
        let previous = lane
        lane = min(5.78, max(-5.78, lane + steering * min(v * 0.55, 3.74) * dt))
        let lateral = lane - previous
        let slope: Float = 22 / 73 * sin(y / 73)
        y = min(Self.finish, y + d / sqrt(1 + slope * slope))
        spin += sqrt(d * d + lateral * lateral) / 0.349
        let heading = min(0.19, max(-0.19, atan(lateral / max(d, 0.001))))
        yaw += (heading - yaw) * alpha
        if axis != 0 {
            if axis != turn && !hazards { blink = 0 }
            turn = axis
            signalTime = 1.05
        } else {
            signalTime -= dt
            if signalTime <= 0 { turn = 0 }
        }
        blink = (blink + dt).truncatingRemainder(dividingBy: 0.78)
        let target: SIMD4<Float>
        switch mode {
        case 0: target = SIMD4(38, 7.5, 2.68, 7.65)
        case 2: target = SIMD4(94, 6.1, 2.34, 9.4)
        case 3: target = SIMD4(145, 7.4, 2.47, 7.9)
        default: target = SIMD4(5 * cos(y / 73), 13.55, 4.1, 8.3)
        }
        camera += (target - camera) * (1 - exp(-3.22 * dt))
        if finished { speed = 0 }
    }

    func uniforms(aspect: Float) -> [SIMD4<Float>] {
        let ratio = max(0.1, aspect)
        let deg = Float.pi / 180
        let a = atan(Float(22) / 73 * sin(y / 73))
        let x = 22 * (1 - cos(y / 73)) + lane
        let q = a + camera.x * deg
        let b = a + yaw
        let arm = (9.45 + lane) * cos(a) / max(0.001, sin(camera.x * deg))
        let radius = min(arm, camera.w)
        let gain = camera.w / radius
        let r = atan(tan(camera.y * deg) * gain)
        let wide = min(1, max(0, (camera.x - 6) / 30))
        let u = q + deg * 2.1 * sin(camera.x * deg * 2) * wide * gain * gain
        let orbit = sin(camera.x * deg)
        let margin = 0.022 * wide * orbit * orbit
        let t = max(0.296 + 0.049 * wide + margin, 0.59 * ratio * (1 - 0.27 * wide)) * gain * (1 + 0.17 * (gain - 1))
        let eye = SIMD4<Float>(x - sin(q) * radius, y - cos(q) * radius, camera.z, 0)
        let forward = SIMD4<Float>(sin(u) * cos(r), cos(u) * cos(r), -sin(r), 0)
        let rightAxis = SIMD4<Float>(cos(u), -sin(u), 0, t)
        let up = SIMD4<Float>(sin(u) * sin(r), cos(u) * sin(r), cos(r), t / ratio)
        let car = SIMD4<Float>(x, y, cos(b), sin(b))
        let lamps = SIMD4<Float>(cos(spin), sin(spin), brake || finished ? 1 : 0, signal)
        return [eye, forward, rightAxis, up, car, lamps]
    }
}
