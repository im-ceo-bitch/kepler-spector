import Foundation

/// An offline visual estimate. Neither endpoint is a verified boarding place.
/// No IDs, fares, route tokens or order authorizations are produced here.
struct AtlasRoutePlan: Sendable {
    let path: [GeoPoint]
    let metres: Double
    let seconds: Double
    let startOffset: Double
    let endOffset: Double
    // The installed road packs use regional-taxi-mapped-v2. Never advertise
    // their access rules as a validated private-car profile.
    enum Source: Sendable {
        case regional, localCar, testMotorcar
        var bundled: Bool { self != .testMotorcar }
    }
    var source: Source = .regional
    struct Segment: Sendable {
        let edge: Int
        let metres: Double
        var seconds: Double = 0
        var observation: AtlasTrafficSnapshot.Sample? = nil
        // Legal alternatives at the downstream junction, in this particular
        // via-way state. They are never inserted into the displayed line.
        var branches: [GeoPoint] = []
    }
    var segments: [Segment] = []
    var graph: String? = nil
    var trafficExpires: Date? = nil
    var trafficClosures = false

    static func separation(_ a: GeoPoint, _ b: GeoPoint) -> Double {
        let x = (b.longitude - a.longitude) * cos((a.latitude + b.latitude) * .pi / 360)
        return hypot(b.latitude - a.latitude, x) * 111_195
    }

    func connects(_ a: GeoPoint, _ b: GeoPoint) -> Bool {
        guard let first = path.first, let last = path.last, a.isValid, b.isValid,
              seconds.isFinite, seconds > 0, seconds <= 604800,
              [startOffset, endOffset].allSatisfy({ $0.isFinite && (0...80.001).contains($0) }),
              abs(Self.separation(first, a) - startOffset) <= 1,
              abs(Self.separation(last, b) - endOffset) <= 1 else { return false }
        return SpectorRoadGeometry.accepts(path, metres: metres)
    }
}

enum AtlasRoutePriority: String, Hashable, Sendable {
    case time, distance
    var other: Self { self == .time ? .distance : .time }
}

enum AtlasRoutingError: Error, Equatable {
    case unavailable, outsideCoverage, noRoad, noRoute, budget, testFailed
}

/// Serial isolation keeps loading and the bounded search off the UI actor.
/// Keep just the most recently used graph, without caching personal locations.
actor AtlasRouting {
    private let directory: URL
    private let pack: AtlasPackLease?
    private func graphDirectory(for region: AtlasCatalog.Region) -> URL {
        if let pack, pack.regionID == region.id { return pack.directory.appendingPathComponent("SpectorRouting") }
        return directory
    }
    private var cached: PilotGraph?
    private var restrictions: AtlasMotorcarPolicy?

    func checkedTraffic(_ data: Data, region: AtlasCatalog.Region, now: Date = Date()) throws -> AtlasTrafficSnapshot {
        try Task.checkCancellation()
        if cached?.region != region {
            restrictions = nil
            cached = nil
            cached = try PilotGraph(directory: graphDirectory(for: region), region: region)
        }
        guard let graph = cached else { throw AtlasRoutingError.unavailable }
        return try graph.traffic(data, now: now)
    }

    // A separate entry point prevents a failed car policy from silently using
    // a taxi path. Both cost criteria and rerouting apply the same filter.
    func carPlan(region: AtlasCatalog.Region, from: GeoPoint, to: GeoPoint,
                 priority: AtlasRoutePriority = .time, course: Double? = nil,
                 traffic: AtlasTrafficSnapshot? = nil)
        throws -> (plan: AtlasRoutePlan, policy: AtlasMotorcarPolicy) {
        try Task.checkCancellation()
        guard !region.overview, region.contains(from), region.contains(to) else { throw AtlasRoutingError.outsideCoverage }
        guard !from.represents(to) else { throw AtlasRoutingError.noRoute }
        if cached?.region != region {
            restrictions = nil
            cached = nil
            cached = try PilotGraph(directory: graphDirectory(for: region), region: region)
        }
        guard let graph = cached else { throw AtlasRoutingError.unavailable }
        if restrictions == nil {
            restrictions = try AtlasMotorcarPolicy(directory: directory, region: region, edgeCount: graph.count)
        }
        try Task.checkCancellation()
        guard let policy = restrictions else { throw AtlasRoutingError.unavailable }
        if let traffic {
            guard traffic.regionID == region.id, traffic.graph == region.graph_sha256,
                  traffic.count == graph.count, traffic.fresh(at: Date()) else { throw AtlasRoutingError.testFailed }
        }
        let result = try graph.plan(from: from, to: to, priority: priority, policy: policy,
                                    course: course, traffic: traffic)
        if let traffic, !traffic.fresh(at: Date()) { throw AtlasRoutingError.testFailed }
        try Task.checkCancellation()
        guard result.connects(from, to), result.segments.allSatisfy({ policy.allows($0.edge) && traffic?.closures[$0.edge] == nil }) else {
            throw AtlasRoutingError.noRoute
        }
        return (result, policy)
    }

    // Access rules stay pinned to the binary. Only the exact same SGR
    // release may be supplied by a downloaded pack.
    init(directory: URL, pack: AtlasPackLease? = nil) {
        self.directory = directory
        self.pack = pack
    }

    func plan(region: AtlasCatalog.Region, from: GeoPoint, to: GeoPoint,
              priority: AtlasRoutePriority = .time) async throws -> AtlasRoutePlan {
        try Task.checkCancellation()
        guard !region.overview, region.contains(from), region.contains(to) else {
            throw AtlasRoutingError.outsideCoverage
        }
        guard !from.represents(to) else { throw AtlasRoutingError.noRoute }
        if cached?.region != region {
            restrictions = nil
            cached = nil
            cached = try PilotGraph(directory: graphDirectory(for: region), region: region)
        }
        try Task.checkCancellation()
        guard let graph = cached else { throw AtlasRoutingError.unavailable }
        let result = try graph.plan(from: from, to: to, priority: priority)
        try Task.checkCancellation()
        return result
    }
}

