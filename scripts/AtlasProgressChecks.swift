import Foundation

@main
struct AtlasProgressChecks {
    typealias Fix = AtlasProgress.Fix
    typealias Frame = AtlasProgress.Frame
    static let start = Date(timeIntervalSince1970: 1_880_000_000)
    static func point(_ x: Double, _ y: Double = 0) -> GeoPoint {
        GeoPoint(latitude: y / 111_195, longitude: x / 111_195)
    }
    static func fix(_ t: Double, _ x: Double, _ y: Double = 0, speed: Double = 10,
                    course: Double = 90, accuracy: Double = 4) -> Fix {
        Fix(point: point(x, y), timestamp: start.addingTimeInterval(t), accuracy: accuracy, speed: speed, course: course)
    }
    static func push(_ tracker: inout AtlasProgress, _ input: Fix, age: Double = 0) -> Frame {
        let frame = tracker.update(input, now: input.timestamp.addingTimeInterval(age))
        precondition(frame.remainingMetres >= 0 && frame.remainingSeconds >= 0 && frame.along >= 0)
        precondition(frame.shouldReroute == (frame.state == .offRoute))
        let trusted = frame.state == .tracking || frame.state == .arrived
        precondition((frame.matched != nil) == trusted && (frame.bearing != nil) == trusted)
        return frame
    }
    static func synthetic() {
        let path = [point(0), point(100), point(200)]
        let initial = AtlasProgress(path: path, metres: 200, seconds: 50, edgeSeconds: [10, 40])!
        for times in [[10], [10, 10], [-1, 51], [10, .nan], [10, .infinity]] {
            precondition(AtlasProgress(path: path, metres: 200, seconds: 50, edgeSeconds: times) == nil)
        }
        precondition(AtlasProgress(path: [], metres: 200, seconds: 50) == nil)
        precondition(AtlasProgress(path: [point(0), point(0)], metres: 200, seconds: 50) == nil)
        precondition(AtlasProgress(path: path, metres: 210, seconds: 50) == nil)
        precondition(AtlasProgress(path: path, metres: 200, seconds: .nan) == nil)
        precondition(AtlasProgress(path: [point(0), point(0), point(200)], metres: 200,
                                   seconds: 50, edgeSeconds: [0, 50]) != nil)
        var tracker = initial
        precondition(push(&tracker, fix(0, 0)).state == .acquiring)
        let first = push(&tracker, fix(1, 10))
        precondition(first.state == .tracking && first.bearing == 90 && first.vertex == 0)
        precondition(abs(first.remainingSeconds - 49) < 0.01)
        precondition(push(&tracker, fix(2, 12, speed: 0, course: 270)).along == first.along)
        precondition(push(&tracker, fix(3, 7, speed: 0)).along == first.along)
        for input in [fix(3, 11), fix(2, 11), fix(4, 13, accuracy: 45), fix(5, 18, accuracy: -1),
                      fix(6, .nan), fix(7, 14, speed: 80), fix(8, 16, course: .nan)] {
            let untrusted = push(&tracker, input)
            precondition(untrusted.state == .uncertain && untrusted.along == first.along)
        }
        precondition(push(&tracker, fix(9, 20), age: 9).state == .uncertain)
        precondition(push(&tracker, fix(10, 20), age: -1).state == .uncertain)
        precondition(push(&tracker, fix(13, 100)).state == .acquiring)
        let rejoined = push(&tracker, fix(14, 110))
        precondition(rejoined.vertex == 1 && abs(rejoined.remainingSeconds - 36) < 0.01)
        precondition(push(&tracker, fix(15, 800)).state == .uncertain)
        precondition(push(&tracker, fix(16, 130)).state == .tracking)
        precondition(push(&tracker, fix(17, 140, 20)).state == .deviating)
        precondition(push(&tracker, fix(18, 150, 35)).state == .deviating)
        precondition(push(&tracker, fix(19, 160, 40, accuracy: 40)).state == .uncertain)
        precondition(push(&tracker, fix(20, 160, 40)).state == .deviating)
        precondition(push(&tracker, fix(21, 170, 35)).state == .deviating)
        precondition(push(&tracker, fix(22, 174, 45)).shouldReroute)
        precondition(push(&tracker, fix(24, 181, 4)).state == .tracking)
        precondition(push(&tracker, fix(25, 191)).state == .tracking)
        precondition(push(&tracker, fix(26, 200)).state == .tracking)
        precondition(push(&tracker, fix(27, 200, speed: 0)).state == .tracking)
        precondition(push(&tracker, fix(28, 200, speed: 0, accuracy: 21)).state == .uncertain)
        precondition(push(&tracker, fix(29, 200, speed: 0)).state == .tracking)
        precondition(push(&tracker, fix(30, 200, speed: 0)).state == .arrived)
        tracker.reset()
        precondition(push(&tracker, fix(0, 0)).state == .acquiring)
        precondition(push(&tracker, fix(1, 15)).state == .tracking)
        precondition(push(&tracker, fix(2, 25)).state == .tracking)
        precondition(push(&tracker, fix(3, 35)).state == .tracking)
        for i in 1...3 {
            let reversed = push(&tracker, fix(Double(i + 3), Double(35 - 10 * i), course: 270))
            precondition(reversed.state == (i < 3 ? .deviating : .offRoute))
        }
        tracker.reset()
        for t in 0...5 {
            precondition(push(&tracker, fix(Double(t), 0, 23, speed: 0)).state == .acquiring)
        }
        tracker.reset()
        precondition(push(&tracker, fix(0, 0, speed: 0)).state == .acquiring)
        precondition(push(&tracker, fix(1, 1, speed: 0)).state == .tracking)
        precondition(push(&tracker, fix(2, 50, speed: 0)).state == .uncertain)
        precondition(push(&tracker, fix(3, 10, 12)).state == .deviating)
        precondition(push(&tracker, fix(4, 20, 13)).state == .deviating)
        precondition(push(&tracker, fix(5, 30, 12)).shouldReroute)
        var short = AtlasProgress(path: [point(0), point(15)], metres: 15, seconds: 5)!
        precondition(push(&short, fix(0, 0)).state == .acquiring)
        precondition(push(&short, fix(1, 10, speed: 3)).state == .tracking)
        precondition(push(&short, fix(2, 14, speed: 0)).state == .tracking)
        precondition(push(&short, fix(3, 15, speed: 0)).state == .arrived)
        // Starting with a stationary fix at B cannot prove an approach.
        tracker.reset()
        for t in 0...5 {
            precondition(push(&tracker, fix(Double(t), 200, speed: 0)).state != .arrived)
        }
        // A loop ends at its starting point. An opposite carriageway runs
        // just six metres from the outbound road. Neither may steal progress.
        let loop = [point(0), point(200), point(200,6), point(0,6), point(0)]
        var route = AtlasProgress(path: loop, metres: 412, seconds: 80)!
        for i in 0...15 {
            let f = push(&route, fix(Double(i), Double(i * 10), 4))
            precondition(f.along <= Double(i * 10) + 1 && f.vertex == 0 && !f.shouldReroute)
        }
        route.reset()
        let middle = push(&route, fix(0, 100, 3, speed: 0, course: -1))
        precondition(middle.state == .uncertain)
        let west = push(&route, fix(1, 100, 4, course: 270))
        let west2 = push(&route, fix(2, 90, 5, course: 270))
        precondition(west.state == .acquiring && west2.vertex == 2 && west2.bearing == 270)
        let long = (0..<50_000).map { point(Double($0)) }
        var dense = AtlasProgress(path: long, metres: 49_999, seconds: 3_000)!
        precondition(push(&dense, fix(0, 25_000)).state == .acquiring)
        precondition(push(&dense, fix(1, 25_010)).state == .tracking)
        precondition(AtlasProgress(path: long + [point(50_000)], metres: 50_000, seconds: 3_000) == nil)
        print("PASS progress: malformed paths, edge times, stale and noisy fixes, jump, stops, reversal, loop, 50k")
    }

