import CoreLocation
import SwiftUI
import MapKit
import Combine

/// Map gestures only invalidate the native map, never the booking sheet.
@MainActor
final class RideViewport: ObservableObject {
    @Published var nativeCamera = SpectorMapCamera(center: RidePlace.olaya.point, zoom: 12, revision: UUID())
    @Published var nativeMoved = false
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
    @Published private(set) var recovering = false
    @Published private(set) var cancellationIssueKey: String?
    @Published private(set) var statusFailed = false
    @Published private(set) var confirmedAt: Date?
    private var polling = false
    func statusFreshness(at now: Date = Date()) -> RideStatusFreshness {
        RideStatusFreshness.resolve(connected: isConnected, confirmedAt: confirmedAt, failed: statusFailed || hasExpiredPairing || connectionChangePending, now: now)
    }
    var eta: Date? {
        if isConnected, (statusFreshness() == .stale || ride?.telemetry?.freshPoint(at: Date()) == nil) { return nil }
        return ride?.estimatedArrival(demo: isDemo, duration: route?.durationSeconds)
    }
    @Published var satellite = false
    @Published private(set) var savedPlaces: [RidePlace] = []
    @Published private(set) var localDataReadFailed = false
    @Published private(set) var localDataWriteFailed = false
    private var localDataLoaded = false
    private let localArchive: PassengerLocalArchive
    private var pendingTerminalAcknowledgement: Ride?
    var canEditLocalData: Bool { localDataLoaded && !localDataReadFailed && !connectionChangePending }
    var canEditTripOptions: Bool { ready && !hasExpiredPairing && !recoveryFailed && !recovering && !connectionChangePending && ride == nil && !actionBusy }

    func retryLocalData() {
        guard !connectionChangePending else { return }
        if localDataReadFailed || !localDataLoaded { loadLocalData() }
        else if localDataWriteFailed { _ = persistLocalData(saved: savedPlaces, history: history) }
    }

    private func loadLocalData() {
        guard !localDataLoaded || localDataReadFailed else { return }
        do {
            let value = try localArchive.load(connected: isConnected)
            savedPlaces = value.savedPlaces
            let merged = PassengerLocalData.merge(value.history, history, connected: isConnected)
            history = merged
            localDataLoaded = true
            localDataReadFailed = false
            if merged != value.history { _ = persistLocalData(saved: savedPlaces, history: merged) }
            else if pendingTerminalAcknowledgement != nil {
                acknowledgeStoredTerminal()
            }
        } catch { localDataReadFailed = true }
    }

    @discardableResult
    private func persistLocalData(saved: [RidePlace], history records: [Ride]) -> Bool {
        guard canEditLocalData else { return false }
        do {
            try localArchive.save(.init(savedPlaces: saved, history: records), connected: isConnected)
            localDataWriteFailed = false
            if pendingTerminalAcknowledgement != nil { acknowledgeStoredTerminal() }
            return true
        } catch {
            localDataWriteFailed = true
            return false
        }
    }

    @discardableResult
    func removeSavedPlace(_ id: UUID) -> Bool {
        let next = savedPlaces.filter { $0.id != id }
        guard next != savedPlaces, persistLocalData(saved: next, history: history) else { return false }
        savedPlaces = next
        return true
    }

    @discardableResult
    func clearLocalHistory() -> Bool {
        guard persistLocalData(saved: savedPlaces, history: []) else { return false }
        history = []
        // An explicit clear is also a durable disposition of the local record.
        acknowledgeStoredTerminal()
        return true
    }

    private func acknowledgeStoredTerminal() {
        guard let pending = pendingTerminalAcknowledgement, let mobile = service as? MobileRideService else { return }
        pendingTerminalAcknowledgement = nil
        Task { try? await mobile.acknowledgeTerminal(id: pending.id, bookingID: pending.request.idempotencyKey) }
    }
    @Published private(set) var recentPlaces: [RidePlace] = []

