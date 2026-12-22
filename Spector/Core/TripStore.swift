import CoreLocation
import SwiftUI
import MapKit
import Combine

/// Map gestures only invalidate the native map, never the booking sheet.
@MainActor
final class RideViewport: ObservableObject {
    @Published var camera: MapCameraPosition = .region(.init(center: RidePlace.olaya.point.coordinate, latitudinalMeters: 8_000, longitudinalMeters: 8_000))
}

@MainActor
final class TripStore: ObservableObject {
    @Published private(set) var draft = TripDraft(destination: nil)
    @Published private(set) var route: RouteSummary?
    @Published private(set) var quotes: [FareQuote] = []
    @Published var selectedFare: FareClass = .comfort
    @Published var payment: PaymentMethod = .cash
    @Published var preferences: Set<RidePreference> = []
    @Published private(set) var ride: Ride?
    @Published private(set) var history: [Ride] = []
    @Published private(set) var routeLoading = false
    @Published private(set) var quoteLoading = false
    @Published private(set) var quoteErrorKey: String?
    @Published private(set) var actionBusy = false
    @Published private(set) var routeUnavailable = false
    @Published var errorKey: String?
    let viewport = RideViewport()
    private(set) var routeLine: MKPolyline?
    @Published private(set) var ready = false
    @Published private(set) var recoveryFailed = false
    @Published private(set) var statusFailed = false
    @Published private(set) var confirmedAt: Date?
    private var polling = false
    var eta: Date? { ride?.estimatedArrival(demo: isDemo, duration: route?.durationSeconds) }
    @Published var satellite = false
    @Published var savedPlaces: [RidePlace] = [.olaya, .kingdom]
    @Published private(set) var recentPlaces: [RidePlace] = []

    let mapService = AppleMapService()
    private let service: any RideService
    private var quoteTask: Task<Void, Never>?
    private var routeTask: Task<Void, Never>?
    private var generation = UUID()
    private var quoteDraft: TripDraft?
    private var pendingRequest: BookingRequest?
    private var started = false
    private let shortcutArchive: ShortcutArchive
    private var shortcutWrite: Task<Void, Never>?
    @Published private(set) var shortcuts = ShortcutBook()
    @Published private(set) var shortcutReadFailed = false

    var isHome: Bool { ride == nil && draft.destination == nil }
    var homeMinutes: Int? {
        guard isDemo, isHome else { return nil }
        return DemoRideService.minimumPickupMinutes
    }

    init(service: any RideService = DemoRideService(), shortcuts: ShortcutArchive = .init(file: nil)) {
        self.service = service
        shortcutArchive = shortcuts
    }
    var isDemo: Bool { service is any DemoRideControlling }
    var selectedQuote: FareQuote? { quotes.first(where: { $0.fare == selectedFare }) }
    var canBook: Bool { ride == nil && !actionBusy && !quoteLoading && draft.isValid && quoteDraft == draft && selectedQuote?.isExpired == false }

    func start() async {
        guard !started else { return }
        started = true
        recoveryFailed = false
        await loadShortcuts()
        do {
            if let restorer = service as? any RestoringRideService,
               let restored = try await restorer.recoverActiveRide(), !restored.phase.isTerminal {
                draft = restored.request.draft
                selectedFare = restored.request.quote.fare
                payment = restored.request.payment
                preferences = restored.request.preferences
                applyRide(restored)
                centerOnDraft()
                requestRoute(for: draft, generation: generation)
            } else {
                refresh()
            }
            ready = true
        } catch {
            // Never overwrite an order when protected data cannot be read yet.
            started = false
            recoveryFailed = true
        }
    }

    func loadShortcuts() async {
        do {
            shortcuts = try await shortcutArchive.load()
            shortcutReadFailed = false
        } catch {
            shortcutReadFailed = true
        }
    }

    func updateShortcut(_ slot: HomeShortcut, place: RidePlace?) {
        guard !shortcutReadFailed else { errorKey = "home.shortcutError"; return }
        guard shortcuts[slot] != place else { return }
        var next = shortcuts
        next[slot] = place
        guard next.isValid else { errorKey = "booking.invalidPoint"; return }
        shortcuts = next
        let previous = shortcutWrite
        shortcutWrite = Task { [weak self, shortcutArchive] in
            await previous?.value
            do { try await shortcutArchive.save(next) }
            catch {
                guard let self, self.shortcuts == next else { return }
                self.errorKey = "home.shortcutError"
                await self.loadShortcuts()
            }
        }
    }

