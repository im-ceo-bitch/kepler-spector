import SwiftUI
import CoreLocation
import Combine
import Network
import UIKit

private enum HomeSheet: Identifiable {
    case address(AddressTarget), payment, preferences, profile, fare(FareClass), review(BookingReview), safety
    case choose(HomeCategory?), shortcut(HomeShortcut, Bool), plans, connection
    case confirmDestination(RidePlace), atlas, localAtlas, taxi(AtlasTaxiTransfer)
    var opensMap: Bool {
        switch self {
        case .atlas, .localAtlas: return true
        default: return false
        }
    }
    var id: String {
        switch self {
        case .address(let target): return "address-\(target)"
        case .confirmDestination(let pin): return "confirm-destination-\(pin.id)"
        case .payment: return "payment"
        case .preferences: return "preferences"
        case .profile: return "profile"
        case .connection: return "connection"
        case .atlas: return "atlas"
        case .localAtlas: return "localAtlas"
        case .taxi(let transfer): return transfer.id.uuidString
        case .fare(let fare): return "fare-\(fare.rawValue)"
        case .review(let review): return "review-\(review.quote.id)"
        case .safety: return "safety"
        case .choose(let category): return category?.identifier ?? "destination"
        case .shortcut(let slot, _): return "shortcut-\(slot.rawValue)"
        case .plans: return "plans"
        }
    }
}

/// The route panel already owns the presentation controller above the map.
/// Present the operator's review from there. The parent still owns the draft,
/// the transfer and the decision to return to fares after a successful edit.
@MainActor
struct NavigatorTaxiReview: ViewModifier {
    let store: TripStore
    let location: LocationProvider
    @Binding var transfer: AtlasTaxiTransfer?
    @Binding var unavailable: Bool
    let finish: () -> Void
    @State private var applied = false
    @Environment(\.locale) private var locale

    func body(content: Content) -> some View {
        content
            .alert(SpectorCopy.text("booking.editUnavailable", locale: locale), isPresented: $unavailable) {
                Button(SpectorCopy.text("common.ok", locale: locale), role: .cancel) {}
            }
            .sheet(item: $transfer, onDismiss: {
                guard applied else { return }
                applied = false
                finish()
            }) { item in
                AtlasTaxiReview(store: store, location: location, transfer: item) {
                    guard transfer?.id == item.id else { return }
                    applied = true
                    transfer = nil
                }
                .presentationDetents([.large])
            }
    }
}

extension View {
    @MainActor @ViewBuilder
    func presentingTaxiReview(_ review: NavigatorTaxiReview?) -> some View {
        if let review { modifier(review) } else { self }
    }
}

@MainActor
struct RideHomeView: View {
    @Environment(\.locale) private var copyLocale
    @ObservedObject var store: TripStore
    @ObservedObject var location: LocationProvider
    let splashFinished: Bool
    @EnvironmentObject private var appPreferences: AppPreferences
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var appleRequest: MapHandoff?
    @State private var passengerMap = PassengerCameraMemory()
    @AppStorage(PassengerBasemap.preference) private var provider: PassengerBasemap = .spector
    private var mapBinding: Binding<PassengerBasemap> {
        Binding(get: { provider }, set: { next in
            guard next != provider else { return }
            passengerMap.capture()
            provider = next
        })
    }
    @State private var ridePanelVisible = false
    @State private var panelSelection = RidePanelPosition.expanded.detent
    @State private var panelHeight: CGFloat = 0
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Namespace private var cardSpace
    @StateObject private var artwork = HomeArtwork()
    @State private var deferredChoice: HomeChoice?
    @State private var removeRoute = false
    @Environment(\.scenePhase) private var scenePhase
    @State private var sheet: HomeSheet?
    @State private var fromNavigatorTile = false

    // Only the atlas covers the screen. Keep the original taxi sheet and its
    // scroll position alive, and route dismissal to the same deferred action.
    private func destinationBinding(map: Bool) -> Binding<HomeSheet?> {
        Binding(get: { sheet?.opensMap == map ? sheet : nil }, set: { value in
            if value?.opensMap == map || (value == nil && sheet?.opensMap == map) { sheet = value }
        })
    }
    @State private var atlasTransfer: AtlasTaxiTransfer?
    @State private var transferUnavailable = false
    @State private var locationAlert = false
    @State private var centeringOnUser = false
    @StateObject private var live = RideActivityCoordinator()
    @AppStorage("spector.liveActivity") private var wantsLiveActivity = true
    @State private var pendingRideLink: UUID?
    @Environment(\.dynamicTypeSize) private var dynamicType

