import Combine
import CoreLocation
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
final class LocalAtlasService: PassengerMapService {
    private func localRegion(_ point: GeoPoint) throws -> (AtlasCatalog, AtlasCatalog.Region) {
        guard let root = AtlasCatalog.resourceDirectory else { throw RideError.serviceUnavailable }
        let catalog = try AtlasCatalog(root: root)
        guard let region = catalog.regions.first(where: { !$0.overview && $0.contains(point) })
        else { throw RideError.serviceUnavailable }
        return (catalog, region)
    }

    func search(_ query: String, nearby point: GeoPoint, language: String, airport: Bool) async throws -> PassengerSearchResult {
        let (catalog, region) = try localRegion(point)
        let index = try AtlasIndex(catalog: catalog, region: region)
        let hits = try await index.search(query)
        let places = hits.map { RidePlace(name: $0.title, detail: $0.address ?? "", point: $0.point) }
        return PassengerSearchResult(places: places, metadata: nil)
    }
    func reverse(_ point: GeoPoint, language: String) async throws -> RidePlace {
        _ = try localRegion(point)
        return RidePlace(name: String(format: "%.5f, %.5f", point.latitude, point.longitude), point: point)
    }
    func pickupOptions(_ point: GeoPoint, siteID: String?) async throws -> PickupOptions {
        throw RideError.serviceUnavailable
    }
    func route(for draft: TripDraft) async throws -> RouteSummary {
        guard draft.isValid, let root = Bundle.main.resourceURL else { throw RideError.invalidRoute }
        let (_, region) = try localRegion(draft.pickup.point)
        let router = AtlasRouting(directory: root.appendingPathComponent("SpectorRouting", isDirectory: true))
        var path = [GeoPoint]()
        var metres = 0.0
        var seconds = 0.0
        for (a, b) in zip(draft.places, draft.places.dropFirst()) {
            let leg = try await router.plan(region: region, from: a.point, to: b.point)
            guard !leg.path.isEmpty else { throw RideError.noRoadTravel }
            if path.isEmpty { path = leg.path }
            else {
                // Two independent curb snaps may be on different carriageways.
                guard path.last == leg.path.first else { throw RideError.noRoadTravel }
                path.append(contentsOf: leg.path.dropFirst())
            }
            metres += leg.metres
            seconds += leg.seconds
        }
        return RouteSummary(coordinates: path, distanceMeters: metres, durationSeconds: seconds)
    }
}