    func validate(_ choice: HomeChoice) -> DraftEditError? {
        guard ready, !actionBusy, isHome else { return .unavailable }
        do { _ = try choice.resolve(in: draft, selected: selectedFare); return nil }
        catch { return (error as? DraftEditError) ?? .unavailable }
    }

    func choose(_ choice: HomeChoice) {
        guard ready, !actionBusy, isHome else { return }
        do {
            let next = try choice.resolve(in: draft, selected: selectedFare)
            selectedFare = next.fare
            draft = next.draft
            remember(choice.place)
            changedDraft()
        } catch { errorKey = ((error as? DraftEditError) ?? .unavailable).titleKey }
    }

    @discardableResult
    func openPlan(draft route: TripDraft, fare: FareClass) -> Bool {
        guard ready, isHome, !actionBusy, route.isValid else { return false }
        selectedFare = fare
        draft = route
        if let destination = route.destination { remember(destination) }
        changedDraft()
        return true
    }

    var observedRideID: UUID? {
        guard !isDemo, let ride, !ride.phase.isTerminal else { return nil }
        return ride.id
    }

    /// Only poll while foregrounded. A stale reply cannot replace a newer
    /// mutation, revive a terminal order or overwrite a different ride.
    func observeStatus(id: UUID) async {
        while !Task.isCancelled, observedRideID == id {
            await refreshStatus()
            do { try await Task.sleep(for: .seconds(statusFailed ? 15 : 8)) }
            catch { return }
        }
    }

    func refreshStatus() async {
        guard let current = ride, !actionBusy, !polling, observedRideID == current.id else { return }
        polling = true
        defer { polling = false }
        do {
            let next = try await service.status(id: current.id)
            guard !Task.isCancelled, !actionBusy, ride == current else { return }
            guard current.accepts(next) else { throw RideError.invalidTransition }
            applyRide(next)
        } catch {
            guard !Task.isCancelled, ride == current, !actionBusy else { return }
            if !statusFailed { statusFailed = true }
        }
    }
    /// One transactional edit path for search results, map pin and route actions.
    @discardableResult
    func applyAddress(_ place: RidePlace, target: AddressTarget) -> DraftEditError? {
        guard place.point.isValid else { return .invalidPoint }
        if target == .saved {
            guard !savedPlaces.contains(where: { $0.point == place.point }) else { return .alreadySaved }
            savedPlaces.append(place)
            return nil
        }
        let edit: DraftAddressEdit
        switch target {
        case .pickup: edit = .pickup
        case .destination: edit = .destination
        case .newStop: edit = .appendStop
        case .stop(let index): edit = .replaceStop(index)
        case .saved: return .alreadySaved
        }
        if let error = commit(edit, place: place) { return error }
        remember(place)
        return nil
    }

    private func remember(_ place: RidePlace) {
        recentPlaces.removeAll { $0.point == place.point }
        recentPlaces.insert(place, at: 0)
        recentPlaces = Array(recentPlaces.prefix(10))
    }

    private func commit(_ edit: DraftAddressEdit, place: RidePlace? = nil) -> DraftEditError? {
        guard ride == nil, !actionBusy else { return .unavailable }
        do {
            let candidate = try draft.editing(edit, place: place)
            if candidate != draft {
                draft = candidate
                changedDraft()
            }
            return nil
        } catch let error as DraftEditError { return error }
        catch { return .unavailable }
    }

    func removeStop(_ index: Int) {
        if let error = commit(.removeStop(index)) { errorKey = error.titleKey }
    }
    func reverseRoute() {
        if let error = commit(.reverse) { errorKey = error.titleKey }
    }
    func clearDestination() {
        guard ride == nil, !actionBusy else { return }
        draft.destination = nil
        draft.stops = []
        changedDraft()
    }
    func repeatTrip(_ previous: Ride) {
        guard ride == nil, !actionBusy, previous.request.draft.isValid else { return }
        draft = previous.request.draft
        selectedFare = previous.request.quote.fare
        changedDraft()
    }
    private func changedDraft() { pendingRequest = nil; errorKey = nil; refresh() }