    private var snapshot: RideActivitySnapshot? {
        guard let ride = store.ride else { return nil }
        // Read the timestamp and its expiry from the same verified sample.
        let forecast = store.passengerArrival
        return RideActivitySnapshot(ride: ride, demo: store.isSandbox, language: appPreferences.language.rawValue,
                                    eta: store.isConnected ? forecast?.estimate : store.eta,
                                    verified: store.activityVerifiedAt ?? ride.createdAt, remote: store.isConnected,
                                    remoteUncertain: store.statusFreshness() == .stale,
                                    predictionDeadline: forecast?.deadline, accessDeadline: store.connection?.expires)
    }

    /// A path is a hint to resume reads, never proof that the server has
    /// accepted a request. Only a validated ride response restores freshness.
    private func observeNetwork() async {
        guard store.isConnected else { return }
        let monitor = NWPathMonitor()
        let events = AsyncStream<Bool>.makeStream(bufferingPolicy: .bufferingNewest(1))
        monitor.pathUpdateHandler = { path in
            events.continuation.yield(path.status != .unsatisfied)
        }
        monitor.start(queue: DispatchQueue(label: "spector.passenger.ride-path"))
        defer {
            monitor.cancel()
            events.continuation.finish()
        }
        for await available in events.stream {
            guard !Task.isCancelled else { return }
            store.setNetworkAvailable(available)
        }
    }

    private func syncActivity() {
        guard store.ready || store.connectionChangePending || store.hasExpiredPairing else { return }
        live.reconcile(snapshot, enabled: wantsLiveActivity, foreground: scenePhase == .active)
    }

    private func openLinkedRide() {
        guard store.ready, !store.actionBusy, let id = pendingRideLink else { return }
        pendingRideLink = nil
        guard store.ride?.id == id else { return }
        sheet = nil
        setPanel(dynamicType.isAccessibilitySize ? .full : .expanded)
        store.centerOnDraft()
    }

    private var mapCanvas: some View {
        GeometryReader { geometry in
            let covered = ridePanelVisible
                ? min(panelHeight > 0 ? panelHeight : geometry.size.height * 0.61, max(0, geometry.size.height - 134))
                : 0
            ZStack(alignment: .top) {
                Group {
                    if let connection = store.connection {
                        ConnectedPassengerMap(store: store, viewport: store.viewport, location: location,
                            release: connection.release, viewportInsets:
                                UIEdgeInsets(top: 110 + geometry.safeAreaInsets.top, left: 0,
                                             bottom: covered.rounded() + geometry.safeAreaInsets.bottom, right: 0),
                            handoff: $appleRequest, memory: $passengerMap, provider: mapBinding)
                    } else {
                        #if DEBUG
                        if store.isDemo {
                            DemoAtlasCanvas(camera: store.viewport.nativeCamera,
                                markers: [.init(point: store.draft.pickup.point, title: store.draft.pickup.name)] +
                                    (store.draft.destination.map { [SpectorMapMarker(point: $0.point, title: $0.name, kind: .destination)] } ?? []),
                                route: store.visibleRoute, moved: { store.viewport.nativeMoved = true })
                        } else {
                            Color.spectorSurface
                        }
                        #else
                        Color.spectorSurface
                        #endif
                    }
                }
                .safeAreaInset(edge: .bottom, spacing: 0) {
                    Color.clear.frame(height: covered)
                        .allowsHitTesting(false).accessibilityHidden(true)
                }
                .safeAreaInset(edge: .top, spacing: 0) {
                    Color.clear.frame(height: store.isHome ? min(145, geometry.size.height * 0.22) : 70)
                        .allowsHitTesting(false).accessibilityHidden(true)
                }
                .ignoresSafeArea(edges: .top)
                ProgressiveMapBlur()
                    .frame(height: geometry.safeAreaInsets.top + (reduceTransparency ? 60 : 114))
                    .offset(y: -geometry.safeAreaInsets.top)
                header
                    .padding(.horizontal, 16)
                    .padding(.top, 7)
            }
            .overlay(alignment: .bottomTrailing) {
                if store.isHome && ridePanelVisible && panelSelection != .large {
                    MapGlassControls {
                        HStack(spacing: 8) {
                            if store.connection != nil {
                                MapRoundButton(icon: "map", label: "atlas.title") { sheet = store.networkAvailable ? .atlas : .localAtlas }
                                    .accessibilityIdentifier("home.atlas")
                            }
                            HomeReturnButton(viewport: store.viewport, recenter: store.centerOnDraft)
                            locationButton
                        }
                    }
                        .padding(.trailing, 15)
                        .padding(.bottom, covered + (provider == .apple ? 48 : 18))
                        .animation(SpectorMotion.panel(reduceMotion: reduceMotion), value: covered)
                        .transition(.opacity)
                }
            }
        }
    }