    let mapService: any PassengerMapService
    let connection: PassengerConnection?
    @Published private(set) var pickupConfirmed = true
    @Published private(set) var connectionChangePending = false
    @Published private(set) var pairingExpired = false
    var hasExpiredPairing: Bool { pairingExpired || (connection.map { $0.expires <= Date() } ?? false) }

    func checkPairingExpiry() {
        guard hasExpiredPairing, !pairingExpired else { return }
        pairingExpired = true
        quoteTask?.cancel(); routeTask?.cancel()
        generation = UUID()
        quoteLoading = false; routeLoading = false
        if ride?.phase.isTerminal != true { statusFailed = true }
    }

    func monitorPairingExpiry() async {
        guard let connection else { return }
        while !Task.isCancelled && !pairingExpired {
            checkPairingExpiry()
            if pairingExpired { break }
            let delay = min(3600, max(0.1, connection.expires.timeIntervalSinceNow))
            do { try await Task.sleep(for: .seconds(delay)) } catch { break }
        }
    }
    func markConnectionChanged() {
        connectionChangePending = true
        quoteTask?.cancel(); routeTask?.cancel()
        ready = false
    }
    var isConnected: Bool { connection != nil }
    var isSandbox: Bool { true }
    var supportedFares: [FareClass] { connection?.fares ?? FareClass.allCases }
    var mayChangeConnection: Bool { !hasExpiredPairing && !connectionChangePending && ready && ride == nil && !actionBusy && pendingRequest == nil }
    var permitsDraft: Bool { !isConnected || (pickupConfirmed && draft.stops.isEmpty) }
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

    init(service: any RideService = DemoRideService(), shortcuts: ShortcutArchive = .init(file: nil),
         connection: PassengerConnection? = nil, localArchive: PassengerLocalArchive = .init(file: nil)) {
        self.connection = connection
        self.localArchive = localArchive
        shortcutArchive = shortcuts
        if let connection {
            self.service = MobileRideService(connection: connection)
            mapService = MobileMapService(connection: connection)
            let center = connection.release.center
            draft = TripDraft(pickup: RidePlace(name: String(format: "%.5f, %.5f", center.latitude, center.longitude), point: center), destination: nil)
            pickupConfirmed = false
            selectedFare = connection.fares.first ?? .standard
            savedPlaces = []
            viewport.nativeCamera = .init(center: center, zoom: connection.release.displayZoom(12), revision: UUID())
        } else {
            self.service = service
            mapService = AppleMapService()
        }
    }
    var isDemo: Bool { service is any DemoRideControlling }
    var selectedQuote: FareQuote? { quotes.first(where: { $0.fare == selectedFare }) }
    var displayRouteMetrics: RouteSummary? { selectedQuote?.quotedRouteMetrics ?? route }
    var canBook: Bool { !hasExpiredPairing && !connectionChangePending && !recoveryFailed && !recovering && (!isConnected || ready) && permitsDraft && (!isConnected || (route != nil && payment == .cash && preferences.isEmpty)) && ride == nil && !actionBusy && !quoteLoading && draft.isValid && quoteDraft == draft && selectedQuote?.isExpired == false }

    var checkoutAction: CheckoutAction {
        CheckoutAction.resolve(hasDestination: draft.destination != nil, pickupConfirmed: pickupConfirmed,
            connected: isConnected, busy: actionBusy, quoteLoading: quoteLoading,
            routeLoading: routeLoading, routeUnavailable: routeUnavailable,
            recoveryRequired: recoveryFailed, recovering: recovering,
            ready: ready && !connectionChangePending, canBook: canBook, validDraft: draft.isValid)
    }