    func refresh() {
        guard ride == nil, !actionBusy else { return }
        quoteTask?.cancel(); routeTask?.cancel(); generation = UUID()
        let currentGeneration = generation, input = draft
        quotes = []; route = nil; routeLine = nil; quoteDraft = nil; quoteLoading = false; quoteErrorKey = nil; routeLoading = false; routeUnavailable = false
        centerOnDraft()
        guard input.isValid else { if input.destination != nil { errorKey = "error.invalidRoute" }; return }
        requestQuotes(for: input, generation: currentGeneration, retainExisting: false)
        requestRoute(for: input, generation: currentGeneration)
    }
    private func requestRoute(for input: TripDraft, generation currentGeneration: UUID) {
        routeLoading = true
        routeTask = Task { [weak self, mapService] in
            do {
                let summary = try await mapService.route(for: input)
                guard !Task.isCancelled, let self, self.generation == currentGeneration else { return }
                if summary.coordinates.count > 1 {
                    let coordinates = summary.coordinates.map(\.coordinate)
                    self.routeLine = MKPolyline(coordinates: coordinates, count: coordinates.count)
                }
                self.route = summary; self.routeLoading = false
                // An asynchronous route must not steal the camera from a user
                // who started panning after editing the route.
                if !self.viewport.camera.positionedByUser { self.centerOnDraft() }
            } catch {
                guard !Task.isCancelled, let self, self.generation == currentGeneration else { return }
                self.routeLoading = false; self.routeUnavailable = true
            }
        }
    }
    private func requestQuotes(for input: TripDraft, generation currentGeneration: UUID, retainExisting: Bool) {
        quoteTask?.cancel()
        quoteLoading = true
        quoteErrorKey = nil
        if !retainExisting { quotes = []; quoteDraft = nil }
        quoteTask = Task { [weak self, service] in
            do {
                let result = try await service.quotes(for: input)
                guard !Task.isCancelled, let self, self.generation == currentGeneration else { return }
                self.quotes = result
                self.quoteDraft = input
                self.quoteLoading = false
                if !result.contains(where: { $0.fare == self.selectedFare }), let first = result.first {
                    self.selectedFare = first.fare
                }
            } catch {
                guard !Task.isCancelled, let self, self.generation == currentGeneration else { return }
                self.quotes = []
                self.quoteDraft = nil
                self.quoteLoading = false
                self.quoteErrorKey = Self.key(for: error)
            }
        }
    }

    func retryQuotes() {
        guard ride == nil, !actionBusy, !quoteLoading, draft.isValid else { return }
        requestQuotes(for: draft, generation: generation, retainExisting: !quotes.isEmpty && quoteDraft == draft)
    }

    func refreshIfExpired() {
        guard ride == nil, !actionBusy, !quoteLoading, draft.isValid, selectedQuote?.isExpired == true else { return }
        // Expired prices are disabled while refreshed, but the map, route and
        // horizontal vehicle carousel retain their existing identity.
        requestQuotes(for: draft, generation: generation, retainExisting: true)
    }
    func centerOnDraft() {
        var points = (route?.coordinates ?? draft.places.map(\.point)).filter(\.isValid)
        if let vehicle = ride?.telemetry?.freshPoint(at: Date()) { points.append(vehicle) }
        guard let first = points.first else { return }
        var lowLat = first.latitude, highLat = first.latitude, lowLon = first.longitude, highLon = first.longitude
        for p in points { lowLat = min(lowLat, p.latitude); highLat = max(highLat, p.latitude); lowLon = min(lowLon, p.longitude); highLon = max(highLon, p.longitude) }
        let region = MKCoordinateRegion(center: .init(latitude: (lowLat + highLat) / 2, longitude: (lowLon + highLon) / 2), span: .init(latitudeDelta: max(0.018, (highLat-lowLat)*1.7), longitudeDelta: max(0.018, (highLon-lowLon)*1.7)))
        viewport.camera = .region(region)
    }
    func focusOnLocation(_ location: CLLocation) {
        guard CLLocationCoordinate2DIsValid(location.coordinate) else { return }
        viewport.camera = .region(.init(center: location.coordinate, latitudinalMeters: 2200, longitudinalMeters: 2200))
    }
    func makeReview() -> BookingReview? {
        guard canBook, let quote = selectedQuote else { refreshIfExpired(); return nil }
        return BookingReview(draft: draft, quote: quote, payment: payment, preferences: preferences, route: route)
    }

    func reviewStatus(_ review: BookingReview, now: Date = Date()) -> BookingReviewStatus {
        BookingReviewStatus.validate(review: review, draft: draft, quote: selectedQuote,
            quoteDraft: quoteDraft, payment: payment, preferences: preferences, rideExists: ride != nil,
            busy: actionBusy, refreshing: quoteLoading, now: now)
    }