    private var locationButton: some View {
        MapRoundButton(icon: "location.fill", label: "map.locate") {
            guard !location.isRequesting else { return }
            centeringOnUser = true
            location.request()
        }
        .accessibilityIdentifier("home.locate")
        .overlay(alignment: .topTrailing) {
            if location.isRequesting {
                ProgressView().controlSize(.mini).padding(4)
                    .background(Color.spectorSurface, in: Circle()).allowsHitTesting(false)
            }
        }
    }

    var body: some View {
        mapCanvas
        .task { await artwork.load() }
        .task { await observeNetwork() }
        .task { if !store.isConnected || store.hasExpiredPairing { await store.start() } }
        .task(id: scenePhase == .active ? store.recoveryWatch : nil) {
            if scenePhase == .active { await store.maintainRecovery() }
        }
        .task(id: scenePhase == .active ? store.telemetryDeadline : nil) {
            guard scenePhase == .active, let deadline = store.telemetryDeadline else { return }
            await store.monitorTelemetry(until: deadline)
        }
        .task(id: scenePhase == .active ? store.nextOfferDeadline : nil) {
            guard scenePhase == .active, let deadline = store.nextOfferDeadline else { return }
            await store.monitorOffers(until: deadline)
        }
        .task(id: store.connection?.expires) { await store.monitorPairingExpiry() }
        .onChange(of: store.connectionChangePending) { _, _ in syncActivity() }
        .onChange(of: store.pairingExpired) { _, _ in syncActivity() }
        .task(id: scenePhase == .active ? store.statusWatch : nil) {
            if scenePhase == .active, store.statusWatch != nil, let id = store.observedRideID {
                await store.observeStatus(id: id)
            }
        }
        .task(id: scenePhase == .active ? store.statusWatch : nil) {
            if scenePhase == .active, store.statusWatch != nil, let id = store.observedRideID {
                await store.observeETA(id: id)
            }
        }
        .onOpenURL { url in
            pendingRideLink = RideLink.id(from: url)
            openLinkedRide()
        }
        .onChange(of: store.ready, initial: true) { _, _ in
            openLinkedRide()
            syncActivity()
        }
        .onChange(of: store.actionBusy) { _, busy in
            if !busy { openLinkedRide() }
        }
        .onChange(of: snapshot) { _, _ in syncActivity() }
        .onChange(of: wantsLiveActivity) { _, _ in syncActivity() }
        .onChange(of: store.ride?.phase) { old, new in
            if old != nil, let new, scenePhase == .active { RideFeedback.phase(new) }
        }
        .onChange(of: scenePhase, initial: true) { _, phase in
            store.setForeground(phase == .active)
            syncActivity()
            if phase == .active {
                store.checkPairingExpiry()
                if store.ready { store.refreshIfExpired() }
            }
        }
        .onReceive(location.$location) { value in
            guard centeringOnUser, let value, location.authorized,
                  LocationProvider.isFresh(value, at: Date()) else { return }
            centeringOnUser = false
            if sheet == nil {
                // The map recenter action does not edit the trip draft.
                withAnimation(SpectorMotion.panel(reduceMotion: reduceMotion)) { store.focusOnLocation(value) }
            }
        }
        .onReceive(location.$errorKey) { value in
            guard centeringOnUser, value != nil else { return }
            centeringOnUser = false
            if sheet == nil { locationAlert = true }
        }
        .onChange(of: sheet?.id) { _, new in if new != nil { centeringOnUser = false } }
        .onChange(of: splashFinished, initial: true) { _, finished in
            if finished {
                if dynamicType.isAccessibilitySize && !store.isHome { panelSelection = RidePanelPosition.full.detent }
                ridePanelVisible = true
            }
        }
        .onChange(of: store.ride?.id) { _, _ in
            setPanel(dynamicType.isAccessibilitySize ? .full : .expanded)
        }
        .onChange(of: dynamicType) { _, size in
            if size.isAccessibilitySize { setPanel(store.isHome ? .expanded : .full) }
        }
        .onChange(of: store.draft.destination) { _, destination in
            if !dynamicType.isAccessibilitySize { setPanel(.expanded) }
        }
        // Nested sheets are hosted by the persistent ride sheet, avoiding
        // competing presentations from the map's underlying controller.
        .sheet(isPresented: $ridePanelVisible) {
            NativeRidePresentation(selection: $panelSelection, measuredHeight: $panelHeight, home: store.isHome) {
                ZStack { ridePanel }
                    .mapHandoff($appleRequest)
                    .animation(SpectorMotion.panel(reduceMotion: reduceMotion), value: store.isHome)
                    .animation(SpectorMotion.reveal(reduceMotion: reduceMotion), value: store.ride?.id)
                    .alert(SpectorCopy.text("location.title", locale: copyLocale), isPresented: $locationAlert) {
                        Button(SpectorCopy.text("common.ok", locale: copyLocale), role: .cancel) { location.clearError() }
                    } message: { Text(verbatim: SpectorCopy.text(location.errorKey ?? "location.unavailable", locale: copyLocale)) }
                    .alert(SpectorCopy.text("common.error", locale: copyLocale), isPresented: Binding(get: { store.errorKey != nil }, set: { if !$0 { store.errorKey = nil } })) {
                        Button(SpectorCopy.text("common.ok", locale: copyLocale), role: .cancel) { store.errorKey = nil }
                    } message: { Text(verbatim: SpectorCopy.text(store.errorKey ?? "error.serviceUnavailable", locale: copyLocale)) }
                    .confirmationDialog(SpectorCopy.text("address.clearStops", locale: copyLocale), isPresented: $removeRoute, titleVisibility: .visible) {
                        Button(SpectorCopy.text("address.clearDestination", locale: copyLocale), role: .destructive) { store.clearDestination() }
                        Button(SpectorCopy.text("common.back", locale: copyLocale), role: .cancel) {}
                    }
                    .onChange(of: store.ready && !store.recovering, initial: true) { _, ready in
                        if ready, sheet == nil, deferredChoice == nil, let transfer = store.takeTaxiTransfer() {
                            sheet = .taxi(transfer)
                        }
                    }
                    .fullScreenCover(item: destinationBinding(map: true), onDismiss: {
                        fromNavigatorTile = false
                        atlasTransfer = nil
                        transferUnavailable = false
                        applyChoice()
                    }) { route in
                        destination(for: route)
                            .navigatorZoom(in: cardSpace, enabled: fromNavigatorTile && !reduceMotion)
                    }
                    .sheet(item: destinationBinding(map: false), onDismiss: applyChoice) { item in
                        destination(for: item)
                    }
            }
        }
    }