private struct PilotGraph {
    // Authenticate the entire app artifact before interpreting indices. These
    // pins are compiled into the application, never accepted from its caller.
    private static let pins = [
        "uz-tashkent": "745d151ad403dc086928b5f21450c3897ab5b84ec617bd6ff8b6b7933c9b9433",
        "sa-riyadh-ruh": "4fa398c2747bc84e69be82aadad6a7b9bdb7e63fc489e563c7e9b0d76485d8cb"
    ]
    let region: AtlasCatalog.Region
    private let data: Data

    private static func read(_ file: URL, maximum: Int = 90*1024*1024) throws -> Data {
        guard let meta = try? file.resourceValues(forKeys: [.fileSizeKey, .isRegularFileKey, .isSymbolicLinkKey]),
              meta.isRegularFile == true, meta.isSymbolicLink != true, let size = meta.fileSize,
              (144...maximum).contains(size),
              let bytes = try? Data(contentsOf: file), bytes.count == size else {
            throw AtlasRoutingError.unavailable
        }
        return bytes
    }

    private static func load(directory: URL, id: String) throws -> Data {
        let file = directory.appendingPathComponent(id + ".sgr")
        #if SPECTOR_COMPACT_ASSETS
        if !FileManager.default.fileExists(atPath: file.path) {
            // Release resources are compressed. Downloaded offline packages
            // retain their original graph and activation/checksum protocol.
            let sizes = ["sa-riyadh-ruh": 27_988_284, "uz-tashkent": 18_323_076]
            guard let count = sizes[id] else { throw AtlasRoutingError.unavailable }
            let archive = try read(directory.appendingPathComponent(id + ".sgrz"), maximum: count - 1)
            try Task.checkCancellation()
            var bytes = Data(count: count)
            let valid = bytes.withUnsafeMutableBytes { (output: UnsafeMutableRawBufferPointer) in
                archive.withUnsafeBytes { (input: UnsafeRawBufferPointer) in
                    spectorUnpackRoad(input.baseAddress, input.count, output.baseAddress, output.count)
                }
            }
            guard valid == 1 else { throw AtlasRoutingError.unavailable }
            try Task.checkCancellation()
            return bytes
        }
        #endif
        return try read(file)
    }

