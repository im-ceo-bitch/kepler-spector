import Foundation

/// Maps tracking::passenger::Frame. All three clocks are absolute Unix
/// milliseconds. A fresh position does not renew the ETA or motion window.
struct PassengerFrame: Decodable, Equatable, Sendable {
    struct Coordinate: Decodable, Equatable, Sendable {
        let lat, lon: Double
        var point: GeoPoint { GeoPoint(latitude: lat, longitude: lon) }

        // Sanity check for short server-provided segments, never a road search.
        fileprivate func metres(to other: Coordinate) -> Double {
            let east = (other.lon - lon) * cos((lat + other.lat) * .pi / 360)
            return 111_195 * hypot(east, other.lat - lat)
        }
    }

    struct Observed: Decodable, Equatable, Sendable {
        let coordinate: Coordinate
        let accuracy_m: Double
        let recorded_at_ms, valid_until_ms: Int64

        fileprivate func covers(_ projection: Coordinate) -> Bool {
            coordinate.metres(to: projection) <= min(20, max(8, 2 * accuracy_m)) * 1.01
        }
    }

    struct Arrival: Decodable, Equatable, Sendable {
        let estimated_arrival_at_ms, valid_until_ms: Int64
        var basis: String? = nil
    }

    struct DisplayInterval: Decodable, Equatable, Sendable {
        let from_ms, to_ms: Int64
        let geometry: [Coordinate]
        let cumulative_m: [Double]
        var geometry_complete: Bool? = nil
        var geometry_point_count: Int? = nil

        var declaresGeometry: Bool { geometry_complete != nil || geometry_point_count != nil }

        fileprivate func isValid(contains: (GeoPoint) -> Bool) -> Bool {
            guard from_ms > 0, to_ms > from_ms, (500...10_000).contains(to_ms - from_ms),
                  !declaresGeometry || (geometry_complete == true && geometry_point_count == geometry.count),
                  (2...256).contains(geometry.count), geometry.count == cumulative_m.count,
                  cumulative_m.first == 0, let length = cumulative_m.last,
                  length <= 45 * Double(to_ms - from_ms) / 1_000,
                  geometry.allSatisfy({ $0.point.isValid && abs($0.lat) <= 85.051129 && contains($0.point) })
            else { return false }
            for i in 1..<geometry.count {
                let distance = geometry[i - 1].metres(to: geometry[i])
                let step = cumulative_m[i] - cumulative_m[i - 1]
                guard distance > 0, step > 0, abs(distance - step) <= 0.01 + 0.01 * distance else { return false }
            }
            return true
        }

        /// Only called for validated intervals. Use the engine's arc lengths
        /// so an unevenly sampled bend keeps its shape and timing.
        fileprivate func point(at fraction: Double) -> GeoPoint {
            let target = cumulative_m[geometry.count - 1] * fraction
            let i = cumulative_m.firstIndex(where: { $0 > target }) ?? (geometry.count - 1)
            let a = geometry[i - 1], b = geometry[i]
            let t = (target - cumulative_m[i - 1]) / (cumulative_m[i] - cumulative_m[i - 1])
            return GeoPoint(latitude: a.lat + (b.lat - a.lat) * t, longitude: a.lon + (b.lon - a.lon) * t)
        }
    }

    struct DisplayChain: Decodable, Equatable, Sendable {
        let start_before_ms: Int64
        let intervals: [DisplayInterval]

        fileprivate func isValid(endingAt fix: Observed, contains: (GeoPoint) -> Bool) -> Bool {
            guard (1...8).contains(intervals.count), let first = intervals.first,
                  let last = intervals.last, last.to_ms == fix.recorded_at_ms,
                  start_before_ms > last.to_ms, start_before_ms - last.to_ms <= 3_000,
                  start_before_ms <= fix.valid_until_ms else { return false }
            var length = 0.0
            var previous: DisplayInterval?
            for part in intervals {
                guard part.declaresGeometry == first.declaresGeometry,
                      part.isValid(contains: contains), let lastMetres = part.cumulative_m.last else { return false }
                if let previous {
                    guard previous.to_ms == part.from_ms, let end = previous.geometry.last,
                          let start = part.geometry.first, end.point.represents(start.point) else { return false }
                }
                previous = part
                length += lastMetres
            }
            guard let end = last.geometry.last else { return false }
            return length <= 150 && last.to_ms - first.from_ms <= 10_000 && fix.covers(end)
        }