    /// Keep the zoom source alive until the OS has finished dismissing search.
    private func applyChoice() {
        guard let next = deferredChoice else {
            if sheet == nil, let transfer = store.takeTaxiTransfer() { sheet = .taxi(transfer) }
            return
        }
        deferredChoice = nil
        store.choose(next)
    }

    private func prepare(_ choice: HomeChoice) -> DraftEditError? {
        if let issue = store.validate(choice) { return issue }
        deferredChoice = choice
        return nil
    }

    private func showDestinations(_ category: HomeCategory?) {
        guard sheet == nil, deferredChoice == nil else { return }
        if category != nil { selectionHaptic() }
        sheet = .choose(category)
    }

    private func quickRide(_ place: RidePlace) {
        guard sheet == nil, deferredChoice == nil else { return }
        if let connection = store.connection {
            // A shortcut or recent pickup is only a starting pin for a new dropoff.
            guard store.isHome, store.canEditTripOptions else { return }
            let pin = place.passengerPin
            guard connection.release.contains(pin.point) else { store.errorKey = "map.outsideCoverage"; return }
            selectionHaptic()
            sheet = .confirmDestination(pin)
            return
        }
        let choice = HomeChoice(place: place)
        if let error = store.validate(choice) { store.errorKey = error.titleKey; return }
        selectionHaptic()
        store.choose(choice)
    }

