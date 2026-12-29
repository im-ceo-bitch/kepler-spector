import Foundation

/// A foreground, on-device matcher for one directed polyline. It can reject
/// a fix, never infer a connector, a skipped road or a legal stopping place.
struct AtlasProgress: Sendable {
    struct Fix: Sendable {
        let point: GeoPoint
        let timestamp: Date
        let accuracy: Double
        let speed: Double  // m/s, negative when unavailable
        let course: Double // clockwise from north, negative when unavailable
    }

    enum State: Sendable { case acquiring, uncertain, tracking, deviating, offRoute, arrived }

    struct Frame: Sendable {
        let state: State
        let matched: GeoPoint?
        let along, remainingMetres, remainingSeconds: Double
        let vertex: Int // original index of the segment's first vertex
        let bearing: Double?
        var shouldReroute: Bool { state == .offRoute }
    }

    private struct Segment: Sendable {
        let index: Int
        let a, b: GeoPoint
        let longitudeScale, latitudeScale, length, east, north, bearing: Double
        let startM, endM: Double
        var startS, endS: Double
    }
    private struct Hit: Sendable {
        let point: GeoPoint
        let along, fraction, bearing: Double
        let segment: Int
        let lateral, angle, score: Double
    }
    private struct Match: Sendable {
        let fix: Fix
        let hit: Hit
    }
    private var segments: [Segment]
    private let edgeCount: Int
    private let metres: Double
    private var seconds: Double
    private var latest: Date?
    private var previousFix: Fix?
    private var confirmed: Match?
    private var acquiring: Match?
    private var lostAt: Date?
    private var misses = 0
    private var stoppedAt: Date?
    private var approached = false
    private var finished = false

    init?(path: [GeoPoint], metres: Double, seconds: Double, edgeSeconds: [Double]? = nil) {
        guard metres >= 1, seconds.isFinite, seconds > 0, seconds <= 604_800,
              SpectorRoadGeometry.accepts(path, metres: metres) else { return nil }
        var timeScale = 1.0
        if let times = edgeSeconds {
            guard times.count == path.count - 1, times.allSatisfy({ $0.isFinite && $0 >= 0 }) else { return nil }
            let sum = times.reduce(0, +)
            guard sum > 0, abs(sum - seconds) <= 1 + seconds * 0.01 else { return nil }
            timeScale = seconds / sum
            guard timeScale.isFinite else { return nil }
        }
        let measured = zip(path, path.dropFirst()).reduce(0.0) { $0 + Self.gap($1.0, $1.1) }
        guard measured > 0, abs(measured - metres) <= 0.01 * metres + 1 else { return nil }
        let scale = metres / measured
        var built = [Segment]()
        built.reserveCapacity(path.count - 1)
        var m = 0.0, s = 0.0
        for i in 0..<(path.count - 1) {
            let a = path[i], b = path[i + 1]
            let (lonScale, latScale) = Self.scales(a, b)
            let dx = (b.longitude - a.longitude) * lonScale
            let dy = (b.latitude - a.latitude) * latScale
            let length = hypot(dx, dy)
            if length == 0 {
                guard (edgeSeconds?[i] ?? 0) == 0 else { return nil }
                continue
            }
            let distance = length * scale
            let time = edgeSeconds.map { $0[i] * timeScale } ?? (seconds * distance / metres)
            guard distance.isFinite, time.isFinite, m + distance > m else { return nil }
            built.append(Segment(index: i, a: a, b: b, longitudeScale: lonScale, latitudeScale: latScale, length: length,
                                 east: dx / length, north: dy / length, bearing: Self.heading(dx, dy),
                                 startM: m, endM: m + distance, startS: s, endS: s + time))
            m += distance
            s += time
        }
        guard !built.isEmpty else { return nil }
        self.segments = built
        self.edgeCount = path.count - 1
        self.metres = metres
        self.seconds = seconds
    }