        fileprivate func point(atElapsed seconds: TimeInterval) -> GeoPoint {
            var remaining = seconds * 1_000
            for part in intervals {
                let duration = Double(part.to_ms - part.from_ms)
                if remaining <= duration { return part.point(at: remaining / duration) }
                remaining -= duration
            }
            return intervals[intervals.count - 1].point(at: 1)
        }
    }

    let observed: Observed
    let matching: String
    let arrival: Arrival?
    let playback: DisplayChain?

    static func date(_ milliseconds: Int64) -> Date {
        Date(timeIntervalSince1970: Double(milliseconds) / 1_000)
    }
    var point: GeoPoint { observed.coordinate.point }
    var recordedAt: Date { Self.date(observed.recorded_at_ms) }
    var validUntil: Date { Self.date(observed.valid_until_ms) }
    var arrivalDeadline: Date? { arrival.map { Self.date($0.valid_until_ms) } }
    fileprivate var canMatch: Bool {
        observed.accuracy_m <= 15 && ["acquired", "matched", "below_resolution"].contains(matching)
    }

    func covers(_ point: GeoPoint) -> Bool {
        observed.covers(.init(lat: point.latitude, lon: point.longitude))
    }

    /// History and the remaining road are independent of the current fix.
    /// Never join intervals from two cursors or two protocol generations.
    func canReplay(after prior: PassengerFrame, declared: Bool, now: Date,
                   contains: (GeoPoint) -> Bool) -> Bool {
        guard let playback, canMatch, matching == "matched", prior.canMatch,
              now < prior.validUntil, now < Self.date(playback.start_before_ms),
              let first = playback.intervals.first, first.declaresGeometry == declared,
              first.from_ms == prior.observed.recorded_at_ms, let start = first.geometry.first,
              prior.observed.covers(start) else { return false }
        return playback.isValid(endingAt: observed, contains: contains)
    }

    func arrival(at now: Date) -> Date? {
        guard canMatch, recordedAt <= now, now < validUntil, let arrival,
              arrival.valid_until_ms <= min(observed.valid_until_ms, arrival.estimated_arrival_at_ms),
              now < Self.date(arrival.valid_until_ms),
              Self.date(arrival.estimated_arrival_at_ms).timeIntervalSince(recordedAt) <= 86_400
        else { return nil }
        return Self.date(arrival.estimated_arrival_at_ms)
    }

    func validated(now: Date, contains: (GeoPoint) -> Bool) throws -> PassengerFrame {
        guard point.isValid, contains(point), (0.01...25).contains(observed.accuracy_m),
              observed.recorded_at_ms > 0, observed.valid_until_ms > observed.recorded_at_ms,
              observed.valid_until_ms - observed.recorded_at_ms <= 30_000, recordedAt <= now, now < validUntil,
              ["acquired", "matched", "below_resolution", "ambiguous", "junction", "no_road",
               "heading_conflict", "low_accuracy", "missing_history", "gap", "no_transition",
               "inconsistent_motion", "over_budget"].contains(matching) else { throw RideError.conflict }
        if let arrival {
            guard canMatch, arrival.valid_until_ms > observed.recorded_at_ms,
                  arrival.valid_until_ms <= min(observed.valid_until_ms, arrival.estimated_arrival_at_ms)
            else { throw RideError.conflict }
        }
        if let playback {
            guard canMatch, matching == "matched", playback.isValid(endingAt: observed, contains: contains)
            else { throw RideError.conflict }
        }
        return self
    }
}

// Keep decode work bounded before allocating any series. A hole invalidates
// the entire series, including its two adjacent points.
extension KeyedDecodingContainer {
    func frameSeries<Element: Decodable>(_ type: Element.Type, forKey key: Key,
                                         limit: Int) throws -> [Element] {
        var wire = try nestedUnkeyedContainer(forKey: key)
        guard (wire.count ?? 0) <= limit else { throw RideError.invalidRoute }
        var result: [Element] = []
        result.reserveCapacity(wire.count ?? 0)
        while !wire.isAtEnd {
            guard result.count < limit else { throw RideError.invalidRoute }
            if result.count & 255 == 0 { try Task.checkCancellation() }
            result.append(try wire.decode(type))
        }
        return result
    }
}

extension PassengerFrame.DisplayInterval {
    private enum Keys: CodingKey {
        case from_ms, to_ms, geometry, cumulative_m, geometry_complete, geometry_point_count
    }

