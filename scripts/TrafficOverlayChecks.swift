import Foundation

/// Synthetic coordinates only. Exercises the exact geometry handed to MapLibre.
@main
enum TrafficOverlayChecks {
    typealias Overlay = SpectorTrafficOverlay

    static func main() {
        let now = Date(timeIntervalSince1970: 100)
        let limit = now.addingTimeInterval(30)
        func point(_ x: Double, _ y: Double = 24) -> GeoPoint {
            GeoPoint(latitude: y, longitude: x)
        }
        let path = [point(46), point(46.1), point(46.1, 24.2), point(46.2, 24.2),
                    point(46.3, 24.2), point(46.3), point(46.4), point(46.5), point(46.6)]
        let spans: [Overlay.Span] = [
            .init(first: 0, last: 2, kind: .slow),
            // 2 → 3 has no data, even though its neighbours have the same grade.
            .init(first: 3, last: 5, kind: .slow),
            .init(first: 5, last: 6, kind: .flowing),
            .init(first: 6, last: 7, kind: .heavy),
            .init(first: 7, last: 8, kind: .closed)
        ]
        let blocked = [[point(46.05), point(46.05, 24.05)], [point(46.9), point(46.95)]]
        let overlay = Overlay(path: path, spans: spans, expiresAt: limit, closures: blocked)
        let paint = overlay.drawing(for: path, now: now)!
        precondition(paint.lines[.slow] == [path[0...2], path[3...5]])
        precondition(paint.lines[.flowing] == [path[5...6]] && paint.lines[.heavy] == [path[6...7]])
        precondition(paint.lines[.closed] == [path[7...8], blocked[0][...], blocked[1][...]])
        precondition(paint.signs.count == 3 && paint.signs[0].represents(point(46.55)))
        precondition(overlay.drawing(for: path, now: limit) == nil)
        precondition(overlay.drawing(for: path, now: limit.addingTimeInterval(1)) == nil)
        precondition(overlay.drawing(for: path.reversed(), now: now) == nil)
        precondition(overlay.drawing(for: [], now: now) == nil)
        var changed = path
        changed[4] = point(46.3000000001, 24.2)
        precondition(overlay.drawing(for: changed, now: now) == nil)

        func draw(_ spans: [Overlay.Span], _ route: [GeoPoint] = path, _ closures: [[GeoPoint]] = [],
                  expiry: Date = limit) -> Overlay.Drawing? {
            Overlay(path: route, spans: spans, expiresAt: expiry, closures: closures)
                .drawing(for: route, now: now)
        }
        // Routing can remove closed edges entirely, or return no route.
        precondition(draw([], [], blocked)?.lines[.closed]?.count == 2)
        precondition(draw([], path, blocked)?.lines.count == 1)
        precondition(draw([], []) == nil && draw([], path) == nil)
        precondition(draw(spans, []) == nil && draw(spans, [path[0]]) == nil)
        precondition(draw(spans, path, [[path[0], path[0]]]) == nil)
        precondition(draw(spans, path, [path]) == nil)
        precondition(draw(spans, path, [blocked[0], [point(179), point(-179)]]) == nil)
        let closures = (0..<150).map { index -> [GeoPoint] in
            let x = 46 + Double(index) / 1_000
            return [point(x), point(x, 24.001)]
        }
        precondition(draw([], [], closures)?.lines[.closed]?.count == 150)
        precondition(draw([], [], closures + [blocked[0]]) == nil)
        precondition(draw(spans, expiry: Date(timeIntervalSince1970: .infinity)) == nil)
        precondition(draw(spans, expiry: Date(timeIntervalSince1970: .nan)) == nil)

        for malformed in [(-1, 3), (2, 2), (3, 1), (1, 9), (Int.min, Int.max)] {
            precondition(draw([.init(first: malformed.0, last: malformed.1, kind: .flowing)]) == nil)
        }
        precondition(draw(spans.reversed()) == nil)
        precondition(draw([spans[0], .init(first: 1, last: 6, kind: .closed)]) == nil)
        changed[4] = point(.nan) // A bad vertex anywhere invalidates the whole line.
        precondition(draw([spans[0]], changed, blocked) == nil)
        precondition(draw([spans[0]], [point(1), point(1), point(1), point(2)]) == nil)
        let bent = draw([.init(first: 0, last: 2, kind: .closed)])!.signs[0]
        precondition(abs(bent.longitude - 46.1) < 1e-9 && bent.latitude > 24 && bent.latitude < 24.2)

        let long = (0..<50_000).map { point(46 + Double($0) * 0.00001) }
        let many = (0..<1_024).map { Overlay.Span(first: 2*$0, last: 2*$0 + 1, kind: .slow) }
        precondition(draw(many, long)?.lines[.slow]?.count == 1_024)
        precondition(draw(many + [.init(first: 2048, last: 2049, kind: .heavy)], long) == nil)
        precondition(draw([.init(first: 0, last: 49_999, kind: .heavy)], long)?.lines[.heavy]?.first?.count == 50_000)

        let signs = (0..<25).map { point(Double($0)) }
        let places = Overlay.Drawing(signs: signs)
        let viewport = CGRect(x: 0, y: 0, width: 360, height: 200)
        func project(_ p: GeoPoint) -> CGPoint { CGPoint(x: p.longitude * 45, y: 95) }
        let positions = places.visibleSigns(in: viewport, avoiding: [CGPoint(x: 90, y: 100)], project: project)
        precondition(positions == [point(1), point(3), point(5), point(7)])
        let moved = places.visibleSigns(in: viewport.offsetBy(dx: 180, dy: 0), avoiding: [], project: project)
        precondition(moved == [point(5), point(7), point(9), point(11)])
        precondition(places.visibleSigns(in: .zero, avoiding: [], project: project).isEmpty)
        precondition(places.visibleSigns(in: viewport, avoiding: []) { _ in CGPoint(x: CGFloat.nan, y: 60) }.isEmpty)
        precondition(places.visibleSigns(in: CGRect(x: 0, y: 0, width: 1200, height: 300),
                                        avoiding: [], project: project).count == 10)
        print("PASS Traffic overlay · exact slices and gaps, expiry, independent closures, bounds, 50k vertices, sign placement")
    }
}
