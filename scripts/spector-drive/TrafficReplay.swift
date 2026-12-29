import Foundation

/// Exercise the game input, simulation, camera and audio without an Apple GPU.
/// swiftc -O -import-objc-header DriveBridge.h ... DriveAudio.o
@main
struct Replay {
    static func main() throws {
        let args = CommandLine.arguments
        guard args.count == 5 || (args.count == 6 && args[5] == "--tour") else { fatalError("bank output.json output.f32 aspect [--tour]") }
        let tour = args.count == 6
        let ratio = Float(args[4])!
        let data = try Data(contentsOf: URL(fileURLWithPath: args[1]))
        let bus = data.withUnsafeBytes { sd_create($0.baseAddress, $0.count) }!
        defer { sd_release(bus) }
        var snd = Data()
        var left = [Float](repeating: 0, count: 800)
        var right = left
        var m = DriveMotion()
        m.gas = true
        var frames: [[[Float]]] = []
        var passes = 0
        for i in (tour ? -120 : 0)..<14400 {
            m.gas = i >= 0
            if tour {
                switch i {
                case 744, 876, 990, 1104: m.mode = (m.mode + 1) % 4
                default: break
                }
            }
            let time = Double(i) / 60
            m.left = (6..<7.45).contains(time) || (21..<22.33).contains(time) || (45..<46.5).contains(time) || (83..<84.47).contains(time)
            m.right = (15.3..<16.65).contains(time) || (38..<39.5).contains(time) || (73..<74.45).contains(time)
            m.brake = (32.1..<33.05).contains(time)
            if i == 18*60 { m.flash() }
            if m.brake { m.gas = false }
            m.advance(1/60)
            var uniforms = m.uniforms(aspect: ratio)
            let spin = m.vehicle.distance / 0.3830975
            uniforms[5].x = cos(spin)
            uniforms[5].y = sin(spin)
            if i%2 == 0 {
                var row: [[Float]] = [[Float(i),m.y,m.speed,m.lane,Float(m.passes),Float(m.traffic.contacts),m.rpm,Float(m.gear)]]
                row[0].append(contentsOf: [sd_remaining(m.y), m.traffic.assist, m.signal, Float(m.mode),
                                           m.left ? 1 : 0, m.right ? 1 : 0, m.brake ? 1 : 0, m.gas ? 1 : 0,
                                           Float(m.elapsed), m.lightLevel])
                for u in uniforms { row.append([u.x,u.y,u.z,u.w]) }
                for car in m.visibleCars(uniforms) {
                    var a = [Float(car.slot), Float(car.tint)]
                    for v in [car.pose,car.lamps,car.chassis] { a.append(contentsOf: [v.x,v.y,v.z,v.w]) }
                    row.append(a)
                }
                frames.append(row)
            }
            if m.passes != passes || i%300 == 0 {
                print(String(format:"%6.2f s   %6.1f m   %5.1f km/h  lane %.2f   passes %d   contacts %d",time,m.y,m.speed*3.6,m.lane,m.passes,m.traffic.contacts))
                passes=m.passes
            }
            sd_publish(bus,m.vehicle,Int32(m.signal))
            withUnsafePointer(to: m.vehicle) { player in
                withUnsafePointer(to: m.traffic) { flow in
                    sd_publish_traffic(bus,player,flow)
                }
            }
            sd_mix(bus,&left,&right,800)
            if time < 240 {
                var samples = [Float]()
                samples.reserveCapacity(1600)
                for j in 0..<800 { samples.append(left[j]); samples.append(right[j]) }
                samples.withUnsafeBytes { snd.append(contentsOf: $0) }
            }
            if m.finished { break }
        }
        print("FINISH", m.finished, m.y, m.elapsed, m.passes, m.traffic.contacts, m.traffic.changes, m.traffic.returns)
        precondition(m.finished && m.passes > 0)
        try JSONSerialization.data(withJSONObject: frames).write(to: URL(fileURLWithPath: args[2]))
        try snd.write(to: URL(fileURLWithPath: args[3]))
    }
}