    private func returnHome() {
        guard !store.actionBusy else { return }
        if store.draft.stops.isEmpty {
            selectionHaptic()
            store.clearDestination()
        } else { removeRoute = true }
    }

    private func setPanel(_ position: RidePanelPosition) {
        guard panelSelection != position.detent else { return }
        withAnimation(SpectorMotion.panel(reduceMotion: reduceMotion)) {
            panelSelection = position.detent
        }
    }

    private var independentAtlas: some View {
        Button { sheet = .localAtlas } label: {
            Label(SpectorCopy.text("offline.explore", locale: copyLocale), systemImage: "map")
                .frame(maxWidth: .infinity, minHeight: 44)
        }
        .buttonStyle(.bordered).buttonBorderShape(.capsule)
        .accessibilityIdentifier("home.localAtlas")
    }

    @ViewBuilder private var ridePanel: some View {
        if store.connectionChangePending {
            VStack(spacing: 12) {
                Image(systemName: "checkmark.shield").font(.title2)
                Text(verbatim: SpectorCopy.text("backend.restart", locale: copyLocale)).multilineTextAlignment(.center)
            }.padding()
        } else if store.hasExpiredPairing && store.ride?.phase.isTerminal != true {
            VStack(alignment: .leading, spacing: 12) {
                if let ride = store.ride {
                    TripCard {
                        VStack(alignment: .leading, spacing: 5) {
                            TripSectionTitle(title: "active.lastConfirmed")
                            Text(verbatim: SpectorCopy.text(ride.phase.titleKey, locale: copyLocale)).font(.headline)
                            Text(verbatim: ride.displayID).font(.subheadline).foregroundStyle(.secondary)
                        }
                    }
                }
                TripInlineNotice(title: "backend.pairingExpired", symbol: "lock.shield", warning: true)
                SpectorPrimaryButton(title: "backend.openConnection") { sheet = .connection }
                    .accessibilityIdentifier("backend.renewSession")
                independentAtlas
            }.padding(SpectorDesign.Space.page)
        } else if store.recoveryFailed {
            VStack(spacing: 12) {
                if !store.networkAvailable {
                    TripInlineNotice(title: "sync.offline", symbol: "wifi.slash", warning: true)
                } else {
                    TripInlineNotice(title: store.unconfirmedBooking ? "sync.unknown" :
                                        (store.isConnected ? "backend.recoveryRequired" : "active.restoreError"),
                                     symbol: "exclamationmark.circle", warning: true)
                    SpectorPrimaryButton(title: store.isConnected ? "booking.checkOrder" : "common.retry",
                                         busy: store.recovering) { Task { await store.start() } }
                    if store.unconfirmedBooking {
                        Button { Task { await store.start(allowUnconfirmed: true) } } label: {
                            TripCapsuleLabel(title: "sync.newReview", symbol: "arrow.clockwise")
                        }
                        .buttonStyle(SpectorPressStyle())
                        .disabled(store.recovering)
                        .accessibilityIdentifier("booking.checkBeforeNewReview")
                    }
                }
                if store.isConnected {
                    independentAtlas
                    Button { sheet = .connection } label: {
                        TripCapsuleLabel(title: "backend.openConnection", symbol: "person.crop.circle")
                    }.buttonStyle(SpectorPressStyle())
                }
            }.padding()
        } else if !store.ready {
            VStack {
                ProgressView()
                if store.isConnected { independentAtlas }
            }.padding()
        } else if store.ride != nil {
            ActiveRidePanel(store: store, compact: panelSelection == RidePanelPosition.compact.detent,
                            expand: { setPanel(dynamicType.isAccessibilitySize ? .full : .expanded) },
                            liveFailed: live.startFailed, onRetryLive: syncActivity,
                            onSafety: { sheet = .safety },
                            collapse: { setPanel(.compact) })
        } else if store.needsHistoryRetry {
            LocalDataNotice(store: store).padding(SpectorDesign.Space.page)
        } else if store.isHome {
            VStack(spacing: 0) {
                HomePanel(store: store, artwork: artwork, namespace: cardSpace, destination: showDestinations,
                          navigator: {
                              guard sheet == nil else { return }
                              fromNavigatorTile = true
                              sheet = store.networkAvailable ? .atlas : .localAtlas
                          },
                          plan: { sheet = .plans },
                          shortcut: { slot, use in sheet = .shortcut(slot, use) }, quickRide: quickRide)
                if store.isConnected && panelSelection != RidePanelPosition.homeCompact {
                    SpectorPrimaryButton(title: "taxi.request") { showDestinations(nil) }
                        .accessibilityIdentifier("home.call")
                        .padding(.horizontal, SpectorDesign.Space.page).padding(.vertical, 8)
                }
            }
            .transition(reduceMotion ? .identity : .opacity)
        } else {
            RidePanel(store: store, address: { sheet = .address($0) }, pay: { sheet = .payment }, wishes: { sheet = .preferences }, details: { sheet = .fare($0) }, review: { if let review = store.makeReview() { sheet = .review(review) } }, home: returnHome,
                      compact: panelSelection == RidePanelPosition.compact.detent,
                      expand: { setPanel(dynamicType.isAccessibilitySize ? .full : .expanded) })
                .transition(reduceMotion ? .identity : .opacity.combined(with: .offset(y: 12)))
        }
    }

