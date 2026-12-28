import Combine
import CoreLocation
import MapKit
import Foundation

extension GeoPoint {
    var coordinate: CLLocationCoordinate2D { .init(latitude: latitude, longitude: longitude) }
    init(_ coordinate: CLLocationCoordinate2D) { self.init(latitude: coordinate.latitude, longitude: coordinate.longitude) }
}

@MainActor
final class LocationProvider: NSObject, ObservableObject, CLLocationManagerDelegate {
    @Published private(set) var location: CLLocation?
    @Published private(set) var errorKey: String?
    @Published private(set) var isRequesting = false
    @Published private(set) var authorizationStatus: CLAuthorizationStatus = .notDetermined
    private let manager = CLLocationManager()
    private var requested = false
    private var requestingFix = false
    private var timeout: Task<Void, Never>?
    override init() {
        super.init()
        authorizationStatus = manager.authorizationStatus
        manager.delegate = self
        // One-shot request only. The operating system may still return an approximate fix.
        manager.desiredAccuracy = kCLLocationAccuracyNearestTenMeters
    }
    static let maximumFixAge: TimeInterval = 60
    var authorized: Bool {
        authorizationStatus == .authorizedWhenInUse || authorizationStatus == .authorizedAlways
    }
    func freshLocation(at now: Date = Date()) -> CLLocation? {
        guard authorized, let location, Self.isFresh(location, at: now) else { return nil }
        return location
    }
    static func isFresh(_ fix: CLLocation, at now: Date) -> Bool {
        let age = now.timeIntervalSince(fix.timestamp)
        return fix.horizontalAccuracy.isFinite && fix.horizontalAccuracy >= 0
            && CLLocationCoordinate2DIsValid(fix.coordinate) && age >= 0 && age <= maximumFixAge
    }
    func request() {
        guard !isRequesting else { return }
        location = nil
        errorKey = nil; requested = true; isRequesting = true
        switch manager.authorizationStatus {
        case .notDetermined: manager.requestWhenInUseAuthorization()
        case .authorizedWhenInUse, .authorizedAlways: beginFix()
        case .denied, .restricted: finishError("location.denied")
        @unknown default: finishError("location.unavailable")
        }
    }
    func clearError() { errorKey = nil }
    func locationManagerDidChangeAuthorization(_ manager: CLLocationManager) {
        authorizationStatus = manager.authorizationStatus
        if !authorized { location = nil }
        guard requested else { return }
        switch manager.authorizationStatus {
        case .authorizedWhenInUse, .authorizedAlways: beginFix()
        case .denied, .restricted: finishError("location.denied")
        default: break
        }
    }
    func locationManager(_ manager: CLLocationManager, didUpdateLocations locations: [CLLocation]) {
        guard requested else { return }
        guard let latest = locations.last, authorized, Self.isFresh(latest, at: Date()) else { finishError("location.unavailable"); return }
        finishRequest()
        location = latest
    }
    func locationManager(_ manager: CLLocationManager, didFailWithError error: Error) {
        guard requested else { return }; finishError("location.unavailable")
    }
    private func beginFix() {
        guard requested, !requestingFix else { return }
        requestingFix = true
        manager.requestLocation()
        timeout?.cancel()
        timeout = Task { [weak self] in
            do { try await Task.sleep(for: .seconds(25)) } catch { return }
            guard let self, self.requested, self.requestingFix else { return }
            self.manager.stopUpdatingLocation()
            self.finishError("location.unavailable")
        }
    }
    private func finishRequest() {
        requested = false
        requestingFix = false
        timeout?.cancel()
        timeout = nil
        isRequesting = false
    }
    private func finishError(_ key: String) {
        finishRequest()
        location = nil
        errorKey = key
    }
}

@MainActor
final class AppleMapService: PassengerMapService {
    func search(_ query: String, nearby point: GeoPoint, language: String = "en", airport: Bool = false) async throws -> PassengerSearchResult {
        let request = MKLocalSearch.Request()
        request.naturalLanguageQuery = airport && query.isEmpty ? "airport" : query
        request.region = MKCoordinateRegion(center: point.coordinate, latitudinalMeters: 80_000, longitudinalMeters: 80_000)
        let search = MKLocalSearch(request: request)
        let response = try await withTaskCancellationHandler {
            try await search.start()
        } onCancel: {
            Task { @MainActor in search.cancel() }
        }
        try Task.checkCancellation()
        let places: [RidePlace] = response.mapItems.compactMap { item in
            let point = GeoPoint(item.placemark.coordinate)
            guard point.isValid else { return nil }
            let detail = [item.placemark.subLocality, item.placemark.locality, item.placemark.country].compactMap { $0 }.joined(separator: ", ")
            return RidePlace(name: item.name ?? item.placemark.title ?? SpectorCopy.text("location.title", language: language), detail: detail, point: point)
        }
        return PassengerSearchResult(places: places, metadata: nil)
    }
    func reverse(_ point: GeoPoint, language: String) async throws -> RidePlace {
        RidePlace(name: String(format: "%.5f, %.5f", point.latitude, point.longitude), point: point)
    }
    func pickupOptions(_ point: GeoPoint, siteID: String?) async throws -> PickupOptions {
        throw RideError.serviceUnavailable // Road evidence is available only in the paired service.
    }
    func route(for draft: TripDraft) async throws -> RouteSummary {
        guard draft.isValid else { throw RideError.invalidRoute }
        let points = draft.places
        var all: [GeoPoint] = []
        var distance: Double = 0, duration: Double = 0
        for (source, target) in zip(points, points.dropFirst()) {
            try Task.checkCancellation()
            let request = MKDirections.Request()
            request.source = MKMapItem(placemark: MKPlacemark(coordinate: source.point.coordinate))
            request.destination = MKMapItem(placemark: MKPlacemark(coordinate: target.point.coordinate))
            request.transportType = .automobile
            let directions = MKDirections(request: request)
            let response = try await withTaskCancellationHandler {
                try await directions.calculate()
            } onCancel: {
                Task { @MainActor in directions.cancel() }
            }
            try Task.checkCancellation()
            guard let leg = response.routes.first else { throw RideError.serviceUnavailable }
            var coordinates = Array(repeating: CLLocationCoordinate2D(), count: leg.polyline.pointCount)
            leg.polyline.getCoordinates(&coordinates, range: NSRange(location: 0, length: leg.polyline.pointCount))
            all.append(contentsOf: coordinates.map(GeoPoint.init))
            distance += leg.distance; duration += leg.expectedTravelTime
        }
        return RouteSummary(coordinates: all, distanceMeters: distance, durationSeconds: duration)
    }
}
