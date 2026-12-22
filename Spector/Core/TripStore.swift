import CoreLocation
import SwiftUI
import MapKit
import Combine

@MainActor
final class TripStore: ObservableObject {
    @Published private(set) var draft = TripDraft()
    @Published private(set) var route: RouteSummary?
    @Published private(set) var quotes: [FareQuote] = []
    @Published var selectedFare: FareClass = .comfort
    @Published var payment: PaymentMethod = .cash
    @Published var preferences: Set<RidePreference> = []
    @Published private(set) var ride: Ride?
    @Published private(set) var history: [Ride] = []
    @Published private(set) var routeLoading = false
    @Published private(set) var quoteLoading = false
    @Published private(set) var actionBusy = false
    @Published private(set) var routeUnavailable = false
    @Published var errorKey: String?
    @Published var camera: MapCameraPosition = .region(.init(center: RidePlace.olaya.point.coordinate, latitudinalMeters: 8_000, longitudinalMeters: 8_000))
    @Published var satellite = false
    @Published var panelExpanded = true
    @Published var savedPlaces: [RidePlace] = [.olaya, .kingdom]

    let mapService = AppleMapService()
    private let service: any RideService
    private var quoteTask: Task<Void, Never>?
    private var routeTask: Task<Void, Never>?
    private var generation = UUID()
    private var quoteDraft: TripDraft?
    private var pendingRequest: BookingRequest?
    private var started = false

    init(service: any RideService = DemoRideService()) { self.service = service }
    var isDemo: Bool { service is any DemoRideControlling }
    var selectedQuote: FareQuote? { quotes.first(where: { $0.fare == selectedFare }) }
    var canBook: Bool { ride == nil && !actionBusy && !quoteLoading && draft.isValid && quoteDraft == draft && selectedQuote?.isExpired == false }

    func start() { guard !started else { return }; started = true; refresh() }
    func setPickup(_ place: RidePlace) { guard ride == nil, !actionBusy else { return }; draft.pickup = place; changedDraft() }
    func setDestination(_ place: RidePlace) { guard ride == nil, !actionBusy else { return }; draft.destination = place; changedDraft() }
    func addStop(_ place: RidePlace) { guard ride == nil, !actionBusy, draft.stops.count < 3 else { return }; draft.stops.append(place); changedDraft() }
    func editStop(_ index: Int, _ place: RidePlace) { guard ride == nil, !actionBusy, draft.stops.indices.contains(index) else { return }; draft.stops[index] = place; changedDraft() }
    func removeStop(_ index: Int) { guard ride == nil, !actionBusy, draft.stops.indices.contains(index) else { return }; draft.stops.remove(at: index); changedDraft() }
    func clearDestination() { guard ride == nil, !actionBusy else { return }; draft.destination = nil; draft.stops = []; changedDraft() }
    func repeatTrip(_ previous: Ride) { guard ride == nil, !actionBusy else { return }; draft = previous.request.draft; selectedFare = previous.request.quote.fare; changedDraft() }
    private func changedDraft() { pendingRequest = nil; errorKey = nil; refresh() }