    @ViewBuilder private func destination(for item: HomeSheet) -> some View {
        switch item {
        case .confirmDestination(let pin):
            if let connection = store.connection {
                SpectorPinPicker(connection: connection, service: store.mapService, pickup: false,
                                 start: pin.point, source: pin, enabled: store.canEditTripOptions && store.isHome) { chosen in
                    guard sheet?.id == item.id, deferredChoice == nil else { return }
                    if let issue = prepare(HomeChoice(place: chosen)) { store.errorKey = issue.titleKey }
                    sheet = nil
                }
            }
        case .choose(let category):
            AddressSearchView(store: store, location: location, target: .destination,
                              customTitle: category.flatMap { $0 == .airport ? nil : $0.titleKey },
                              airportMode: category == .airport) { place in
                prepare(HomeChoice(place: place, category: category))
            }
            .presentationDetents([.large])
            .presentationDragIndicator(.visible)
            .presentationBackground(Color(uiColor: .systemGroupedBackground))
            .homeZoom(category, in: cardSpace, reduced: reduceMotion)
        case .shortcut(let slot, let rideNow):
            AddressSearchView(store: store, location: location, target: .destination,
                              customTitle: slot.titleKey) { place in
                if rideNow, let error = prepare(HomeChoice(place: place)) { return error }
                store.updateShortcut(slot, place: place)
                return nil
            }
            .presentationDetents([.large])
            .presentationDragIndicator(.visible)
        case .plans:
            PlanSheet(store: store, location: location)
                .presentationDetents([.large]).presentationDragIndicator(.visible)
                .presentationBackground(Color(uiColor: .systemGroupedBackground))
        case .address(let target):
            AddressSearchView(store: store, location: location, target: target)
                .presentationDragIndicator(.visible)
        case .payment:
            PaymentPicker(store: store).presentationDetents([.medium, .large]).presentationDragIndicator(.visible).presentationBackground(Color.spectorSurface)
        case .preferences:
            RidePreferencesView(store: store).presentationDetents([.medium, .large]).presentationDragIndicator(.visible).presentationBackground(Color.spectorSurface)
        case .taxi(let transfer):
            AtlasTaxiReview(store: store, location: location, transfer: transfer) { sheet = nil }
                .presentationDetents([.large])
        case .localAtlas:
            // Read-only atlas. No booking handoff, account mutation or
            // substitution for the operator's route or pickup authorization.
            SpectorAtlasBrowser(preferred: store.connection?.release.manifest.region_policy?.region_id
                                 ?? store.connection?.release.manifest.source.region)
                .presentationDetents([.large])
        case .atlas:
            let review = NavigatorTaxiReview(store: store, location: location, transfer: $atlasTransfer,
                                             unavailable: $transferUnavailable) {
                if case .atlas? = sheet { sheet = nil }
            }
            SpectorAtlasBrowser(preferred: store.connection?.release.manifest.region_policy?.region_id
                                 ?? store.connection?.release.manifest.source.region, taxiReview: review) { intent in
                guard case .atlas? = sheet, atlasTransfer == nil else { return }
                guard let transfer = store.beginTaxiTransfer(intent) else {
                    transferUnavailable = true
                    return
                }
                atlasTransfer = transfer
            }
        case .connection:
            ProfileView(store: store, location: location, initialDestination: .diagnostics)
                .presentationDetents([.large])
                .presentationDragIndicator(.visible)
                .presentationBackground(Color.spectorSurface)
        case .profile:
            ProfileView(store: store, location: location)
                .presentationDetents([.large])
                .presentationDragIndicator(.visible)
                .presentationBackground(Color(uiColor: .systemGroupedBackground))
        case .fare(let fare):
            FareDetailView(store: store, fare: fare)
                .presentationDetents([.large]).presentationDragIndicator(.visible).presentationBackground(Color.spectorSurface)
        case .review(let review):
            BookingReviewView(store: store, initialReview: review)
                .presentationDetents([.large])
                .presentationDragIndicator(.visible)
                .presentationBackground(Color.spectorSurface)
        case .safety:
            SafetyView(store: store).presentationDetents([.medium, .large]).presentationDragIndicator(.visible).presentationBackground(Color(uiColor: .systemGroupedBackground))
        }
    }