    init(directory: URL, region: AtlasCatalog.Region) throws {
        guard directory.isFileURL, let pin = Self.pins[region.id] else { throw AtlasRoutingError.unavailable }
        let bytes = try Self.load(directory: directory, id: region.id)
        guard PassengerDigest.hex(bytes) == pin else { throw AtlasRoutingError.unavailable }
        func hex(_ range: Range<Int>) -> String {
            bytes[range].map { String(format: "%02x", $0) }.joined()
        }
        guard bytes.prefix(8).elementsEqual("SPCTRT01".utf8), hex(8..<40) == region.graph_sha256,
              hex(40..<72) == region.archive_sha256,
              String(decoding: bytes[72..<88].prefix { $0 != 0 }, as: UTF8.self) == region.id else {
            throw AtlasRoutingError.unavailable
        }
        self.data = bytes
        self.region = region
    }

    var count: Int {
        data.withUnsafeBytes { Int(UInt32(littleEndian: $0.loadUnaligned(fromByteOffset: 92, as: UInt32.self))) }
    }

    func traffic(_ payload: Data, now: Date) throws -> AtlasTrafficSnapshot {
        let total = count
        return try data.withUnsafeBytes { (raw: UnsafeRawBufferPointer) in
            let graph = try GraphView(raw: raw, region: region, policy: nil)
            return try AtlasTrafficSnapshot(data: payload, region: region, edgeCount: total,
                                            now: now, geometry: graph.geometry, acceptsSpeed: graph.acceptsSpeed)
        }
    }

    func plan(from: GeoPoint, to: GeoPoint, priority: AtlasRoutePriority,
              policy: AtlasMotorcarPolicy? = nil, course: Double? = nil,
              traffic: AtlasTrafficSnapshot? = nil) throws -> AtlasRoutePlan {
        // No pointer can outlive the closure. The data is immutable, including
        // when a different release is subsequently installed on disk.
        try data.withUnsafeBytes { (raw: UnsafeRawBufferPointer) in
            let graph = try GraphView(raw: raw, region: region, policy: policy, traffic: traffic)
            return try graph.search(from: from, to: to, priority: priority, course: course)
        }
    }
}

private struct RoadProjection {
    let edge: Int
    let point: GeoPoint
    let fraction, offset: Double
    // Nearby alternatives are allowed, but the off-road distance is never
    // included in the path or advertised as a driven leg.
    var penalty: Double { ceil(offset * 3600 / 5) }  // Rust Fastest, milliseconds at 5 km/h
}

private struct RouteQueue {
    struct Entry {
        let state: Int
        let score, estimate: Double
        func before(_ other: Entry) -> Bool {
            estimate == other.estimate ? state < other.state : estimate < other.estimate
        }
    }

    private var entries: [Entry] = []

    mutating func push(_ value: Entry) throws {
        guard entries.count < 150_000 else { throw AtlasRoutingError.budget }
        var i = entries.count
        entries.append(value)
        while i > 0 {
            let p = (i - 1) / 2
            if !value.before(entries[p]) { break }
            entries[i] = entries[p]
            i = p
        }
        entries[i] = value
    }

    mutating func pop() -> Entry? {
        guard let first = entries.first else { return nil }
        let v = entries.removeLast()
        if entries.isEmpty { return first }
        var i = 0
        while 2 * i + 1 < entries.count {
            var child = 2 * i + 1
            if child + 1 < entries.count && entries[child+1].before(entries[child]) { child += 1 }
            if !entries[child].before(v) { break }
            entries[i] = entries[child]
            i = child
        }
        entries[i] = v
        return first
    }
}

/// SPCTRT01 uses little-endian 32-bit words. Node coordinates are signed E7,
/// edge lengths are millimetres, static durations are milliseconds. Each state
/// combines a directed edge and the active via-way path restrictions. The
/// compiler writes only legal successors, including for the final partial edge.
private struct GraphView {
    let raw: UnsafeRawBufferPointer
    let region: AtlasCatalog.Region
    private let edgeCount, states, columns, rows, step: Int
    private let roads, remap, offsets, arcs, cells, refs: Int
    private let west, south, heuristicScale: Double