    /// Change only the time coordinates of this exact line. Retain the
    /// matched fraction, acquisition, approach and stopping evidence.
    mutating func replaceTiming(seconds: Double, edgeSeconds: [Double], frame: inout Frame?) -> Bool {
        guard seconds.isFinite, seconds > 0, seconds <= 604_800, edgeSeconds.count == edgeCount,
              edgeSeconds.allSatisfy({ $0.isFinite && $0 >= 0 }),
              abs(edgeSeconds.reduce(0, +) - seconds) < 0.001 else { return false }
        var updated = segments
        var elapsed = 0.0
        for i in updated.indices {
            updated[i].startS = elapsed
            elapsed += edgeSeconds[updated[i].index]
            updated[i].endS = elapsed
        }
        // A skipped zero-length edge must never consume travel time.
        guard abs(elapsed - seconds) < 0.001 else { return false }
        segments = updated
        self.seconds = seconds
        if let previous = frame { frame = result(previous.state) }
        return true
    }

    mutating func reset() {
        latest = nil
        previousFix = nil
        confirmed = nil
        approached = false
        finished = false
        clearEvidence()
    }

    private mutating func clearEvidence() {
        stoppedAt = nil
        acquiring = nil
        misses = 0
        lostAt = nil
    }

    // WGS84 radii of curvature at the midpoint of this road segment.
    // Normalizing a single spherical scale to route length would still
    // shift turn distances as a long road changes direction.
    private static func scales(_ a: GeoPoint, _ b: GeoPoint) -> (Double, Double) {
        let eccentricitySquared = 0.0066943799901413165
        let latitude = (a.latitude + b.latitude) * .pi / 360
        let sine = sin(latitude)
        let d = 1 - eccentricitySquared * sine * sine
        let primeVertical = 6_378_137 * (.pi / 180) / sqrt(d)
        return (primeVertical * cos(latitude), primeVertical * (1 - eccentricitySquared) / d)
    }

    private static func gap(_ a: GeoPoint, _ b: GeoPoint) -> Double {
        let (x, y) = scales(a, b)
        return hypot((a.longitude - b.longitude) * x, (a.latitude - b.latitude) * y)
    }

    private static func heading(_ east: Double, _ north: Double) -> Double {
        let angle = atan2(east, north) * 180 / .pi
        return angle < 0 ? angle + 360 : angle
    }

    private func result(_ state: State) -> Frame {
        if state == .arrived, let last = segments.last {
            return Frame(state: state, matched: last.b, along: metres, remainingMetres: 0,
                         remainingSeconds: 0, vertex: last.index, bearing: last.bearing)
        }
        let hit = confirmed?.hit
        let shown = state == .tracking ? hit : nil
        let along = hit?.along ?? 0
        let elapsed = hit.map { match -> Double in
            let edge = segments[match.segment]
            return min(seconds, edge.startS + match.fraction * (edge.endS - edge.startS))
        } ?? 0
        return Frame(state: state, matched: shown?.point, along: along, remainingMetres: metres - along,
                     remainingSeconds: seconds - elapsed, vertex: hit.map { segments[$0.segment].index } ?? 0,
                     bearing: shown?.bearing)
    }

    private mutating func reject() -> Frame {
        clearEvidence()
        return result(.uncertain)
    }

    private mutating func miss(_ fix: Fix) -> Frame {
        acquiring = nil
        stoppedAt = nil
        // A route may begin a few metres from a driveway or car park.
        // Don't keep requesting routes before the driver has moved.
        if confirmed == nil, let start = segments.first?.a, fix.speed < 1.5,
           Self.gap(fix.point, start) <= 25 {
            clearEvidence()
            return result(.acquiring)
        }
        let since = lostAt ?? fix.timestamp
        lostAt = since
        misses += 1
        let certain = misses >= 3 && fix.timestamp.timeIntervalSince(since) >= 2
        return result(certain ? .offRoute : .deviating)
    }