    init(from decoder: Decoder) throws {
        let fields = try decoder.container(keyedBy: Keys.self)
        from_ms = try fields.decode(Int64.self, forKey: .from_ms)
        to_ms = try fields.decode(Int64.self, forKey: .to_ms)
        if fields.contains(.geometry_complete) || fields.contains(.geometry_point_count) {
            geometry_complete = try fields.decode(Bool.self, forKey: .geometry_complete)
            geometry_point_count = try fields.decode(Int.self, forKey: .geometry_point_count)
        }
        geometry = try fields.frameSeries(PassengerFrame.Coordinate.self, forKey: .geometry, limit: 256)
        cumulative_m = try fields.frameSeries(Double.self, forKey: .cumulative_m, limit: 256)
    }
}

extension PassengerFrame.DisplayChain {
    private enum Keys: CodingKey { case start_before_ms, intervals }

    init(from decoder: Decoder) throws {
        let fields = try decoder.container(keyedBy: Keys.self)
        start_before_ms = try fields.decode(Int64.self, forKey: .start_before_ms)
        intervals = try fields.frameSeries(PassengerFrame.DisplayInterval.self, forKey: .intervals, limit: 8)
    }
}

/// A single measured position. This type has no reference to the passenger,
/// driver credentials, prices, countdown, or destination.
struct VehicleObservation: Equatable, Sendable {
    let rideID: UUID
    let revision: Int
    let phase: RidePhase
    let epoch: UUID
    let point: GeoPoint
    let recordedAt: Date
    fileprivate struct Confirmed: Equatable, Sendable {
        let frame: PassengerFrame
        let planID, positionID: String
        let previousPositionID: String?
    }
    fileprivate let confirmed: Confirmed?

    init?(ride: Ride, epoch: UUID, now: Date) {
        guard ride.request.quote.planID == nil, let revision = ride.serverRevision, revision > 0,
              ride.phase == .assigned || ride.phase == .arrived || ride.phase == .inProgress,
              let fix = ride.telemetry, fix.recordedAt >= (ride.phaseChangedAt ?? ride.createdAt),
              let coordinate = fix.freshPoint(at: now) else { return nil }
        self.rideID = ride.id
        self.revision = revision
        self.phase = ride.phase
        self.epoch = epoch
        self.point = coordinate
        self.recordedAt = fix.recordedAt
        self.confirmed = nil
    }

    init?(ride: Ride, epoch: UUID, now: Date, frame: PassengerFrame, planID: String,
          positionID: String, previousPositionID: String?) {
        guard let revision = ride.serverRevision, revision > 0, !planID.isEmpty, !positionID.isEmpty,
              ride.request.quote.planID.map({ $0 == planID }) ?? true,
              ride.phase == .assigned || ride.phase == .inProgress || ride.phase == .arrived,
              frame.recordedAt >= (ride.phaseChangedAt ?? ride.createdAt),
              (try? frame.validated(now: now, contains: { $0.isValid })) != nil else { return nil }
        self.rideID = ride.id
        self.revision = revision
        self.phase = ride.phase
        self.epoch = epoch
        self.point = frame.point
        self.recordedAt = frame.recordedAt
        self.confirmed = Confirmed(frame: frame, planID: planID, positionID: positionID,
                                   previousPositionID: previousPositionID)
    }

    func isFresh(at now: Date) -> Bool {
        recordedAt <= now && now < (confirmed?.frame.validUntil ?? recordedAt.addingTimeInterval(RideTelemetry.maximumAge))
    }

    /// A repeat poll may renew the estimate while the server has no *new*
    /// interval for this cursor. Do not restart or cut short accepted motion.
    fileprivate func repeatsPosition(of previous: VehicleObservation) -> Bool {
        guard let current = confirmed, let prior = previous.confirmed else { return self == previous }
        return rideID == previous.rideID && epoch == previous.epoch && revision == previous.revision
            && phase == previous.phase && current.planID == prior.planID && current.positionID == prior.positionID
            && current.frame.observed == prior.frame.observed && current.frame.matching == prior.frame.matching
            && (current.frame.playback == nil || (current.previousPositionID == prior.previousPositionID
                && current.frame.playback == prior.frame.playback))
    }
}

