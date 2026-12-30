import Foundation
#if canImport(CoreGraphics)
import CoreGraphics
#endif

/// A projection of verified conditions on the exact line currently displayed.
/// Spans use inclusive vertex indices. Unreported edges keep the base route colour.
struct SpectorTrafficOverlay: Equatable, Sendable {
    enum Kind: String, CaseIterable, Sendable {
        case flowing, slow, heavy, closed
        var label: String { "flowPaint." + rawValue }
    }

    struct Span: Equatable, Sendable {
        let first: Int
        let last: Int
        let kind: Kind
    }

    let path: [GeoPoint]
    let spans: [Span]
    let expiresAt: Date
    /// Standalone, directed closed edges can remain when routing avoids them.
    let closures: [[GeoPoint]]

    init(path: [GeoPoint], spans: [Span], expiresAt: Date, closures: [[GeoPoint]] = []) {
        self.path = path
        self.spans = spans
        self.expiresAt = expiresAt
        self.closures = closures
    }

    struct Drawing {
        // One multi-line per colour, one independent part per span. Never
        // concatenate two parts, even when they have the same colour.
        var lines: [Kind: [ArraySlice<GeoPoint>]] = [:]
        var signs: [GeoPoint] = []

        /// The line stays visible even when there is no room for its sign.
        /// Work in screen points so the separation holds through zoom changes.
        func visibleSigns(in bounds: CGRect, avoiding pins: [CGPoint],
                          project: (GeoPoint) -> CGPoint) -> [GeoPoint] {
            guard bounds.width >= 32, bounds.height >= 32 else { return [] }
            let inside = bounds.insetBy(dx: 16, dy: 16)
            var placed: [CGPoint] = []
            var visible: [GeoPoint] = []
            for sign in signs {
                let p = project(sign)
                guard p.x.isFinite, p.y.isFinite, inside.contains(p),
                      !pins.contains(where: { hypot($0.x - p.x, $0.y - p.y) < 44 }),
                      !placed.contains(where: { hypot($0.x - p.x, $0.y - p.y) < 62 })
                else { continue }
                visible.append(sign)
                placed.append(p)
                if visible.count == 10 { break }
            }
            return visible
        }
    }

    func drawing(for route: [GeoPoint], now: Date = Date()) -> Drawing? {
        guard expiresAt.timeIntervalSince(now).isFinite, expiresAt > now,
              spans.count <= 1_024, closures.count <= 150, !spans.isEmpty || !closures.isEmpty,
              path == route, path.isEmpty || SpectorRoadGeometry.accepts(path) else { return nil }
        var drawing = Drawing()
        var end = 0
        for span in spans {
            guard end <= span.first, span.first < span.last, span.last < path.count else { return nil }
            let points = path[span.first...span.last]
            guard points.contains(where: { $0 != path[span.first] }) else { return nil }
            drawing.lines[span.kind, default: []].append(points)
            if span.kind == .closed { drawing.signs.append(Self.middle(of: points)) }
            end = span.last
        }
        for edge in closures {
            guard edge.count == 2, SpectorRoadGeometry.accepts(edge) else { return nil }
            drawing.lines[.closed, default: []].append(edge[...])
            drawing.signs.append(Self.middle(of: edge[...]))
        }
        return drawing
    }

    /// Halfway along the rendered Web Mercator line. Averaging the endpoints
    /// of a bend could put a closure sign on a neighbouring street.
    private static func middle(of points: ArraySlice<GeoPoint>) -> GeoPoint {
        let radians = Double.pi / 180
        let xy = points.map { ($0.longitude * radians, asinh(tan($0.latitude * radians))) }
        let lengths = zip(xy, xy.dropFirst()).map { a, b in hypot(b.0 - a.0, b.1 - a.1) }
        var remaining = lengths.reduce(0, +) / 2
        for (i, length) in lengths.enumerated() where length > 0 {
            if remaining <= length {
                let (x, y) = xy[i]
                let fraction = remaining / length
                let mx = x + (xy[i + 1].0 - x) * fraction
                let my = y + (xy[i + 1].1 - y) * fraction
                return GeoPoint(latitude: atan(sinh(my)) / radians, longitude: mx / radians)
            }
            remaining -= length
        }
        return points[points.startIndex]
    }
}
