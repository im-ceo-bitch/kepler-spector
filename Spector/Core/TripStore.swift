import CoreLocation
import SwiftUI
import Combine

/// Map gestures only invalidate the native map, never the booking sheet.
@MainActor
final class RideViewport: ObservableObject {
    @Published var nativeCamera = SpectorMapCamera(center: RidePlace.olaya.point, zoom: 12, revision: UUID())
    @Published var nativeMoved = false
}

@MainActor
final class TripStore: ObservableObject {
    @Published private(set) var draft = TripDraft(destination: nil)
    // Connected checkout publishes the shape and all prices in one change.
    // Demo routes and already booked trips have an independent lifecycle.
    @Published private var estimate: JourneyEstimate?
    @Published private var standaloneRoute: RouteSummary?
    @Published private(set) var selectedFare: FareClass = .comfort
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
    @Published private(set) var ready = false
    @Published private(set) var recoveryFailed = false
    @Published private(set) var recovering = false
    @Published private(set) var cancellationIssueKey: String?
    @Published private(set) var statusFailed = false
    @Published private(set) var confirmedAt: Date?
    private(set) var activityVerifiedAt: Date?
    @Published private(set) var networkAvailable = true
    @Published private(set) var unconfirmedBooking = false
    @Published private var foreground = true
    @Published private var observationEpoch = UUID()
    private var recoveryToken: UUID?
    private var statusToken: UUID?
    private var etaEpoch = UUID()
    private var etaObserver: UUID?
    private var vehicleEpoch = UUID()
    private var pickupCameraRideID: UUID?
    private var statusFailures = 0
    private var recoveryFailures = 0

    private var canRead: Bool {
        foreground && networkAvailable && !hasExpiredPairing && !connectionChangePending
    }

    /// An offline passenger may still see the confirmed stops. Live vehicle
    /// data additionally requires a current status read and connectivity.
    var passengerMapReady: Bool {
        isConnected && ready && foreground && !recoveryFailed && !hasExpiredPairing && !connectionChangePending
    }

    var recoveryWatch: UUID? {
        guard isConnected, !ready, ride == nil, canRead, !actionBusy else { return nil }
        return observationEpoch
    }

    var statusWatch: UUID? {
        guard ready, canRead, observedRideID != nil, !actionBusy else { return nil }
        return observationEpoch
    }

    private func invalidateReads(keepActivity: Bool = false) {
        observationEpoch = UUID()
        vehicleEpoch = UUID()
        statusToken = nil
        etaObserver = nil
        etaEpoch = UUID()
        activeLeg = nil
        // In the background ActivityKit keeps the last verified clock until
        // its original deadline. No polling, GPS or extension of that date.
        if !keepActivity { arrivals.observe(nil, at: Date()) }
        if recoveryToken != nil {
            recoveryToken = nil
            started = false
            recovering = false
        }
    }

    func setNetworkAvailable(_ available: Bool) {
        guard isConnected, networkAvailable != available else { return }
        networkAvailable = available
        invalidateReads()
        if ride?.phase.isTerminal == false { statusFailed = true }
        if !ready && !available { recoveryFailed = true }
        if available {
            statusFailures = 0
            recoveryFailures = 0
            if foreground, ready, ride == nil, !actionBusy {
                if quoteErrorKey == "sync.offline" { refresh() }
                else { refreshIfExpired() }
            }
        }
    }

    func setForeground(_ active: Bool) {
        guard isConnected, foreground != active else { return }
        foreground = active
        invalidateReads(keepActivity: !active)
        if active {
            checkPairingExpiry()
            statusFailures = 0
            recoveryFailures = 0
            if ride?.phase.isTerminal == false { statusFailed = true }
        }
    }

    func statusFreshness(at now: Date = Date()) -> RideStatusFreshness {
        RideStatusFreshness.resolve(connected: isConnected, confirmedAt: confirmedAt, failed: statusFailed || !networkAvailable || hasExpiredPairing || connectionChangePending, now: now)
    }
    @Published private(set) var decision: PassengerETA?
    @Published private(set) var activeLeg: PassengerLeg?
    @Published private var arrivals = PassengerArrivalMonitor()

    private func updateArrival(at now: Date) {
        guard let connection, let ride, canRead, statusFreshness(at: now) == .current else {
            arrivals.observe(nil, at: now)
            return
        }
        let candidate = PassengerArrival(ride: ride, leg: activeLeg, decision: decision,
                                         at: now, contains: connection.release.contains)
        var result = arrivals
        result.observe(candidate, at: now)
        if arrivals != result { arrivals = result }
    }

    var passengerArrival: PassengerArrival? {
        let now = Date()
        guard let ride, statusFreshness(at: now) == .current else { return nil }
        return arrivals.current(for: ride, at: now)
    }

    /// The pickup line and the A–B line have different origins and purposes.
    /// A lost or expired frame removes the line as well as the marker.
    var visibleRoute: [GeoPoint] {
        if isConnected {
            guard passengerMapReady, ride?.phase.isTerminal != true else { return [] }
            // Offline quote renewal is suspended. Preserve the stops, but
            // never leave a pre-booking line on screen past its offer.
            if ride == nil && !networkAvailable { return [] }
        }
        guard let ride, isConnected else { return route?.coordinates ?? [] }
        if ride.phase == .searching { return route?.coordinates ?? [] }
        if ride.request.quote.planID == nil {
            // The legacy preview is A–B only. It never describes the car's approach.
            return ride.phase == .inProgress && statusFreshness() == .current ? (route?.coordinates ?? []) : []
        }
        // A short check of an abrupt time change must not flicker the
        // validated road line. Its own authorization still expires exactly.
        let now = Date()
        guard let activeLeg, activeLeg.matches(ride), activeLeg.frame.arrival(at: now) != nil,
              visibleVehicle(at: now) != nil else { return [] }
        return activeLeg.geometry.map(\.point)
    }