    func start() async {
        guard !started, !recovering, !connectionChangePending else { return }
        if hasExpiredPairing {
            checkPairingExpiry()
            recoveryFailed = true
            ready = false
            loadLocalData()
            return
        }
        started = true
        recovering = true
        defer { recovering = false }
        recoveryFailed = false
        loadLocalData()
        await loadShortcuts()
        do {
            if let restorer = service as? any RestoringRideService,
               let restored = try await restorer.recoverActiveRide() {
                if restored.phase.isTerminal {
                    recordTerminal(restored)
                    pendingRequest = nil
                    refresh()
                } else {
                    resetDraftEstimates()
                    draft = restored.request.draft
                    pickupConfirmed = true
                    selectedFare = restored.request.quote.fare
                    payment = restored.request.payment
                    preferences = restored.request.preferences
                    applyRide(restored)
                    centerOnDraft()
                    requestRoute(for: draft, generation: generation)
                }
            } else {
                if isConnected { pendingRequest = nil }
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
        guard ready, !hasExpiredPairing, !connectionChangePending, !recoveryFailed, !recovering, !actionBusy, isHome, connection?.release.contains(choice.place.point) != false else { return .unavailable }
        if let fare = choice.category?.fare, !supportedFares.contains(fare) { return .unavailable }
        do { _ = try choice.resolve(in: draft, selected: selectedFare); return nil }
        catch { return (error as? DraftEditError) ?? .unavailable }
    }

    func choose(_ choice: HomeChoice) {
        guard validate(choice) == nil else { errorKey = "booking.editUnavailable"; return }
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
        guard ready, !isConnected, !connectionChangePending, !recoveryFailed, !recovering, isHome, !actionBusy, route.isValid, supportedFares.contains(fare) else { return false }
        selectedFare = fare
        draft = route
        pickupConfirmed = true
        if let destination = route.destination { remember(destination) }
        changedDraft()
        return true
    }

    var observedRideID: UUID? {
        guard !hasExpiredPairing, !connectionChangePending, !isDemo, let ride, !ride.phase.isTerminal else { return nil }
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
        guard !hasExpiredPairing, !connectionChangePending, let current = ride, !actionBusy, !polling, observedRideID == current.id else { return }
        polling = true
        defer { polling = false }
        do {
            let next = try await service.status(id: current.id)
            guard !Task.isCancelled, !hasExpiredPairing, !connectionChangePending, !actionBusy, ride == current else { return }
            guard current.accepts(next) else { throw RideError.invalidTransition }
            applyRide(next)
            cancellationIssueKey = nil
        } catch {
            guard !Task.isCancelled, ride == current, !actionBusy else { return }
            if !statusFailed { statusFailed = true }
        }
    }
    /// One transactional edit path for search results, map pin and route actions.
    @discardableResult
    func applyAddress(_ place: RidePlace, target: AddressTarget) -> DraftEditError? {
        guard PassengerLocalData.validPlace(place), connection?.release.contains(place.point) != false else { return .invalidPoint }
        if isConnected, target == .newStop { return .unavailable }
        if target == .saved {
            guard PassengerLocalData.validPlace(place) else { return .invalidPoint }
            guard !savedPlaces.contains(where: { $0.point == place.point || $0.id == place.id }) else { return .alreadySaved }
            guard canEditLocalData, savedPlaces.count < PassengerLocalData.placeLimit else { return .unavailable }
            let next = savedPlaces + [place]
            guard persistLocalData(saved: next, history: history) else { return .unavailable }
            savedPlaces = next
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
        if target == .pickup && isConnected {
            guard !hasExpiredPairing, !connectionChangePending, !recoveryFailed, !recovering, ride == nil, !actionBusy else { return .unavailable }
            let previous = pickupConfirmed; let previousDraft = draft; pickupConfirmed = true
            if let error = commit(edit, place: place) { pickupConfirmed = previous; return error }
            if !previous && draft == previousDraft { refresh() }
        } else if let error = commit(edit, place: place) { return error }
        remember(place)
        return nil
    }

    private func remember(_ place: RidePlace) {
        recentPlaces.removeAll { $0.point == place.point }
        recentPlaces.insert(place, at: 0)
        recentPlaces = Array(recentPlaces.prefix(10))
    }

    private func commit(_ edit: DraftAddressEdit, place: RidePlace? = nil) -> DraftEditError? {
        guard !hasExpiredPairing, !connectionChangePending, !recoveryFailed, !recovering, ride == nil, !actionBusy else { return .unavailable }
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
        guard permitsDraft else { errorKey = "backend.pickupRequired"; return }
        if let error = commit(.reverse) { errorKey = error.titleKey }
    }
    func clearDestination() {
        guard !hasExpiredPairing, !connectionChangePending, !recoveryFailed, !recovering, ride == nil, !actionBusy else { return }
        draft.destination = nil
        draft.stops = []
        changedDraft()
    }
    func canRepeat(_ previous: Ride) -> Bool {
        guard canEditTripOptions, previous.phase.isTerminal,
              history.contains(where: { $0.id == previous.id }),
              previous.request.draft.isValid, supportedFares.contains(previous.request.quote.fare) else { return false }
        if let connection {
            return previous.serverRevision != nil && previous.request.draft.stops.isEmpty
                && previous.request.draft.places.allSatisfy { connection.release.contains($0.point) }
        }
        return previous.serverRevision == nil
    }

    @discardableResult
    func repeatTrip(_ previous: Ride) -> Bool {
        guard canRepeat(previous) else { return false }
        draft = previous.request.draft
        // A historic pickup must be explicitly confirmed again in paired mode.
        pickupConfirmed = !isConnected
        selectedFare = previous.request.quote.fare
        changedDraft()
        return true
    }
    private func changedDraft() { pendingRequest = nil; errorKey = nil; refresh() }

    private func resetDraftEstimates() {
        quoteTask?.cancel(); routeTask?.cancel(); generation = UUID()
        quotes = []; route = nil; routeLine = nil; quoteDraft = nil; quoteLoading = false
        quoteErrorKey = nil; routeLoading = false; routeUnavailable = false
    }

    func refresh() {
        guard !hasExpiredPairing, !connectionChangePending, !recoveryFailed, ride == nil, !actionBusy else { return }
        resetDraftEstimates()
        let currentGeneration = generation, input = draft
        centerOnDraft()
        guard permitsDraft else { if input.destination != nil { quoteErrorKey = "backend.pickupRequired" }; return }
        guard input.isValid else { if input.destination != nil { errorKey = "error.invalidRoute" }; return }
        requestQuotes(for: input, generation: currentGeneration, retainExisting: false)
        requestRoute(for: input, generation: currentGeneration)
    }
    private func requestRoute(for input: TripDraft, generation currentGeneration: UUID) {
        routeLoading = true
        routeTask = Task { [weak self, mapService] in
            do {
                let summary = try await mapService.route(for: input)
                guard !Task.isCancelled, let self, self.generation == currentGeneration,
                      !self.hasExpiredPairing, !self.connectionChangePending else { return }
                if !self.isConnected && summary.coordinates.count > 1 {
                    let coordinates = summary.coordinates.map(\.coordinate)
                    self.routeLine = MKPolyline(coordinates: coordinates, count: coordinates.count)
                }
                self.route = summary; self.routeLoading = false
                // An asynchronous route must not steal the camera from a user
                // who started panning after editing the route.
                if (self.isConnected ? !self.viewport.nativeMoved : !self.viewport.camera.positionedByUser) { self.centerOnDraft() }
            } catch {
                guard !Task.isCancelled, let self, self.generation == currentGeneration,
                      !self.hasExpiredPairing, !self.connectionChangePending else { return }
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
                guard !Task.isCancelled, let self, self.generation == currentGeneration,
                      !self.hasExpiredPairing, !self.connectionChangePending else { return }
                self.quotes = result
                self.quoteDraft = input
                self.quoteLoading = false
                if !result.contains(where: { $0.fare == self.selectedFare }), let first = result.first {
                    self.selectedFare = first.fare
                }
            } catch {
                guard !Task.isCancelled, let self, self.generation == currentGeneration,
                      !self.hasExpiredPairing, !self.connectionChangePending else { return }
                self.quotes = []
                self.quoteDraft = nil
                self.quoteLoading = false
                self.quoteErrorKey = Self.key(for: error)
            }
        }
    }

    func retryQuotes() {
        guard !hasExpiredPairing, !connectionChangePending, !recoveryFailed, !recovering, ride == nil, !actionBusy, !quoteLoading, draft.isValid, permitsDraft, (!isConnected || ready) else { return }
        requestQuotes(for: draft, generation: generation, retainExisting: !quotes.isEmpty && quoteDraft == draft)
    }

    func refreshIfExpired() {
        guard !hasExpiredPairing, !connectionChangePending, !recoveryFailed, !recovering, (!isConnected || ready), ride == nil, !actionBusy, !quoteLoading, draft.isValid, permitsDraft, selectedQuote?.isExpired == true else { return }
        // Expired prices are disabled while refreshed, but the map, route and
        // horizontal vehicle carousel retain their existing identity.
        requestQuotes(for: draft, generation: generation, retainExisting: true)
    }
    func centerOnDraft() {
        var points = (route?.coordinates ?? draft.places.map(\.point)).filter(\.isValid)
        if statusFreshness().permitsRemoteAction, ride?.phase.isTerminal != true,
           let vehicle = ride?.telemetry?.freshPoint(at: Date()) { points.append(vehicle) }
        guard let first = points.first else { return }
        var lowLat = first.latitude, highLat = first.latitude, lowLon = first.longitude, highLon = first.longitude
        for p in points { lowLat = min(lowLat, p.latitude); highLat = max(highLat, p.latitude); lowLon = min(lowLon, p.longitude); highLon = max(highLon, p.longitude) }
        let region = MKCoordinateRegion(center: .init(latitude: (lowLat + highLat) / 2, longitude: (lowLon + highLon) / 2), span: .init(latitudeDelta: max(0.018, (highLat-lowLat)*1.7), longitudeDelta: max(0.018, (highLon-lowLon)*1.7)))
        if let connection {
            let span = max(region.span.longitudeDelta, region.span.latitudeDelta)
            let zoom = connection.release.displayZoom(min(16, max(4, log2(180 / span))))
            viewport.nativeCamera = .init(center: GeoPoint(region.center), zoom: zoom, revision: UUID())
            viewport.nativeMoved = false
        } else { viewport.camera = .region(region) }
    }
    func focusOnLocation(_ location: CLLocation) {
        guard CLLocationCoordinate2DIsValid(location.coordinate) else { return }
        if let connection {
            let point = GeoPoint(location.coordinate)
            guard connection.release.contains(point) else { errorKey = "map.outsideCoverage"; return }
            viewport.nativeCamera = .init(center: point, zoom: connection.release.displayZoom(14), revision: UUID())
            viewport.nativeMoved = false
        } else { viewport.camera = .region(.init(center: location.coordinate, latitudinalMeters: 2200, longitudinalMeters: 2200)) }
    }
    func makeReview() -> BookingReview? {
        guard canBook, let quote = selectedQuote else { refreshIfExpired(); return nil }
        return BookingReview(draft: draft, quote: quote, payment: payment, preferences: preferences, route: quote.quotedRouteMetrics ?? route)
    }

    func reviewStatus(_ review: BookingReview, now: Date = Date()) -> BookingReviewStatus {
        if ride != nil { return .alreadyBooked }
        if actionBusy || recovering { return .submitting }
        if hasExpiredPairing { return .connectionExpired }
        if recoveryFailed || connectionChangePending { return .missingQuote }
        if isConnected && (!ready || !permitsDraft || route == nil || payment != .cash || !preferences.isEmpty) { return .missingQuote }
        return BookingReviewStatus.validate(review: review, draft: draft, quote: selectedQuote,
            quoteDraft: quoteDraft, payment: payment, preferences: preferences, rideExists: ride != nil,
            busy: actionBusy, refreshing: quoteLoading, now: now)
    }

    /// Only the explicitly reviewed immutable payload can create an order.
    /// Retrying an identical failed submission reuses the request identifier.
    @discardableResult
    func confirmBooking(_ review: BookingReview) async -> BookingSubmissionResult {
        guard reviewStatus(review) == .ready, canBook else {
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
            guard booked.request == request, ride == nil else { throw RideError.conflict }
            applyRide(booked)
            pendingRequest = nil
            return .booked
        } catch {
            if isConnected {
                // The server may have durably committed even when the reply was lost.
                // Reconcile the active booking before allowing another draft.
                started = false; ready = false; recoveryFailed = true
            }
            return .failed(Self.key(for: error))
        }
    }
    func advanceDemo(from expected: RidePhase) async {
        guard let id = ride?.id, ride?.phase == expected, !expected.isTerminal, !actionBusy, let demo = service as? any DemoRideControlling else { return }
        actionBusy = true; defer { actionBusy = false }
        do { applyRide(try await demo.advance(id: id)) } catch { errorKey = Self.key(for: error) }
    }
    var canSimulateDriver: Bool {
        guard connection?.driverSimulationEnabled == true, let ride, ride.serverRevision != nil else { return false }
        return !ride.phase.isTerminal && ride.phase != .searching && statusFreshness().permitsRemoteAction && !connectionChangePending
    }
    func simulateDriverStep() async {
        guard canSimulateDriver, let ride, let revision = ride.serverRevision,
              !actionBusy, let mobile = service as? MobileRideService else { return }
        actionBusy = true
        defer { actionBusy = false }
        do { applyRide(try await mobile.advance(id: ride.id, expectedRevision: revision)) }
        catch { statusFailed = true; errorKey = Self.key(for: error) }
    }
    func canCancel(_ intent: RideCancellationIntent, at now: Date = Date()) -> Bool {
        !connectionChangePending && intent.permits(ride, freshness: statusFreshness(at: now), busy: actionBusy)
    }

    @discardableResult
    func cancel(_ intent: RideCancellationIntent) async -> RideCancellationResult {
        guard canCancel(intent), let current = ride else { return .unavailable }
        actionBusy = true
        cancellationIssueKey = nil
        defer { actionBusy = false }
        do {
            let result = try await service.cancel(id: intent.id)
            guard ride == current, current.accepts(result) else { throw RideError.invalidTransition }
            applyRide(result)
            guard result.phase == .cancelled else {
                cancellationIssueKey = "active.cancelUnavailable"
                return .unavailable
            }
            return .cancelled
        } catch {
            // A lost response may still mean the server cancelled the trip.
            // Keep the last confirmed state and suppress a repeat mutation until
            // an authoritative GET has returned; never mark cancelled optimistically.
            if isConnected {
                statusFailed = true
                cancellationIssueKey = "active.cancelUnconfirmed"
                return .reconcile
            }
            cancellationIssueKey = Self.key(for: error)
            return .unavailable
        }
    }
    func rate(_ stars: Int) async {
        guard isDemo, let id = ride?.id, ride?.phase == .completed, (1...5).contains(stars), !actionBusy else { return }
        actionBusy = true; defer { actionBusy = false }
        do { applyRide(try await service.rate(id: id, stars: stars)) } catch { errorKey = Self.key(for: error) }
    }
    func closeTrip() {
        guard ride?.phase.isTerminal == true, !actionBusy else { return }
        ride = nil
        pendingRequest = nil
        confirmedAt = nil
        statusFailed = false
        cancellationIssueKey = nil
        draft.destination = nil
        draft.stops = []
        refresh()
    }
    private func applyRide(_ value: Ride) {
        if let current = ride, !current.accepts(value) { return }
        let previouslyFailed = statusFailed
        if statusFailed { statusFailed = false }
        let now = Date()
        if ride != value || previouslyFailed || (confirmedAt.map { $0 > now } ?? false) || now.timeIntervalSince(confirmedAt ?? .distantPast) > 60 {
            confirmedAt = now
        }
        guard ride != value else { return }
        ride = value
        if value.phase.isTerminal {
            cancellationIssueKey = nil
            recordTerminal(value)
        }
    }

    private func recordTerminal(_ value: Ride) {
        history = PassengerLocalData.merge(history, [value], connected: isConnected)
        if isConnected, PassengerLocalData.historyRecord(value, connected: true) != nil { pendingTerminalAcknowledgement = value }
        // Retain the verified result in memory if protected storage is
        // temporarily unavailable. Never overwrite unread history.
        if canEditLocalData { _ = persistLocalData(saved: savedPlaces, history: history) }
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