    /// Match only a position that could have been reached since the last
    /// accepted fix. Use course to distinguish opposite carriageways. If
    /// two distant portions of the path still look equally likely, wait.
    private func candidate(_ fix: Fix, anchor: Match?, radius: Double) -> (Hit?, ambiguous: Bool) {
        let age = anchor.map { fix.timestamp.timeIntervalSince($0.fix.timestamp) } ?? 0
        let moved = anchor.map { Self.gap($0.fix.point, fix.point) } ?? 0
        var course: Double?
        if fix.speed >= 3, (0..<360).contains(fix.course) {
            course = fix.course
        } else if let anchor, age <= 4, (fix.speed < 0 || fix.speed >= 3),
                  moved > max(12, fix.accuracy + anchor.fix.accuracy) {
            let a = anchor.fix.point
            let (x, y) = Self.scales(a, fix.point)
            course = Self.heading((fix.point.longitude - a.longitude) * x, (fix.point.latitude - a.latitude) * y)
        }
        let slack = max(12, (anchor?.fix.accuracy ?? 0) + fix.accuracy)
        let offset = anchor?.hit.along ?? 0
        let prediction = fix.speed < 0 ? moved : max(moved, fix.speed * age)
        let limit = min(65 * age, prediction + 7 * age + 3 * age * age)
        let lower = anchor == nil ? 0 : offset - max(50, slack * 2)
        let upper = anchor == nil ? metres : offset + limit + slack
        var low = 0, high = segments.count
        while low < high {
            let middle = (low + high) / 2
            if segments[middle].endM < lower { low = middle + 1 } else { high = middle }
        }
        var best: Hit?
        var runner: Hit?
        let distinct = max(30, fix.accuracy * 2)
        for i in low..<segments.count {
            let edge = segments[i]
            if edge.startM > upper { break }
            let y = (fix.point.latitude - edge.a.latitude) * edge.latitudeScale
            if abs(y) > edge.length + radius { continue }
            let x = (fix.point.longitude - edge.a.longitude) * edge.longitudeScale
            if abs(x) > edge.length + radius { continue }
            let projected = max(0, min(edge.length, x * edge.east + y * edge.north))
            let lateral = hypot(x - projected * edge.east, y - projected * edge.north)
            if lateral > radius { continue }
            let fraction = projected / edge.length
            let along = min(metres, edge.startM + fraction * (edge.endM - edge.startM))
            if along < lower || along > upper { continue }
            let difference = course.map { abs($0 - edge.bearing) } ?? 0
            let angle = min(difference, 360 - difference)
            var score = lateral + max(0, angle - 25) * 0.16
            if anchor != nil {
                score += abs(along - offset - prediction) * 0.18
            } else if confirmed == nil, along > 30, let start = segments.first?.a,
                      Self.gap(fix.point, start) < 18 {
                // A loop may end at its origin. Prefer its start on departure.
                score += 10
            }
            let point = GeoPoint(latitude: edge.a.latitude + fraction * (edge.b.latitude - edge.a.latitude),
                                 longitude: edge.a.longitude + fraction * (edge.b.longitude - edge.a.longitude))
            let hit = Hit(point: point, along: along, fraction: fraction, bearing: edge.bearing,
                          segment: i, lateral: lateral, angle: angle, score: score)
            guard let current = best else { best = hit; continue }
            if score < current.score {
                if abs(along - current.along) > distinct { runner = current }
                best = hit
            } else if abs(along - current.along) > distinct && score < (runner?.score ?? .infinity) {
                runner = hit
            }
        }
        if let best, let runner, abs(runner.along - best.along) > distinct,
           runner.score - best.score < max(4, fix.accuracy * 0.75) {
            return (nil, true)
        }
        return (best, false)
    }