    /// Only the explicitly reviewed immutable payload can create an order.
    /// Retrying an identical failed submission reuses the request identifier.
    @discardableResult
    func confirmBooking(_ review: BookingReview) async -> BookingSubmissionResult {
        guard reviewStatus(review) == .ready else {
            refreshIfExpired()
            return .recheck
        }
        actionBusy = true
        defer { actionBusy = false }
        let request: BookingRequest
        if let previous = pendingRequest, previous.draft == review.draft, previous.quote == review.quote,
           previous.payment == review.payment, previous.preferences == review.preferences {
            request = previous
        } else {
            request = review.request(idempotencyKey: UUID())
            pendingRequest = request
        }
        do {
            let booked = try await service.book(request)
            guard booked.request == request else { throw RideError.conflict }
            applyRide(booked)
            pendingRequest = nil
            return .booked
        } catch {
            return .failed(Self.key(for: error))
        }
    }
    func advanceDemo(from expected: RidePhase) async {
        guard let id = ride?.id, ride?.phase == expected, !expected.isTerminal, !actionBusy, let demo = service as? any DemoRideControlling else { return }
        actionBusy = true; defer { actionBusy = false }
        do { applyRide(try await demo.advance(id: id)) } catch { errorKey = Self.key(for: error) }
    }
    func cancel() async {
        guard let id = ride?.id, ride?.phase.canCancel == true, !actionBusy else { return }
        actionBusy = true; defer { actionBusy = false }
        do { applyRide(try await service.cancel(id: id)) } catch { errorKey = Self.key(for: error) }
    }
    func rate(_ stars: Int) async {
        guard let id = ride?.id, ride?.phase == .completed, (1...5).contains(stars), !actionBusy else { return }
        actionBusy = true; defer { actionBusy = false }
        do { applyRide(try await service.rate(id: id, stars: stars)) } catch { errorKey = Self.key(for: error) }
    }
    func closeTrip() {
        guard ride?.phase.isTerminal == true, !actionBusy else { return }
        ride = nil
        pendingRequest = nil
        confirmedAt = nil
        statusFailed = false
        draft.destination = nil
        draft.stops = []
        refresh()
    }
    private func applyRide(_ value: Ride) {
        if let current = ride, !current.accepts(value) { return }
        if statusFailed { statusFailed = false }
        let now = Date()
        if ride != value || now.timeIntervalSince(confirmedAt ?? .distantPast) > 60 {
            confirmedAt = now
        }
        guard ride != value else { return }
        ride = value
        if value.phase.isTerminal {
            if let index = history.firstIndex(where: { $0.id == value.id }) { history[index] = value } else { history.insert(value, at: 0) }
        }
    }
    static func key(for error: Error) -> String { (error as? RideError)?.errorDescription ?? "error.serviceUnavailable" }
}


#if DEBUG
extension TripStore {
    /// Exercise the same service, state transitions and buttons in Xcode Canvas.
    /// The preview actor never writes the passenger's on-device session.
    func prepareActivePreview(_ phase: RidePhase) async {
        guard ride == nil, let demo = service as? any DemoRideControlling else { return }
        do {
            let offers = try await demo.quotes(for: draft)
            guard let quote = offers.first(where: { $0.fare == selectedFare }) else { return }
            let request = BookingRequest(idempotencyKey: UUID(), draft: draft, quote: quote,
                                         payment: payment, preferences: preferences)
            var current = try await demo.book(request)
            if phase == .cancelled {
                current = try await demo.cancel(id: current.id)
            } else {
                while current.phase != phase, current.phase.demoNext != nil {
                    current = try await demo.advance(id: current.id)
                }
            }
            applyRide(current)
        } catch { errorKey = Self.key(for: error) }
    }

    /// Deterministic UI fixture for the previews only, without location or network.
    static func bookingPreview() -> TripStore {
        let store = TripStore()
        let expiry = Date().addingTimeInterval(300)
        store.draft = TripDraft(destination: .kingdom)
        store.quotes = DemoRideService.sampleQuotes(for: store.draft, expiresAt: expiry)
        store.quoteDraft = store.draft
        store.route = RouteSummary(coordinates: [], distanceMeters: 3800, durationSeconds: 700)
        store.preferences = [.quiet]
        return store
    }
}
#endif