    let policy: AtlasMotorcarPolicy?
    let traffic: AtlasTrafficSnapshot?
    init(raw: UnsafeRawBufferPointer, region: AtlasCatalog.Region, policy: AtlasMotorcarPolicy?,
         traffic: AtlasTrafficSnapshot? = nil) throws {
        self.traffic = traffic
        self.policy = policy
        func read(_ word: Int) -> Int {
            Int(UInt32(littleEndian: raw.loadUnaligned(fromByteOffset: word * 4, as: UInt32.self)))
        }
        self.raw = raw
        self.region = region
        let n = read(22), arcCount = read(25), refCount = read(28)
        edgeCount = read(23)
        states = read(24)
        columns = read(26)
        rows = read(27)
        step = read(34)
        heuristicScale = 1000 / Double(read(29))
        west = Double(read(30))
        south = Double(read(31))
        roads = 36 + n * 2
        remap = roads + edgeCount * 4
        offsets = remap + states - edgeCount
        arcs = offsets + states + 1
        cells = arcs + arcCount
        refs = cells + columns * rows + 1
        guard n > 0, edgeCount > 0, states >= edgeCount, states <= 1_000_000,
              columns > 0, rows > 0, step == 25_000, heuristicScale.isFinite,
              (refs + refCount) * 4 == raw.count, region.bounds.count == 4,
              region.bounds.enumerated().allSatisfy({ (Double(read(30 + $0.offset)) / 1e7) == $0.element })
        else { throw AtlasRoutingError.unavailable }
    }

    @inline(__always) private func word(_ i: Int) -> Int {
        Int(UInt32(littleEndian: raw.loadUnaligned(fromByteOffset: i * 4, as: UInt32.self)))
    }
    @inline(__always) private func edge(_ state: Int) -> Int {
        state < edgeCount ? state : word(remap + state - edgeCount)
    }
    private func node(_ id: Int) -> GeoPoint {
        GeoPoint(latitude: Double(word(37 + id * 2)) / 1e7, longitude: Double(word(36 + id * 2)) / 1e7)
    }
    private func length(_ e: Int) -> Double { Double(word(roads + e * 4 + 2)) }
    func geometry(_ edge: Int) -> [GeoPoint] {
        guard (0..<edgeCount).contains(edge) else { return [] }
        return [node(word(roads + 4 * edge)), node(word(roads + 4 * edge + 1))]
    }
    func acceptsSpeed(_ edge: Int, _ kmh: Double) -> Bool {
        guard (0..<edgeCount).contains(edge), kmh > 0 else { return false }
        // A different speed profile must not inflate or erase observed delay.
        let ms = Double(word(roads + edge * 4 + 3))
        return abs(length(edge) * 3.6 / kmh - ms) <= 1.5
    }
    private func time(_ e: Int) -> Double {
        // Observations can only slow a road, preserving the A* lower bound.
        Double(word(roads + e * 4 + 3)) * (traffic?.speeds[e]?.factor ?? 1)
    }

