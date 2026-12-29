import Foundation

/// The only external map payload. No API token, phone number, order, route
/// geometry, search text, vehicle position or account identifier is accepted.
enum MapHandoff: Equatable, Sendable {
    case browse
    case camera(GeoPoint, Double)
    case pin(GeoPoint)
    case directions(GeoPoint?, GeoPoint)

    static func target(selected: GeoPoint? = nil, from a: GeoPoint? = nil, to b: GeoPoint? = nil,
                       center: GeoPoint, zoom: Double) -> Self {
        if let selected { return .pin(selected) }
        if let a, let b, !a.represents(b) { return .directions(a, b) }
        if let place = b ?? a { return .pin(place) }
        return .camera(center, zoom)
    }

    var message: String {
        switch self {
        case .browse: return "handoff.browse"
        case .camera: return "handoff.center"
        case .pin: return "handoff.pin"
        case .directions(nil, _): return "handoff.destination"
        case .directions: return "handoff.route"
        }
    }

    var isValid: Bool {
        switch self {
        case .browse: return true
        case let .camera(point, zoom): return point.isValid && zoom.isFinite
        case let .pin(point): return point.isValid
        case let .directions(start, end): return (start?.isValid ?? true) && end.isValid
        }
    }

    // MapLibre zoom is measured in 512-point tiles. Fit a phone-width view
    // and leave the original renderer's exact, fractional camera untouched.
    static func span(zoom: Double) -> Double {
        min(160, max(0.0002, 360 * 390 / (512 * pow(2, min(21, max(0, zoom))))))
    }

    var url: URL? {
        if #available(iOS 18.4, *) { return appleURL(unified: true) }
        return appleURL(unified: false)
    }

    func appleURL(unified: Bool) -> URL? {
        guard isValid else { return nil }
        let locale = Locale(identifier: "en_US_POSIX")
        func pair(_ point: GeoPoint) -> String {
            String(format: "%.7f,%.7f", locale: locale, point.latitude, point.longitude)
        }
        var request = URLComponents()
        request.scheme = "https"
        request.host = "maps.apple.com"
        request.path = "/"
        var query: [URLQueryItem] = []
        switch self {
        case .browse:
            break
        case let .camera(center, zoom):
            if unified {
                request.path = "/frame"
                let delta = String(format: "%.7f", locale: locale, Self.span(zoom: zoom))
                query = [.init(name: "center", value: pair(center)), .init(name: "span", value: delta + "," + delta)]
            } else {
                query = [.init(name: "ll", value: pair(center)),
                         .init(name: "z", value: String(Int(min(21, max(2, zoom.rounded())))))]
            }
        case let .pin(point):
            if unified {
                request.path = "/place"
                query = [.init(name: "coordinate", value: pair(point))]
            } else {
                query = [.init(name: "ll", value: pair(point)), .init(name: "q", value: pair(point))]
            }
        case let .directions(start, end):
            if unified { request.path = "/directions" }
            if let start { query.append(.init(name: unified ? "source" : "saddr", value: pair(start))) }
            query.append(.init(name: unified ? "destination" : "daddr", value: pair(end)))
            query.append(.init(name: unified ? "mode" : "dirflg", value: unified ? "driving" : "d"))
        }
        if !query.isEmpty { request.queryItems = query }
        return request.url
    }
}