    static func replay(_ clip: NavigationReplay, derivedCourse: Bool) {
        func make(_ plan: NavigationReplay.Plan) -> AtlasProgress {
            AtlasProgress(path: plan.geometry.map(\.point), metres: plan.distance_m, seconds: plan.duration_s)!
        }
        var tracker = make(clip.routes[0])
        var plan = 0
        var states = [AtlasProgress.State: Int]()
        var wrong = 0
        var changes = 0
        var confirmedDetour = false
        var errors = [Double]()
        for (i, source) in clip.frames.enumerated() {
            if source.route != plan {
                precondition(confirmedDetour)
                plan = source.route
                tracker = make(clip.routes[plan])
                changes += 1
                confirmedDetour = false
            }
            // Rust fixtures expose time and position, not device accuracy,
            // speed or heading. Second pass adds synthetic motion estimates
            // derived exclusively from the raw fixes (no path or matcher).
            var speed = -1.0, course = -1.0
            if derivedCourse, i > 0, clip.frames[i - 1].route == plan {
                let previous = clip.frames[i - 1]
                let dt = Double(source.t_ms - previous.t_ms) / 1_000
                let a = previous.raw.point, b = source.raw.point
                let x = (b.longitude - a.longitude) * cos((a.latitude + b.latitude) * .pi / 360)
                let y = b.latitude - a.latitude
                if (0.25...4).contains(dt) {
                    speed = hypot(x, y) * 111_195 / dt
                    course = (atan2(x, y) * 180 / .pi + 360).truncatingRemainder(dividingBy: 360)
                }
            }
            let input = Fix(point: source.raw.point, timestamp: start.addingTimeInterval(Double(source.t_ms) / 1_000),
                            accuracy: 6, speed: speed, course: course)
            let frame = push(&tracker, input)
            states[frame.state, default: 0] += 1
            if frame.shouldReroute { confirmedDetour = true }
            if frame.shouldReroute && source.state != .off_route && source.state != .deviating { wrong += 1 }
            if frame.state == .tracking && source.state == .tracking {
                errors.append(abs(source.remaining_m - frame.remainingMetres))
            }
            precondition(frame.state != .arrived || source.state == .arrived)
        }
        let last = clip.frames.last!
        let stop = clip.routes.last!.geometry.last!.point
        var arrival: Frame?
        // The trace ends while the vehicle is still moving. Append two
        // explicitly synthetic stationary observations to test arrival.
        for t in [1.0, 2.0] {
            let input = Fix(point: stop, timestamp: start.addingTimeInterval(Double(last.t_ms) / 1_000 + t),
                            accuracy: 5, speed: 0, course: -1)
            arrival = push(&tracker, input)
        }
        errors.sort()
        precondition(wrong == 0 && changes == clip.routes.count - 1)
        precondition(arrival?.state == .arrived)
        precondition(states[.tracking, default: 0] > clip.frames.count * 95 / 100)
        // Remaining-distance agreement on jointly tracking frames. This
        // compares two algorithms, not the GPS accuracy of a real device.
        precondition(!errors.isEmpty && errors[errors.count * 95 / 100] < 0.05)
        print(clip.region, clip.id, derivedCourse ? "derived course" : "no course",
              clip.frames.count, "frames", errors.count, "joint tracking",
              "p95 metres", errors[errors.count * 95 / 100],
              "detours", changes, "false offRoute", wrong, "synthetic stop PASS")
    }

    static func main() throws {
        synthetic()
        let args = CommandLine.arguments
        let catalog = try AtlasCatalog(root: URL(fileURLWithPath: args[1], isDirectory: true))
        for region in catalog.regions where !region.overview {
            for clip in try NavigationReplay.load(region: region, from: URL(fileURLWithPath: args[2])) {
                replay(clip, derivedCourse: false)
                replay(clip, derivedCourse: true)
            }
        }
    }
}