/// Presentation-only playback between two received fixes. The motion never
/// writes back to Ride, advances ETA, or extends beyond the latest fix.
struct VehicleMotion {
    private var latest: VehicleObservation?
    private var lastRoute: [GeoPoint] = []
    private var playback: Playback?
    var animating: Bool { playback != nil }

    mutating func update(_ sample: VehicleObservation?, route: [GeoPoint], now: Date,
                         uptime: TimeInterval, reduceMotion: Bool) -> GeoPoint? {
        guard let sample, sample.isFresh(at: now) else {
            self = Self()
            return nil
        }
        let previous = latest
        let sameRoute = sample.confirmed != nil || (sample.phase == .inProgress && route == lastRoute)
        if let previous, previous.rideID == sample.rideID, previous.epoch == sample.epoch,
           previous.revision > sample.revision ||
            (previous.revision == sample.revision && previous.recordedAt > sample.recordedAt) {
            if reduceMotion || !sameRoute { playback = nil }
            return frame(now: now, uptime: uptime)
        }
        latest = sample
        lastRoute = sample.confirmed == nil && sample.phase == .inProgress ? route : []
        let interrupted = playback.map { uptime < $0.start + $0.duration } ?? false
        if !reduceMotion, sameRoute, let previous, sample.repeatsPosition(of: previous) {
            return frame(now: now, uptime: uptime)
        }
        playback = nil
        guard !reduceMotion, sameRoute, uptime.isFinite,
              let previous, previous.isFresh(at: now), previous.rideID == sample.rideID,
              previous.revision == sample.revision, previous.epoch == sample.epoch,
              previous.phase == sample.phase else { return sample.point }

        // Never infer a route from the passenger polyline in server mode,
        // even when the server deliberately withholds a chain.
        if let current = sample.confirmed {
            guard sample.phase == .assigned || sample.phase == .inProgress,
                  let prior = previous.confirmed, prior.frame.canMatch, prior.planID == current.planID,
                  prior.positionID == current.previousPositionID, prior.positionID != current.positionID,
                  let chain = current.frame.playback, now < PassengerFrame.date(chain.start_before_ms),
                  let first = chain.intervals.first, first.from_ms == prior.frame.observed.recorded_at_ms,
                  let start = first.geometry.first, prior.frame.observed.covers(start) else { return sample.point }
            let duration = Double(current.frame.observed.recorded_at_ms - first.from_ms) / 1_000
            playback = Playback(path: .confirmed(chain), start: uptime, duration: duration)
            return start.point
        }

        guard previous.confirmed == nil, !interrupted, sample.phase == .inProgress else { return sample.point }

        let gap = sample.recordedAt.timeIntervalSince(previous.recordedAt)
        guard (0.5...10).contains(gap), now.timeIntervalSince(sample.recordedAt) <= 3,
              let path = DisplayPath(from: previous.point, to: sample.point, route: route, gap: gap)
        else { return sample.point }
        playback = Playback(path: .legacy(path), start: uptime, duration: max(path.length / 45, min(4.5, gap * 0.7)))
        return previous.point
    }

    mutating func frame(now: Date, uptime: TimeInterval) -> GeoPoint? {
        guard let latest, latest.isFresh(at: now) else {
            self = Self()
            return nil
        }
        guard let playback else { return latest.point }
        let elapsed = uptime - playback.start
        guard elapsed >= 0, elapsed < playback.duration else {
            self.playback = nil
            return latest.point
        }
        switch playback.path {
        case let .legacy(path): return path.point(at: elapsed / playback.duration)
        case let .confirmed(chain): return chain.point(atElapsed: elapsed)
        }
    }

    private struct Playback {
        enum Path {
            case legacy(DisplayPath)
            case confirmed(PassengerFrame.DisplayChain)
        }
        let path: Path
        let start: TimeInterval
        let duration: TimeInterval
    }
}

/// A display match against the existing passenger polyline, never a routing
/// query. The vehicle must occur unambiguously twice, in driving order. The
/// short segment is built once per fix, outside the display link.
private struct DisplayPath {
    private struct Match {
        var best = Double.infinity
        var offset = 0.0
        var segment = 0
        var earliest = Double.infinity
        var latest = -Double.infinity
        var unique: Bool { best <= 4 && latest - earliest <= 12.01 }