    private func snaps(_ point: GeoPoint, starting: Bool, course: Double? = nil) throws -> [RoadProjection] {
        let x = min(columns - 1, max(0, Int((point.longitude * 1e7 - west) / Double(step))))
        let y = min(rows - 1, max(0, Int((point.latitude * 1e7 - south) / Double(step))))
        let xScale = cos(point.latitude * .pi / 180) * 111_195.0
        let yScale = 111_195.0
        var seen: Set<Int> = []
        var choices: [RoadProjection] = []
        // Segment bounding boxes cover every cell they cross. The smallest
        // cell in either pilot is wider and taller than the snap radius.
        for row in max(0, y-1)...min(rows-1, y+1) {
            for col in max(0, x-1)...min(columns-1, x+1) {
                try Task.checkCancellation()
                let index = cells + row * columns + col
                for j in word(index)..<word(index+1) {
                    let e = word(refs+j)
                    guard seen.insert(e).inserted else { continue }
                    guard seen.count <= 16_384 else { throw AtlasRoutingError.budget }
                    guard policy?.allows(e) != false else { continue }
                    let a = node(word(roads + 4 * e)), b = node(word(roads + 4 * e + 1))
                    let dx = (b.longitude - a.longitude) * xScale, dy = (b.latitude - a.latitude) * yScale
                    let vx = (point.longitude - a.longitude) * xScale, vy = (point.latitude - a.latitude) * yScale
                    let fraction = (dx * vx + dy * vy) / (dx * dx + dy * dy)
                    let u = fraction <= 1e-9 ? 0 : fraction >= 1 - 1e-9 ? 1 : fraction
                    // Do not enter a zero-length leg just to supply a false incoming turn.
                    guard starting ? u < 1 : u > 0 else { continue }
                    let offset = hypot(vx - u * dx, vy - u * dy)
                    // Match the navigation endpoint's 80 m radius and 5 m slack.
                    guard offset <= 80 else { continue }
                    let projected = GeoPoint(latitude: a.latitude + (b.latitude - a.latitude) * u,
                                             longitude: a.longitude + (b.longitude - a.longitude) * u)
                    choices.append(RoadProjection(edge: e, point: projected, fraction: u, offset: offset))
                }
            }
        }
        choices.sort { $0.offset == $1.offset ? $0.edge < $1.edge : $0.offset < $1.offset }
        guard let first = choices.first else { throw AtlasRoutingError.noRoad }
        // Anchor the window before exclusions; a closure never widens it.
        let close = choices.prefix(16).filter { $0.offset <= first.offset + 5 && traffic?.closures[$0.edge] == nil }
        guard !close.isEmpty else { throw AtlasRoutingError.noRoute }
        guard let course, (0..<360).contains(course), starting, policy != nil else { return close }
        // Apply heading only to a moving, reliable fix, never a map pin.
        // Do not jump to a distant carriageway to satisfy an opposite heading.
        let aligned = close.filter { item in
            let a = node(word(roads + 4 * item.edge)), b = node(word(roads + 4 * item.edge + 1))
            let rad = atan2((b.longitude - a.longitude) * xScale, (b.latitude - a.latitude) * yScale)
            return cos(rad - course * .pi / 180) > 0.25
        }
        guard !aligned.isEmpty else { throw AtlasRoutingError.noRoad }
        return aligned
    }