    var mobileService: MobileRideService? {
        guard ready, !hasExpiredPairing, !connectionChangePending, !recoveryFailed else { return nil }
        return service as? MobileRideService
    }

    // A slow ETA request must never delay polling, cancellation or recovery.
    func observeETA(id: UUID) async {
        guard let mobileService else { return }
        let epoch = observationEpoch
        // A full-screen cover can cancel the underlying view's task. Both
        // views can subscribe, but only one ever owns the HTTP polling loop.
        while etaObserver != nil {
            guard !Task.isCancelled, statusWatch == epoch, observedRideID == id else { return }
            do { try await Task.sleep(for: .seconds(2)) } catch { return }
        }
        guard !Task.isCancelled, statusWatch == epoch, observedRideID == id else { return }
        let owner = UUID()
        etaObserver = owner
        defer { if etaObserver == owner { etaObserver = nil } }

        var misses = 0
        while !Task.isCancelled, epoch == observationEpoch, canRead, observedRideID == id, let current = ride {
            if current.request.quote.planID != nil {
                if statusFreshness() == .current, !actionBusy,
                   current.phase == .assigned || current.phase == .inProgress {
                    let token = etaEpoch
                    let result = try? await mobileService.leg(for: current, previous: activeLeg)
                    guard !Task.isCancelled, epoch == observationEpoch, canRead, observedRideID == id else { return }
                    if token == etaEpoch, let latest = ride, statusFreshness() == .current, !actionBusy {
                        if let result, result.matches(latest) {
                            misses = 0
                            if result != activeLeg {
                                activeLeg = result
                                framePickupIfNeeded()
                            }
                        } else {
                            misses = min(3, misses + 1)
                            activeLeg = nil
                            vehicleEpoch = UUID()
                        }
                        updateArrival(at: Date())
                    }
                }
                do { try await Task.sleep(for: .seconds([2, 2, 4, 8][misses])) } catch { return }
                continue
            }
            if statusFreshness() == .current, !actionBusy,
               current.phase == .assigned || current.phase == .inProgress,
               current.telemetry?.freshPoint(at: Date()) != nil {
                let token = etaEpoch
                let result = try? await mobileService.decision(for: current)
                guard !Task.isCancelled, epoch == observationEpoch, canRead, observedRideID == id else { return }
                if let result, token == etaEpoch, let latest = ride, latest == current,
                   statusFreshness() == .current, !actionBusy,
                   latest.telemetry?.freshPoint(at: Date()) != nil, result.matches(latest) {
                    // The display policy only uses a forecast on the GPS
                    // snapshot. A negative decision can still suppress it.
                    decision = result
                    updateArrival(at: Date())
                }
            }
            do { try await Task.sleep(for: .seconds(8)) } catch { return }
        }
    }

    var eta: Date? {
        guard let ride else { return nil }
        if isConnected { return passengerArrival?.estimate }
        return ride.estimatedArrival(demo: isDemo, duration: route?.durationSeconds)
    }

    // Wake both the marker and the ETA, even if status is waiting on HTTP.
    // A shorter prediction must not discard a still-authorized position.
    var telemetryDeadline: Date? {
        guard isConnected, let ride, !ride.phase.isTerminal, let confirmedAt else { return nil }
        let fix: Date
        if ride.request.quote.planID != nil {
            guard let activeLeg, activeLeg.matches(ride) else { return nil }
            fix = activeLeg.frame.validUntil
        } else {
            guard let telemetry = ride.telemetry else { return nil }
            fix = telemetry.validUntil
        }
        let status = confirmedAt.addingTimeInterval(RideStatusFreshness.maximumAge)
        let expiry = min(fix, status)
        if let deadline = arrivals.displayed?.deadline { return min(deadline, expiry) }
        // Withheld estimates may still have a visible directed road.
        if let deadline = activeLeg?.frame.arrivalDeadline, deadline != expiredRoad {
            return min(deadline, expiry)
        }
        return expiry
    }
    private var expiredRoad: Date?

    func monitorTelemetry(until deadline: Date) async {
        while !Task.isCancelled, telemetryDeadline == deadline {
            let remaining = deadline.timeIntervalSinceNow
            if remaining <= 0 {
                let now = Date()
                if let frame = activeLeg?.frame {
                    if frame.validUntil <= now || statusFreshness(at: now) != .current { activeLeg = nil }
                    else { expiredRoad = deadline }
                }
                // Publish even when no estimate was displayed. The vehicle or
                // road may just have expired. Never erase a negative decision
                // here, as that could revive the old GPS-bound prediction.
                arrivals.observe(nil, at: now)
                return
            }
            do { try await Task.sleep(for: .seconds(min(remaining, RideTelemetry.maximumAge))) }
            catch { return }
        }
    }

