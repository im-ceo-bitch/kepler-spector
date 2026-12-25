import Combine
import CoreLocation
import MapKit
import Foundation

extension GeoPoint {
    var coordinate: CLLocationCoordinate2D { .init(latitude: latitude, longitude: longitude) }
    init(_ coordinate: CLLocationCoordinate2D) { self.init(latitude: coordinate.latitude, longitude: coordinate.longitude) }
}

@MainActor
final class LocationProvider: NSObject, ObservableObject, @preconcurrency CLLocationManagerDelegate {
    @Published private(set) var location: CLLocation?
    @Published private(set) var errorKey: String?
    @Published private(set) var isRequesting = false
    @Published private(set) var authorizationStatus: CLAuthorizationStatus = .notDetermined
    private let manager = CLLocationManager()
    private var requested = false
    override init() {
        super.init()
        authorizationStatus = manager.authorizationStatus
        manager.delegate = self
        manager.desiredAccuracy = kCLLocationAccuracyHundredMeters
    }
    func request() {
        errorKey = nil; requested = true; isRequesting = true
        switch manager.authorizationStatus {
        case .notDetermined: manager.requestWhenInUseAuthorization()
        case .authorizedWhenInUse, .authorizedAlways: manager.requestLocation()
        case .denied, .restricted: finishError("location.denied")
        @unknown default: finishError("location.unavailable")
        }
    }
    func clearError() { errorKey = nil }
    func locationManagerDidChangeAuthorization(_ manager: CLLocationManager) {
        authorizationStatus = manager.authorizationStatus
        guard requested else { return }
        switch manager.authorizationStatus {
        case .authorizedWhenInUse, .authorizedAlways: manager.requestLocation()
        case .denied, .restricted: finishError("location.denied")
        default: break
        }
    }
    func locationManager(_ manager: CLLocationManager, didUpdateLocations locations: [CLLocation]) {
        guard requested else { return }
        guard let latest = locations.last, latest.horizontalAccuracy >= 0, CLLocationCoordinate2DIsValid(latest.coordinate) else { finishError("location.unavailable"); return }
        requested = false; isRequesting = false; location = latest
    }
    func locationManager(_ manager: CLLocationManager, didFailWithError error: Error) {
        guard requested else { return }; finishError("location.unavailable")
    }
    private func finishError(_ key: String) { requested = false; isRequesting = false; errorKey = key }
}

@MainActor
final class AppleMapService {
    func search(_ query: String, nearby point: GeoPoint) async throws -> [RidePlace] {
        let request = MKLocalSearch.Request()
        request.naturalLanguageQuery = query
        request.region = MKCoordinateRegion(center: point.coordinate, latitudinalMeters: 80_000, longitudinalMeters: 80_000)
        let search = MKLocalSearch(request: request)
        let response = try await withTaskCancellationHandler {
            try await search.start()
        } onCancel: {
            Task { @MainActor in search.cancel() }
        }
        try Task.checkCancellation()
        return response.mapItems.compactMap { item in
            let point = GeoPoint(item.placemark.coordinate)
            guard point.isValid else { return nil }
            let detail = [item.placemark.subLocality, item.placemark.locality, item.placemark.country].compactMap { $0 }.joined(separator: ", ")
            return RidePlace(name: item.name ?? item.placemark.title ?? "Location", detail: detail, point: point)
        }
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