    func search(from: GeoPoint, to: GeoPoint, priority: AtlasRoutePriority, course: Double?) throws -> AtlasRoutePlan {
        let origins = try snaps(from, starting: true, course: course)
        let targets = try snaps(to, starting: false)
        let finishes = Dictionary(uniqueKeysWithValues: targets.map { ($0.edge, $0) })
        let endX = to.longitude * 1e7, endY = to.latitude * 1e7
        func weight(_ e: Int) -> Double { priority == .time ? time(e) : length(e) }
        func penalty(_ snap: RoadProjection) -> Double { priority == .time ? snap.penalty : 0 }
        func heuristic(_ e: Int) -> Double {
            // Distance minimises actual driven millimetres among the allowed
            // projections. A time bound cannot be reused for this objective.
            if priority == .distance { return 0 }
            // The exporter bounds E7 motion per ms on every active edge.
            // Terminal offset penalties also exceed this lower bound.
            let i = 36 + word(roads + e * 4 + 1) * 2
            return hypot(Double(word(i)) - endX, Double(word(i+1)) - endY) * heuristicScale
        }

        struct Goal {
            let score: Double
            let terminal: RoadProjection
            let previous: Int?  // nil for a direct portion of a single edge
        }
        var best: Goal?
        var queue = RouteQueue()
        var costs = [Double](repeating: .infinity, count: states)
        var parent = [Int32](repeating: -1, count: states)
        for s in origins {
            let cost = penalty(s) + (1 - s.fraction) * weight(s.edge)
            costs[s.edge] = cost
            try queue.push(.init(state: s.edge, score: cost, estimate: cost + heuristic(s.edge)))
            if let dest = finishes[s.edge], dest.fraction > s.fraction,
               (dest.fraction - s.fraction) * length(s.edge) >= 1000 {
                let score = penalty(s) + (dest.fraction - s.fraction) * weight(s.edge) + penalty(dest)
                if score < (best?.score ?? .infinity) {
                    best = Goal(score: score, terminal: dest, previous: nil)
                }
            }
        }
        var pops = 0, transitions = 0
        while let current = queue.pop() {
            pops += 1
            if pops & 255 == 0 { try Task.checkCancellation() }
            guard pops <= 1_400_000 else { throw AtlasRoutingError.budget }
            if current.estimate >= (best?.score ?? .infinity) { break }
            let state = current.state
            guard current.score == costs[state] else { continue }
            for arc in word(offsets+state)..<word(offsets+state+1) {
                transitions += 1
                guard transitions <= 2_000_000 else { throw AtlasRoutingError.budget }
                let next = word(arcs + arc), e = edge(next)
                if policy?.allows(e) == false || traffic?.closures[e] != nil { continue }
                if let dest = finishes[e] {
                    let score = current.score + dest.fraction * weight(e) + penalty(dest)
                    if score < (best?.score ?? .infinity) {
                        best = Goal(score: score, terminal: dest, previous: state)
                    }
                }
                let score = current.score + weight(e)
                guard score < costs[next] else { continue }
                let estimate = score + heuristic(e)
                guard estimate < (best?.score ?? .infinity) else { continue }
                costs[next] = score
                parent[next] = Int32(state)
                try queue.push(.init(state: next, score: score, estimate: estimate))
            }
        }
        guard let winner = best else { throw AtlasRoutingError.noRoute }
        var chain = [winner.terminal.edge]
        var incomingStates = [-1]
        var cursor = winner.previous ?? -1
        while cursor >= 0 {
            guard chain.count < 8192 else { throw AtlasRoutingError.budget }
            chain.append(edge(cursor))
            incomingStates.append(cursor)
            cursor = Int(parent[cursor])
        }
        guard let start = origins.first(where: { $0.edge == chain.last }) else {
            throw AtlasRoutingError.unavailable
        }
        var path = [start.point], metres = 0.0, seconds = 0.0
        var segments = [AtlasRoutePlan.Segment]()
        segments.reserveCapacity(chain.count)
        for i in chain.indices.reversed() {
            if i & 255 == 0 { try Task.checkCancellation() }
            let e = chain[i]
            // The chain is stored destination first. A missing edge must
            // never turn into a chord between unrelated graph nodes.
            if i + 1 < chain.count {
                guard word(roads + 4 * chain[i + 1] + 1) == word(roads + 4 * e) else {
                    throw AtlasRoutingError.unavailable
                }
            }
            let fraction = (i == 0 ? winner.terminal.fraction : 1) - (i == chain.count - 1 ? start.fraction : 0)
            let distance = length(e) * fraction / 1000
            var segment = AtlasRoutePlan.Segment(edge: e, metres: distance, seconds: time(e) * fraction / 1000)
            segment.observation = traffic?.speeds[e]
            if let policy, i > 0 {
                let state = incomingStates[i]
                for arc in word(offsets + state)..<word(offsets + state + 1) {
                    let candidate = edge(word(arcs + arc))
                    guard candidate != chain[i-1], policy.allows(candidate), traffic?.closures[candidate] == nil,
                          word(roads + 4 * candidate + 1) != word(roads + 4 * e) else { continue }
                    let branch = node(word(roads + 4 * candidate + 1))
                    if !segment.branches.contains(branch) { segment.branches.append(branch) }
                }
            }
            segments.append(segment)
            metres += distance
            seconds += time(e) * fraction / 1000
            path.append(i == 0 ? winner.terminal.point : node(word(roads + e * 4 + 1)))
        }
        guard metres >= 1, seconds > 0,
              SpectorRoadGeometry.accepts(path, metres: metres, inside: region.contains) else {
            throw AtlasRoutingError.noRoute
        }
        let hasClosure = traffic?.closures.isEmpty == false
        let usesReport = hasClosure || segments.contains { $0.observation != nil }
        return AtlasRoutePlan(path: path, metres: metres, seconds: seconds,
                              startOffset: start.offset, endOffset: winner.terminal.offset,
                              source: policy == nil ? .regional : .localCar, segments: segments, graph: region.graph_sha256,
                              trafficExpires: usesReport ? traffic?.expiresAt : nil, trafficClosures: hasClosure)
    }
}