    private var header: some View {
        VStack(spacing: 7) {
            HStack(spacing: 12) {
                VStack(alignment: .leading, spacing: 3) {
                    SpectorBrand()
                    if store.isConnected {
                        Text(verbatim: SpectorCopy.text("backend.sandbox", locale: copyLocale))
                            .font(.caption2.weight(.semibold))
                    }
                }
                Spacer(minLength: 8)
                if let connection = store.connection {
                    PassengerAppearanceMenu(release: connection.release, handoff: $appleRequest,
                                            showsPreview: false, appleSelected: provider == .apple)
                }
                if store.isConnected && store.isHome && !store.hasExpiredPairing {
                    MapRoundButton(icon: "mappin.and.ellipse", label: "address.pickup") { sheet = .address(.pickup) }
                }
                MapRoundButton(icon: "person.crop.circle.fill", label: "profile.settings", initials: appPreferences.initials, avatar: appPreferences.avatar) {
                    sheet = .profile
                }
                .accessibilityIdentifier("settings.open")
            }
            if store.connection != nil {
                PassengerMapSwitch(provider: mapBinding)
            }
            if !store.isHome {
                HStack(spacing: 8) {
                    Spacer(minLength: 0)
                    MapGlassControls {
                        HStack(spacing: 8) {
                            if store.visibleVehicle() != nil {
                                MapRoundButton(icon: "car.fill", label: "map.showVehicle") {
                                    if store.focusOnVehicle() { selectionHaptic() }
                                }
                                .accessibilityIdentifier("active.focusVehicle")
                            }
                            locationButton
                            MapRoundButton(icon: "arrow.up.left.and.arrow.down.right", label: "map.route") {
                                withAnimation(SpectorMotion.panel(reduceMotion: reduceMotion)) { store.centerOnDraft() }
                            }
                        }
                    }
                }
                .transition(.opacity)
            }
        }
    }

}

/// Only this control and the renderer subscribe to camera gestures. Restoring the
/// chosen pickup must never require permission to read the device location.
@MainActor
private struct HomeReturnButton: View {
    @ObservedObject var viewport: RideViewport
    let recenter: () -> Void
    @Environment(\.accessibilityReduceMotion) private var reduced

    var body: some View {
        Group {
            if viewport.nativeMoved {
                MapRoundButton(icon: "mappin.and.ellipse", label: "home.recenter") {
                    withAnimation(SpectorMotion.panel(reduceMotion: reduced)) { recenter() }
                }
                .accessibilityIdentifier("home.recenter")
                .transition(.opacity)
            }
        }
        .animation(SpectorMotion.reveal(reduceMotion: reduced), value: viewport.nativeMoved)
    }
}