    mutating func update(_ fix: Fix, now: Date = Date()) -> Frame {
        if finished { return result(.arrived) }
        guard (0...8).contains(now.timeIntervalSince(fix.timestamp)),
              latest.map({ fix.timestamp > $0 }) ?? true else { return reject() }
        latest = fix.timestamp
        // Moderately accurate fixes can be used to plan, but should not
        // issue turn prompts at a junction or accumulate deviation evidence.
        guard fix.point.isValid, abs(fix.point.latitude) <= 85.051129,
              (1...20).contains(fix.accuracy), fix.speed.isFinite, fix.speed <= 65,
              fix.course.isFinite else { return reject() }
        if let previous = previousFix {
            let dt = fix.timestamp.timeIntervalSince(previous.timestamp)
            if dt > 8 { clearEvidence() }
            else {
                let speedsKnown = previous.speed >= 0 && fix.speed >= 0
                let ceiling = speedsKnown ? min(65, max(previous.speed, fix.speed) + 4 + 1.5 * dt) : 65
                let permitted = ceiling * dt + previous.accuracy + fix.accuracy + 4
                if Self.gap(fix.point, previous.point) > permitted { return reject() }
            }
        }
        let last = previousFix
        previousFix = fix
        let recent = confirmed.flatMap { fix.timestamp.timeIntervalSince($0.fix.timestamp) <= 8 ? $0 : nil }
        let anchor = recent ?? acquiring
        let radius = max(14, fix.accuracy * 1.5)
        let (proposed, ambiguous) = candidate(fix, anchor: anchor, radius: radius)
        if ambiguous { return reject() }
        guard var hit = proposed, hit.angle < 110 else { return miss(fix) }
        if hit.lateral > max(9, fix.accuracy * 1.2) {
            // Several high-precision fixes one road-width away are stronger
            // evidence than a heading that happens to be parallel.
            if fix.accuracy <= 6 && hit.lateral >= 11 { return miss(fix) }
            return reject()
        }
        guard hit.angle <= 85 else { return reject() }
        if let anchor {
            let delta = hit.along - anchor.hit.along
            if delta < -max(10, fix.accuracy * 1.5) { return miss(fix) }
            // Do not advance a stopped car on sub-accuracy GPS drift or
            // move the cursor backwards for a small negative projection.
            if delta < 0 || (fix.speed >= 0 && fix.speed < 0.8 && delta < max(5, fix.accuracy)) {
                hit = anchor.hit
            }
        }
        let match = Match(fix: fix, hit: hit)
        if recent == nil {
            if acquiring == nil { acquiring = match }
            if let first = acquiring, fix.timestamp.timeIntervalSince(first.fix.timestamp) < 0.5 {
                lostAt = nil
                misses = 0
                return result(.acquiring)
            }
        }
        let approachDistance = min(25, metres * 0.5)
        if let first = acquiring, metres - first.hit.along >= approachDistance { approached = true }
        confirmed = match
        acquiring = nil
        lostAt = nil
        misses = 0
        let remaining = metres - hit.along
        if remaining >= approachDistance { approached = true }
        let slow = fix.speed >= 0 ? fix.speed <= 2.5 : (last.map {
            let dt = fix.timestamp.timeIntervalSince($0.timestamp)
            return dt <= 3 && Self.gap(fix.point, $0.point) <= max(3, 2.5 * dt)
        } ?? false)
        // Two separated, accurate, slow endpoint observations after a real
        // approach. Passing the endpoint at speed never finishes a session.
        if approached, slow, fix.accuracy <= 12, let end = segments.last?.b,
           remaining <= min(15, metres * 0.4), Self.gap(fix.point, end) <= min(15, metres * 0.4) {
            let since = stoppedAt ?? fix.timestamp
            stoppedAt = since
            if fix.timestamp.timeIntervalSince(since) >= 1 { finished = true }
        } else { stoppedAt = nil }
        return result(finished ? .arrived : .tracking)
    }
}