    func refresh() {
        guard ride == nil, !actionBusy else { return }
        quoteTask?.cancel(); routeTask?.cancel(); generation = UUID()
        let currentGeneration = generation, input = draft
        quotes = []; route = nil; quoteDraft = nil; quoteLoading = false; routeLoading = false; routeUnavailable = false
        centerOnDraft()
        guard input.isValid else { if input.destination != nil { errorKey = "error.invalidRoute" }; return }
        quoteLoading = true; routeLoading = true
        quoteTask = Task { [weak self, service] in
            do {
                let result = try await service.quotes(for: input)
                guard !Task.isCancelled, let self, self.generation == currentGeneration else { return }
                self.quotes = result; self.quoteDraft = input; self.quoteLoading = false
                if !result.contains(where: { $0.fare == self.selectedFare }), let first = result.first { self.selectedFare = first.fare }
            } catch {
                guard !Task.isCancelled, let self, self.generation == currentGeneration else { return }
                self.quoteLoading = false; self.errorKey = Self.key(for: error)
            }
        }
        routeTask = Task { [weak self, mapService] in
            do {
                let summary = try await mapService.route(for: input)
                guard !Task.isCancelled, let self, self.generation == currentGeneration else { return }
                self.route = summary; self.routeLoading = false; self.centerOnDraft()
            } catch {
                guard !Task.isCancelled, let self, self.generation == currentGeneration else { return }
                self.routeLoading = false; self.routeUnavailable = true
            }
        }
    }
    func refreshIfExpired() { if ride == nil && !quoteLoading && selectedQuote?.isExpired == true { refresh() } }
    func centerOnDraft() {
        let points = (route?.coordinates ?? draft.places.map(\.point)).filter(\.isValid)
        guard let first = points.first else { return }
        var lowLat = first.latitude, highLat = first.latitude, lowLon = first.longitude, highLon = first.longitude
        for p in points { lowLat = min(lowLat, p.latitude); highLat = max(highLat, p.latitude); lowLon = min(lowLon, p.longitude); highLon = max(highLon, p.longitude) }
        let region = MKCoordinateRegion(center: .init(latitude: (lowLat + highLat) / 2, longitude: (lowLon + highLon) / 2), span: .init(latitudeDelta: max(0.018, (highLat-lowLat)*1.7), longitudeDelta: max(0.018, (highLon-lowLon)*1.7)))
        camera = .region(region)
    }
    func focusOnLocation(_ location: CLLocation) {
        guard CLLocationCoordinate2DIsValid(location.coordinate) else { return }
        camera = .region(.init(center: location.coordinate, latitudinalMeters: 2200, longitudinalMeters: 2200))
    }
    func book() async {
        guard canBook, let quote = selectedQuote else { refreshIfExpired(); return }
        actionBusy = true; defer { actionBusy = false }
        let request: BookingRequest
        if let previous = pendingRequest, previous.draft == draft, previous.quote == quote, previous.payment == payment, previous.preferences == preferences {
            request = previous
        } else {
            request = BookingRequest(idempotencyKey: UUID(), draft: draft, quote: quote, payment: payment, preferences: preferences)
            pendingRequest = request
        }
        do { ride = try await service.book(request); pendingRequest = nil; panelExpanded = true }
        catch { errorKey = Self.key(for: error) }
    }
    func advanceDemo() async {
        guard let id = ride?.id, !actionBusy, let demo = service as? any DemoRideControlling else { return }
        actionBusy = true; defer { actionBusy = false }
        do { applyRide(try await demo.advance(id: id)) } catch { errorKey = Self.key(for: error) }
    }
    func cancel() async {
        guard let id = ride?.id, !actionBusy else { return }
        actionBusy = true; defer { actionBusy = false }
        do { applyRide(try await service.cancel(id: id)) } catch { errorKey = Self.key(for: error) }
    }
    func rate(_ stars: Int) async {
        guard let id = ride?.id, ride?.phase == .completed, !actionBusy else { return }
        actionBusy = true; defer { actionBusy = false }
        do { applyRide(try await service.rate(id: id, stars: stars)) } catch { errorKey = Self.key(for: error) }
    }
    func closeTrip() { guard ride?.phase.isTerminal == true, !actionBusy else { return }; ride = nil; pendingRequest = nil; draft.destination = nil; draft.stops = []; refresh() }
    private func applyRide(_ value: Ride) {
        ride = value
        if value.phase.isTerminal {
            if let index = history.firstIndex(where: { $0.id == value.id }) { history[index] = value } else { history.insert(value, at: 0) }
        }
    }
    static func key(for error: Error) -> String { (error as? RideError)?.errorDescription ?? "error.serviceUnavailable" }
}