        mutating func consider(x: Double, y: Double, dx: Double, dy: Double,
                               length: Double, base: Double, index: Int) {
            let fraction = max(0, min(1, (x * dx + y * dy) / (length * length)))
            let error = hypot(x - fraction * dx, y - fraction * dy)
            guard error <= 6 else { return }
            let along = base + length * fraction
            earliest = min(earliest, along)
            latest = max(latest, along)
            if error < best {
                best = error
                offset = along
                segment = index
            }
        }
    }

    private let points: [GeoPoint]
    private let distances: [Double]
    let length: Double

    init?(from: GeoPoint, to: GeoPoint, route: [GeoPoint], gap: TimeInterval) {
        guard (2...50_000).contains(route.count), route[0].isValid,
              abs(from.latitude) <= 85, abs(to.latitude) <= 85 else { return nil }
        // Local metres are sufficient for a short display transition. Refuse
        // wraparound, ambiguous parallel branches and broken polylines.
        let north = 111_195.0
        let east = north * cos((from.latitude + to.latitude) * .pi / 360)
        let endX = (to.longitude - from.longitude) * east
        let endY = (to.latitude - from.latitude) * north
        let chord = hypot(endX, endY)
        let limit = min(150, 45 * gap)
        guard (2...limit).contains(chord) else { return nil }
        var a = Match(), b = Match(), base = 0.0
        var x = (route[0].longitude - from.longitude) * east
        var y = (route[0].latitude - from.latitude) * north
        for i in 1..<route.count {
            let vertex = route[i]
            guard vertex.isValid, abs(vertex.longitude - route[i-1].longitude) <= 180 else { return nil }
            let nextX = (vertex.longitude - from.longitude) * east
            let nextY = (vertex.latitude - from.latitude) * north
            let dx = nextX - x, dy = nextY - y
            let step = hypot(dx, dy)
            if step > 0 {
                a.consider(x: -x, y: -y, dx: dx, dy: dy, length: step, base: base, index: i)
                b.consider(x: endX - x, y: endY - y, dx: dx, dy: dy, length: step, base: base, index: i)
                base += step
            }
            x = nextX
            y = nextY
        }
        let progress = b.offset - a.offset
        guard a.unique, b.unique, (2...limit).contains(progress),
              progress <= chord * 1.75 + 2, a.segment <= b.segment,
              b.segment - a.segment <= 512 else { return nil }

        // Retain measured endpoints. Interior vertices preserve bends without
        // replacing the real GPS with a guessed lane or a cross-block chord.
        var locations = [from], cumulative = [0.0], metres = 0.0
        for i in a.segment...b.segment {
            let vertex = i == b.segment ? to : route[i]
            guard let last = locations.last else { return nil }
            let step = hypot((vertex.longitude - last.longitude) * east, (vertex.latitude - last.latitude) * north)
            guard step > 0 else { continue }
            metres += step
            locations.append(vertex)
            cumulative.append(metres)
        }
        guard locations.count > 1, metres <= limit, metres <= chord * 1.75 + 2 else { return nil }
        points = locations
        distances = cumulative
        length = metres
    }

    func point(at fraction: Double) -> GeoPoint {
        let target = length * fraction
        var low = 0, high = distances.count - 1
        while high - low > 1 {
            let mid = (low + high) / 2
            if distances[mid] < target { low = mid } else { high = mid }
        }
        let a = points[low], b = points[high]
        let t = (target - distances[low]) / (distances[high] - distances[low])
        return GeoPoint(latitude: a.latitude + (b.latitude - a.latitude) * t,
                        longitude: a.longitude + (b.longitude - a.longitude) * t)
    }
}

/// Initial framing for a vehicle and a meeting point, independent of the
/// passenger destination. Use a short span within the unobscured viewport.
struct PickupFraming: Equatable, Sendable {
    let center: GeoPoint
    let zoom: Double

    init?(pickup: GeoPoint, vehicle: GeoPoint) {
        guard pickup.isValid, vehicle.isValid, abs(pickup.latitude) <= 85,
              abs(vehicle.latitude) <= 85, abs(pickup.longitude - vehicle.longitude) < 180 else { return nil }
        let latitude = (pickup.latitude + vehicle.latitude) / 2
        center = GeoPoint(latitude: latitude, longitude: (pickup.longitude + vehicle.longitude) / 2)
        let vertical = abs(pickup.latitude - vehicle.latitude) / cos(latitude * .pi / 180)
        let span = max(0.00001, vertical, abs(pickup.longitude - vehicle.longitude))
        zoom = min(16, max(0, log2(360 * 120 / (512 * span))))
    }
}