    @Published private(set) var savedPlaces: [RidePlace] = []
    @Published private(set) var localDataReadFailed = false
    @Published private(set) var localDataWriteFailed = false
    private var localDataLoaded = false
    private let localArchive: PassengerLocalArchive
    @Published private var pendingTerminalAcknowledgement: Ride?
    private var acknowledgingTerminal = false
    var needsHistoryRetry: Bool {
        pendingTerminalAcknowledgement != nil && (localDataReadFailed || localDataWriteFailed)
    }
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
        guard let pending = pendingTerminalAcknowledgement, !acknowledgingTerminal,
              let mobile = service as? MobileRideService else { return }
        acknowledgingTerminal = true
        Task {
            defer { acknowledgingTerminal = false }
            do {
                try await mobile.acknowledgeTerminal(id: pending.id, bookingID: pending.request.idempotencyKey)
                if pendingTerminalAcknowledgement == pending { pendingTerminalAcknowledgement = nil }
            } catch {
                // A second attempt is safe because cleanup compares both IDs.
                if pendingTerminalAcknowledgement == pending { localDataWriteFailed = true }
            }
        }
    }
    @Published private(set) var recentPlaces: [RidePlace] = []

    private(set) var mapService: any PassengerMapService
    private(set) var connection: PassengerConnection?
    @Published private(set) var pickupConfirmed = true
    @Published private(set) var destinationNeedsReview = false
    @Published private(set) var connectionChangePending = false
    @Published private(set) var pairingExpired = false
    var hasExpiredPairing: Bool { pairingExpired || (connection.map { $0.expires <= Date() } ?? false) }

    func checkPairingExpiry() {
        guard hasExpiredPairing else { return }
        expirePairing()
    }

    // A revoked credential can fail before its stored deadline. Gate only
    // responses belonging to the current operation. Offline, 403 and 5xx
    // remain retryable. Keep the last ride and journal for the same owner.
    @discardableResult
    private func handleRejectedCredential(_ error: Error) -> Bool {
        guard isConnected, !connectionChangePending else { return false }
        let reason = (error as? JourneyEstimate.RouteFailure)?.reason ?? (error as? RideError)
        guard reason == .unauthorized else { return false }
        expirePairing()
        return true
    }

    private func expirePairing() {
        guard !pairingExpired else { return }
        invalidateReads()
        pairingExpired = true
        resetDraftEstimates()
        decision = nil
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
        invalidateReads()
        connectionChangePending = true
        resetDraftEstimates()
        decision = nil
        ready = false
    }
    var isConnected: Bool { connection != nil }
    var isSandbox: Bool { true }
    var supportedFares: [FareClass] { connection?.fares ?? FareClass.demoFares }
    var mayChangeConnection: Bool { !hasExpiredPairing && !connectionChangePending && ready && ride == nil && !actionBusy && pendingRequest == nil }
    var permitsDraft: Bool {
        guard let connection else { return true }
        guard pickupConfirmed, !destinationNeedsReview, draft.stops.isEmpty else { return false }
        return (try? PassengerJourney(draft, release: connection.release, directed: connection.maps06Enabled, accessHash: connection.accessHash)) != nil
    }
    private let service: any RideService
    private var quoteTask: Task<Void, Never>?
    private var routeTask: Task<Void, Never>?
    private var generation = UUID()
    private var automaticRenewalUsed = false
    private var pendingRequest: BookingRequest?
    private var afterPairing: AtlasTaxiIntent?

    func stageAfterPairing(_ intent: AtlasTaxiIntent) {
        guard isConnected, !ready, ride == nil else { return }
        afterPairing = intent
    }

    /// Recovery of a previous order always takes precedence over a map intent.
    func takeTaxiTransfer() -> AtlasTaxiTransfer? {
        guard ready, !recovering, let intent = afterPairing else { return nil }
        afterPairing = nil
        return beginTaxiTransfer(intent)
    }

    private var canTransfer: Bool {
        isHome && isConnected && canEditTripOptions && !unconfirmedBooking &&
            pendingRequest == nil && pendingTerminalAcknowledgement == nil && draft.stops.isEmpty
    }

    func beginTaxiTransfer(_ intent: AtlasTaxiIntent) -> AtlasTaxiTransfer? {
        guard canTransfer, let connection else { return nil }
        return AtlasTaxiTransfer(intent: intent, connection: connection, draft: draft, confirmed: pickupConfirmed)
    }

    func acceptsTaxiTransfer(_ transfer: AtlasTaxiTransfer) -> Bool {
        transfer.current(connection, draft: draft, confirmed: pickupConfirmed, editable: canTransfer)
    }

    func applyTaxiTransfer(_ transfer: AtlasTaxiTransfer) -> DraftEditError? {
        guard canRead, acceptsTaxiTransfer(transfer) else { return .unavailable }
        guard let next = try? transfer.reviewed(), let destination = next.destination else { return .invalidPoint }
        if let preferred = transfer.intent.preferredFare, supportedFares.contains(preferred) {
            selectedFare = preferred
        }
        pickupConfirmed = true
        destinationNeedsReview = false
        draft = next
        remember(next.pickup)
        remember(destination)
        changedDraft()
        return nil
    }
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
            mapService = LocalAtlasService()
        }
    }
    var isDemo: Bool { service is any DemoRideControlling }
    private var currentEstimate: JourneyEstimate? {
        guard !quoteLoading, !connectionChangePending, !hasExpiredPairing, !recoveryFailed,
              ride == nil, permitsDraft, let estimate, estimate.draft == draft,
              !isConnected || (ready && !recovering && estimate.id == generation && estimate.route != nil)
        else { return nil }
        return estimate
    }
    var route: RouteSummary? {
        if !isConnected || ride != nil { return standaloneRoute }
        guard let batch = currentEstimate, !batch.live(at: Date()).isEmpty else { return nil }
        return batch.route
    }
    var quotes: [FareQuote] { currentEstimate?.live(at: Date()) ?? [] }
    var selectedQuote: FareQuote? { quotes.first(where: { $0.fare == selectedFare }) }
    var displayRouteMetrics: RouteSummary? {
        if isConnected { return selectedQuote?.quotedRouteMetrics }
        return route
    }
    var canBook: Bool {
        guard !actionBusy, !recovering, draft.isValid, selectedQuote != nil else { return false }
        return !isConnected || (canRead && pendingTerminalAcknowledgement == nil && !routeLoading && !routeUnavailable && payment == .cash && preferences.isEmpty)
    }

    /// A tap captured by an old SwiftUI card cannot select a newly issued offer.
    @discardableResult
    func selectOffer(_ offer: FareQuote) -> Bool {
        guard !actionBusy, !recovering, quotes.contains(offer) else { return false }
        selectedFare = offer.fare
        quoteErrorKey = nil
        return true
    }

    var nextOfferDeadline: Date? {
        guard !actionBusy, !recovering else { return nil }
        return currentEstimate?.deadline
    }

    func monitorOffers(until deadline: Date) async {
        while !Task.isCancelled, nextOfferDeadline == deadline {
            let remaining = deadline.timeIntervalSinceNow
            if remaining <= 0 { refreshIfExpired(); return }
            do { try await Task.sleep(for: .seconds(min(remaining, 60))) } catch { return }
        }
    }

    var checkoutAction: CheckoutAction {
        if quoteErrorKey == "booking.noRoadTravel" && canEditTripOptions { return .blocked }
        // After reversal or recovery a previous pickup cannot be assumed
        // to be a valid directed dropoff. Ask for B instead of retrying fares.
        if isConnected, canEditTripOptions, pickupConfirmed,
           draft.destination != nil, !permitsDraft { return .chooseDestination }
        return CheckoutAction.resolve(hasDestination: draft.destination != nil, pickupConfirmed: pickupConfirmed,
            connected: isConnected, busy: actionBusy, quoteLoading: quoteLoading,
            routeLoading: routeLoading, routeUnavailable: routeUnavailable,
            recoveryRequired: recoveryFailed, recovering: recovering,
            ready: ready && !connectionChangePending, canBook: canBook, validDraft: draft.isValid)
    }

    /// The foreground task owns retries. Neither this loop nor a path
    /// notification sends a booking, cancellation or simulator command.
    func maintainRecovery() async {
        guard let epoch = recoveryWatch else { return }
        while !Task.isCancelled, recoveryWatch == epoch {
            if recoveryFailures > 0 || recovering {
                do { try await RideSyncPolicy.wait(phase: nil, failures: max(1, recoveryFailures)) }
                catch { return }
            }
            guard !Task.isCancelled, recoveryWatch == epoch else { return }
            await retryRecovery()
        }
    }

    func retryRecovery() async {
        guard recoveryWatch != nil, !recovering, !Task.isCancelled else { return }
        await start()
    }

    func start(allowUnconfirmed: Bool = false) async {
        guard !started, !recovering, !connectionChangePending, !actionBusy, !Task.isCancelled else { return }
        if hasExpiredPairing {
            checkPairingExpiry()
            recoveryFailed = true
            ready = false
            loadLocalData()
            return
        }
        guard !isConnected || canRead else { return }
        let token = UUID()
        recoveryToken = token
        started = true
        recovering = true
        defer {
            if recoveryToken == token {
                recoveryToken = nil
                recovering = false
                started = ready
            }
        }
        func stillValid() -> Bool {
            recoveryToken == token && !Task.isCancelled && !connectionChangePending &&
                !hasExpiredPairing && (!isConnected || canRead)
        }
        loadLocalData()
        await loadShortcuts()
        guard stillValid() else { return }
        do {
            let restorer = service as? any RestoringRideService
            let restored = try await restorer?.recoverActiveRide()
            guard stillValid() else { return }
            if let client = service as? MobileRideService, var refreshed = connection {
                let (version, access) = await client.mapIdentity
                guard stillValid() else { return }
                if version != refreshed.maps06 || access != refreshed.accessHash {
                    refreshed.accessHash = access
                    refreshed.maps06 = version
                    connection = refreshed
                    mapService = MobileMapService(connection: refreshed)
                }
            }
            if isConnected, restored == nil, let restorer {
                let pending = try await restorer.hasPendingSubmission()
                guard stillValid() else { return }
                // Empty /active does not prove a POST with a lost reply was
                // rejected. Require a deliberate fresh read before resuming.
                if pending && !(allowUnconfirmed && unconfirmedBooking) {
                    unconfirmedBooking = true
                    recoveryFailed = true
                    recoveryFailures = min(5, recoveryFailures + 1)
                    return
                }
            }
            recoveryFailures = 0
            recoveryFailed = false
            unconfirmedBooking = false
            pendingRequest = nil
            // /active omits closed orders. If the journal led us to a new
            // terminal revision while the app was away, show the outcome
            // once before returning home, even if its map is no longer live.
            if let restored, !restored.phase.isTerminal ||
                (isConnected && !history.contains(where: { $0.id == restored.id && $0.serverRevision == restored.serverRevision })) {
                resetDraftEstimates()
                draft = restored.request.draft
                pickupConfirmed = true
                destinationNeedsReview = false
                selectedFare = restored.request.quote.fare
                payment = restored.request.payment
                preferences = restored.request.preferences
                applyRide(restored)
                centerOnDraft()
                if !restored.phase.isTerminal && restored.request.quote.planID == nil && connection?.maps06Enabled != true {
                    requestRoute(for: draft, generation: generation)
                }
            } else {
                if let restored { recordTerminal(restored) }
                refresh()
            }
            ready = true
            framePickupIfNeeded()
        } catch {
            guard stillValid() else { return }
            recoveryFailed = true
            if handleRejectedCredential(error) { return }
            recoveryFailures = min(5, recoveryFailures + 1)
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
        if let connection, connection.maps06Enabled {
            do { try choice.place.requireTaxiReview(pickup: false, release: connection.release) }
            catch { return .invalidPoint }
        } else if choice.place.directedStop != nil { return .invalidPoint }
        do { _ = try choice.resolve(in: draft, selected: selectedFare, pickupConfirmed: pickupConfirmed); return nil }
        catch { return (error as? DraftEditError) ?? .unavailable }
    }

    func choose(_ choice: HomeChoice) {
        guard validate(choice) == nil else { errorKey = "booking.editUnavailable"; return }
        do {
            let next = try choice.resolve(in: draft, selected: selectedFare, pickupConfirmed: pickupConfirmed)
            selectedFare = next.fare
            destinationNeedsReview = false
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
        guard let epoch = statusWatch else { return }
        while !Task.isCancelled, statusWatch == epoch, observedRideID == id {
            await refreshStatus()
            guard statusWatch == epoch, observedRideID == id else { return }
            do { try await RideSyncPolicy.wait(phase: ride?.phase, failures: statusFailures) }
            catch { return }
        }
    }

    func refreshStatus() async {
        guard canRead, let current = ride, !actionBusy, statusToken == nil,
              observedRideID == current.id, !Task.isCancelled else { return }
        let token = UUID()
        statusToken = token
        defer { if statusToken == token { statusToken = nil } }
        func stillValid() -> Bool {
            !Task.isCancelled && statusToken == token && canRead && !actionBusy && ride == current
        }
        do {
            let next = try await service.status(id: current.id)
            guard stillValid() else { return }
            guard current.accepts(next) else { throw RideError.invalidTransition }
            applyRide(next)
            cancellationIssueKey = nil
        } catch {
            guard stillValid(), !handleRejectedCredential(error) else { return }
            etaEpoch = UUID()
            activeLeg = nil
            arrivals.observe(nil, at: Date())
            vehicleEpoch = UUID()
            statusFailures = min(5, statusFailures + 1)
            if !statusFailed { statusFailed = true }
        }
    }
    /// One transactional edit path for search results, map pin and route actions.
    @discardableResult
    func applyAddress(_ input: RidePlace, target: AddressTarget) -> DraftEditError? {
        let place = target == .saved ? input.passengerPin : input
        guard PassengerLocalData.validPlace(place), connection?.release.contains(place.point) != false else { return .invalidPoint }
        if isConnected, target == .newStop { return .unavailable }
        if target == .saved {
            guard !savedPlaces.contains(where: {
                $0.passengerPin.point.represents(place.point) || $0.point == place.point || $0.id == place.id
            }) else { return .alreadySaved }
            guard canEditLocalData, savedPlaces.count < PassengerLocalData.placeLimit else { return .unavailable }
            let next = savedPlaces + [place]
            guard persistLocalData(saved: next, history: history) else { return .unavailable }
            savedPlaces = next
            return nil
        }
        if let connection, !connection.maps06Enabled, place.directedStop != nil { return .invalidPoint }
        if let connection, connection.maps06Enabled, target == .pickup || target == .destination {
            if let hash = connection.accessHash, place.directedStop?.access_sha256 != hash { return .invalidPoint }
            do { try place.requireTaxiReview(pickup: target == .pickup, release: connection.release) }
            catch { return .invalidPoint }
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
            guard canEditTripOptions else { return .unavailable }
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
        guard canEditTripOptions else { return .unavailable }
        do {
            var candidate = try draft.editing(edit, place: place, pickupConfirmed: pickupConfirmed)
            let reviewedAgain = edit == .destination && destinationNeedsReview
            if candidate != draft || reviewedAgain {
                if edit == .reverse && isConnected {
                    // A confirmed side is bound to a role. Reopen the requested
                    // coordinates and require fresh review of both directions.
                    candidate.pickup = candidate.pickup.passengerPin
                    candidate.destination = candidate.destination?.passengerPin
                    pickupConfirmed = false
                    destinationNeedsReview = true
                } else if edit == .destination {
                    destinationNeedsReview = false
                }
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
        destinationNeedsReview = false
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
        var repeated = previous.request.draft
        if isConnected {
            repeated.pickup = repeated.pickup.passengerPin
            repeated.destination = repeated.destination?.passengerPin
        }
        draft = repeated
        destinationNeedsReview = isConnected
        pickupConfirmed = !isConnected
        selectedFare = previous.request.quote.fare
        changedDraft()
        return true
    }
    private func changedDraft() { pendingRequest = nil; errorKey = nil; refresh() }

    private func resetDraftEstimates() {
        quoteTask?.cancel(); routeTask?.cancel(); generation = UUID()
        estimate = nil; standaloneRoute = nil; quoteLoading = false
        quoteErrorKey = nil; routeLoading = false; routeUnavailable = false
    }

    func refresh() {
        guard !hasExpiredPairing, !connectionChangePending, !recoveryFailed, ride == nil, !actionBusy else { return }
        resetDraftEstimates()
        automaticRenewalUsed = false
        let currentGeneration = generation, input = draft
        centerOnDraft()
        guard permitsDraft else { if input.destination != nil { quoteErrorKey = isConnected && pickupConfirmed ? "pin.directedDropoff" : "backend.pickupRequired" }; return }
        guard input.isValid else { if input.destination != nil { errorKey = "error.invalidRoute" }; return }
        if isConnected {
            guard networkAvailable else { quoteErrorKey = "sync.offline"; return }
            requestEstimate(for: input, generation: currentGeneration, recenter: true)
        } else {
            requestLocalQuotes(for: input, generation: currentGeneration)
            requestRoute(for: input, generation: currentGeneration)
        }
    }

    private func acceptsEstimate(_ token: UUID, for input: TripDraft) -> Bool {
        !Task.isCancelled && token == generation && input == draft && permitsDraft &&
        !hasExpiredPairing && !connectionChangePending && !recoveryFailed && ride == nil && !actionBusy
    }

    private func requestEstimate(for input: TripDraft, generation token: UUID, recenter: Bool) {
        routeLoading = true
        quoteLoading = true
        let supported = supportedFares
        quoteTask = Task { [weak self, mapService, service] in
            do {
                // Coalesce committed edits. No price is requested for a dragged pin.
                try await Task.sleep(for: .milliseconds(180))
                let batch = try await JourneyEstimate.fetch(
                    id: token, draft: input, supported: supported,
                    isCurrent: { [weak self] in self?.acceptsEstimate(token, for: input) == true },
                    route: { try await mapService.route(for: $0) },
                    quotes: { try await service.quotes(for: $0) })
                guard let self, self.acceptsEstimate(token, for: input) else { return }
                self.routeLoading = false
                self.quoteLoading = false
                self.estimate = batch
                if !batch.offers.contains(where: { $0.fare == self.selectedFare }) {
                    self.quoteErrorKey = "error.expiredQuote"
                }
                if recenter && !self.viewport.nativeMoved { self.centerOnDraft() }
            } catch {
                guard let self, self.acceptsEstimate(token, for: input) else { return }
                self.routeLoading = false
                self.quoteLoading = false
                if self.handleRejectedCredential(error) { return }
                if let failure = error as? JourneyEstimate.RouteFailure {
                    self.routeUnavailable = true
                    self.quoteErrorKey = Self.key(for: failure.reason)
                } else {
                    self.quoteErrorKey = Self.key(for: error)
                }
            }
        }
    }

    private func requestRoute(for input: TripDraft, generation currentGeneration: UUID) {
        routeLoading = true
        routeTask = Task { [weak self, mapService] in
            do {
                let summary = try await mapService.route(for: input)
                guard !Task.isCancelled, let self, self.generation == currentGeneration,
                      !self.hasExpiredPairing, !self.connectionChangePending else { return }
                if self.isConnected && !JourneyEstimate.connects(summary.coordinates, draft: input) {
                    throw RideError.invalidRoute
                }
                self.standaloneRoute = summary; self.routeLoading = false
                // An asynchronous route must not steal the camera from a user
                // who started panning after editing the route.
                let showingPickup = self.pickupCameraRideID != nil && self.pickupCameraRideID == self.ride?.id
                if !self.viewport.nativeMoved && !showingPickup {
                    self.centerOnDraft()
                }
            } catch {
                guard !Task.isCancelled, let self, self.generation == currentGeneration,
                      !self.hasExpiredPairing, !self.connectionChangePending else { return }
                if self.handleRejectedCredential(error) { return }
                self.routeLoading = false; self.routeUnavailable = true
            }
        }
    }
    private func requestLocalQuotes(for input: TripDraft, generation token: UUID) {
        quoteTask?.cancel()
        quoteLoading = true
        estimate = nil
        quoteErrorKey = nil
        quoteTask = Task { [weak self, service] in
            do {
                let result = try await service.quotes(for: input)
                guard let self, self.acceptsEstimate(token, for: input) else { return }
                self.quoteLoading = false
                self.estimate = .local(id: UUID(), draft: input, offers: result)
                if !result.contains(where: { $0.fare == self.selectedFare }), let first = result.first {
                    self.selectedFare = first.fare
                }
            } catch {
                guard let self, self.acceptsEstimate(token, for: input) else { return }
                self.quoteLoading = false
                self.quoteErrorKey = Self.key(for: error)
            }
        }
    }

    func retryQuotes() {
        guard canEditTripOptions, !quoteLoading, draft.isValid, permitsDraft else { return }
        automaticRenewalUsed = false
        renewEstimate()
    }

    private func renewEstimate() {
        if isConnected {
            resetDraftEstimates()
            requestEstimate(for: draft, generation: generation, recenter: false)
        } else {
            requestLocalQuotes(for: draft, generation: generation)
        }
    }

    func refreshIfExpired() {
        let now = Date()
        guard !actionBusy, !recovering, networkAvailable, let batch = currentEstimate,
              let first = batch.deadline, first <= now else { return }
        let selectedExpired = batch.offers.contains { $0.fare == selectedFare && $0.expiresAt <= now }
        // A cheaper class with a short TTL must not invalidate an unrelated review.
        // Allow one automatic renewal per connected selection cycle. Further price
        // requests require a tap, so an unattended sheet cannot exhaust the session.
        if selectedExpired && (!isConnected || !automaticRenewalUsed) {
            automaticRenewalUsed = true
            renewEstimate()
        } else {
            estimate = batch.removingExpired(at: now)
            if selectedExpired { quoteErrorKey = "error.expiredQuote" }
        }
    }

    /// The map, focus button and position timestamp all refer to the same
    /// server sample. A session check alone does not establish a live fix.
    func visibleVehicle(at now: Date = Date()) -> VehicleObservation? {
        guard passengerMapReady, networkAvailable, let connection, statusFreshness(at: now) == .current,
              let ride else { return nil }
        if ride.request.quote.planID != nil {
            guard let activeLeg, activeLeg.matches(ride), connection.release.contains(activeLeg.frame.point)
            else { return nil }
            return VehicleObservation(ride: ride, epoch: vehicleEpoch, now: now, frame: activeLeg.frame,
                                      planID: activeLeg.plan_id, positionID: activeLeg.position_id,
                                      previousPositionID: activeLeg.previous_position_id)
        }
        guard let sample = VehicleObservation(ride: ride, epoch: vehicleEpoch, now: now),
              connection.release.contains(sample.point) else { return nil }
        return sample
    }

    @discardableResult
    func focusOnVehicle() -> Bool {
        guard let connection, let sample = visibleVehicle() else { return false }
        viewport.nativeCamera = .init(center: sample.point, zoom: connection.release.displayZoom(16), revision: UUID())
        // This is an explicit passenger choice. Supersede delayed auto-fit.
        viewport.nativeMoved = true
        return true
    }

    @discardableResult
    func focusOnRideStop() -> Bool {
        guard passengerMapReady, let connection, let ride, !ride.phase.isTerminal,
              statusFreshness() == .current else { return false }
        let trip = ride.request.draft
        let target: GeoPoint? = ride.phase == .inProgress ? trip.destination?.point : trip.pickup.point
        guard let target, connection.release.contains(target) else { return false }
        viewport.nativeCamera = .init(center: target, zoom: connection.release.displayZoom(18), revision: UUID())
        viewport.nativeMoved = true
        return true
    }

    /// Frame the meeting point once. Leave later pans and zooms untouched.
    /// The full A–B overview remains available via the existing route button.
    private func framePickupIfNeeded() {
        guard let connection, let ride, pickupCameraRideID != ride.id,
              ride.phase == .assigned || ride.phase == .arrived,
              let vehicle = visibleVehicle(), let framing = PickupFraming(pickup: ride.request.draft.pickup.point,
                                                                          vehicle: vehicle.point) else { return }
        pickupCameraRideID = ride.id
        guard !viewport.nativeMoved, connection.release.contains(framing.center) else { return }
        viewport.nativeCamera = .init(center: framing.center, zoom: connection.release.displayZoom(framing.zoom),
                                      revision: UUID())
    }

    func centerOnDraft() {
        let journey = ride?.request.draft ?? draft
        let stops = isConnected && ride == nil && !pickupConfirmed
            ? [journey.destination?.point].compactMap { $0 } : journey.places.map(\.point)
        let line = visibleRoute
        // A pickup leg can end far from the destination. The manual overview
        // includes both confirmed endpoints even when the leg is live.
        var points = line.filter(\.isValid)
        if isConnected || points.isEmpty {
            points.append(contentsOf: stops.filter { $0.isValid && connection?.release.contains($0) != false })
        }
        if let vehicle = visibleVehicle() { points.append(vehicle.point) }
        if points.isEmpty, let connection { points = [connection.release.center] }
        guard let first = points.first else { return }
        var lowLat = first.latitude, highLat = first.latitude, lowLon = first.longitude, highLon = first.longitude
        for p in points { lowLat = min(lowLat, p.latitude); highLat = max(highLat, p.latitude); lowLon = min(lowLon, p.longitude); highLon = max(highLon, p.longitude) }
        let span = max(0.018, max(highLat - lowLat, highLon - lowLon) * 1.7)
        let zoom = min(16, max(4, log2(180 / span)))
        let center = GeoPoint(latitude: (lowLat + highLat) / 2, longitude: (lowLon + highLon) / 2)
        viewport.nativeCamera = .init(center: center, zoom: connection?.release.displayZoom(zoom) ?? zoom, revision: UUID())
        viewport.nativeMoved = false
    }
    func focusOnLocation(_ location: CLLocation) {
        guard CLLocationCoordinate2DIsValid(location.coordinate) else { return }
        let point = GeoPoint(location.coordinate)
        guard connection?.release.contains(point) != false else { errorKey = "map.outsideCoverage"; return }
        viewport.nativeCamera = .init(center: point, zoom: connection?.release.displayZoom(14) ?? 14, revision: UUID())
        viewport.nativeMoved = false
    }
    func makeReview() -> BookingReview? {
        guard canBook, let quote = selectedQuote else { refreshIfExpired(); return nil }
        guard let batch = currentEstimate else { return nil }
        var metrics = quote.quotedRouteMetrics ?? route
        metrics?.detourReview = batch.route?.detourReview == true
        return BookingReview(draft: draft, quote: quote, payment: payment, preferences: preferences,
                             route: metrics, estimateID: batch.id)
    }

    func reviewStatus(_ review: BookingReview, now: Date = Date()) -> BookingReviewStatus {
        if ride != nil { return .alreadyBooked }
        if actionBusy || recovering { return .submitting }
        if hasExpiredPairing { return .connectionExpired }
        if recoveryFailed || connectionChangePending { return .missingQuote }
        if isConnected && (!ready || !canRead || pendingTerminalAcknowledgement != nil || !permitsDraft || route == nil || payment != .cash || !preferences.isEmpty) { return .missingQuote }
        return BookingReviewStatus.validate(review: review, draft: draft, quote: selectedQuote,
            quoteDraft: currentEstimate?.draft, payment: payment, preferences: preferences, rideExists: ride != nil,
            busy: actionBusy, refreshing: quoteLoading, now: now, estimateID: currentEstimate?.id)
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
        } catch let failure as PickupSubmissionFailure {
            pendingRequest = nil
            if failure == .staging || failure == .restricted {
                pickupConfirmed = false
                resetDraftEstimates()
                quoteErrorKey = "backend.pickupRequired"
            }
            return .failed(failure.titleKey)
        } catch RideError.expiredQuote {
            pendingRequest = nil
            resetDraftEstimates()
            quoteErrorKey = "error.expiredQuote"
            return .recheck
        } catch {
            if isConnected {
                // The server may have durably committed even when the reply was lost.
                // Reconcile the active booking before allowing another draft.
                resetDraftEstimates()
                recoveryFailures = 1
                started = false; ready = false; recoveryFailed = true
                handleRejectedCredential(error)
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
        return canRead && !ride.phase.isTerminal && ride.phase != .searching && statusFreshness().permitsRemoteAction && !connectionChangePending
    }
    func simulateDriverStep() async {
        guard canSimulateDriver, let ride, let revision = ride.serverRevision,
              !actionBusy, let mobile = service as? MobileRideService else { return }
        invalidateReads()
        actionBusy = true
        defer { actionBusy = false }
        do { applyRide(try await mobile.advance(id: ride.id, expectedRevision: revision)) }
        catch { statusFailed = true; errorKey = Self.key(for: error) }
    }
    func canCancel(_ intent: RideCancellationIntent, at now: Date = Date()) -> Bool {
        (!isConnected || canRead) && !connectionChangePending && intent.permits(ride, freshness: statusFreshness(at: now), busy: actionBusy)
    }

    @discardableResult
    func cancel(_ intent: RideCancellationIntent) async -> RideCancellationResult {
        guard canCancel(intent), let current = ride else { return .unavailable }
        invalidateReads()
        actionBusy = true
        cancellationIssueKey = nil
        defer { actionBusy = false }
        do {
            let result = try await service.cancel(id: intent.id, expectedRevision: intent.revision)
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
                handleRejectedCredential(error)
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
        invalidateReads()
        ride = nil
        arrivals = PassengerArrivalMonitor()
        decision = nil
        activityVerifiedAt = nil
        pickupConfirmed = !isConnected
        destinationNeedsReview = false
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
        statusFailures = 0
        let uncertain = isConnected && !canRead && !value.phase.isTerminal
        if statusFailed != uncertain { statusFailed = uncertain }
        let now = Date()
        // The in-app timestamp tracks every verified read. Avoid an
        // ActivityKit write on each identical status poll.
        if ride != value || previouslyFailed || (activityVerifiedAt.map { $0 > now } ?? false) ||
            now.timeIntervalSince(activityVerifiedAt ?? .distantPast) >= 60 {
            activityVerifiedAt = now
        }
        confirmedAt = now
        defer {
            if isConnected { updateArrival(at: now) }
            framePickupIfNeeded()
        }
        guard ride != value else { return }
        etaEpoch = UUID()
        activeLeg = nil
        expiredRoad = nil
        if ride?.id != value.id || ride?.serverRevision != value.serverRevision || ride?.phase != value.phase {
            arrivals = PassengerArrivalMonitor()
            decision = nil
        } else if ride?.telemetry?.recordedAt != value.telemetry?.recordedAt {
            decision = nil
        }
        if ride == nil {
            if isConnected, let route = estimate?.route { standaloneRoute = route }
            estimate = nil
        }
        if value.telemetry == nil || ride?.telemetry == nil { vehicleEpoch = UUID() }
        if value.phase == .searching || value.phase.isTerminal { pickupCameraRideID = nil }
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
        store.estimate = .local(id: UUID(), draft: store.draft,
                                offers: DemoRideService.sampleQuotes(for: store.draft, expiresAt: expiry))
        store.standaloneRoute = RouteSummary(coordinates: [], distanceMeters: 3800, durationSeconds: 700)
        store.preferences = [.quiet]
        return store
    }
}
#endif
