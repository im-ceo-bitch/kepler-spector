import SwiftUI
import MapKit
import CoreLocation
import Combine
import Network
import UIKit

private enum HomeSheet: Identifiable {
    case address(AddressTarget), payment, preferences, profile, fare(FareClass), review(BookingReview), safety
    case choose(HomeCategory?), shortcut(HomeShortcut, Bool), plans, connection
    case confirmDestination(RidePlace), atlas
    var id: String {
        switch self {
        case .address(let target): return "address-\(target)"
        case .confirmDestination(let pin): return "confirm-destination-\(pin.id)"
        case .payment: return "payment"
        case .preferences: return "preferences"
        case .profile: return "profile"
        case .connection: return "connection"
        case .atlas: return "atlas"
        case .fare(let fare): return "fare-\(fare.rawValue)"
        case .review(let review): return "review-\(review.quote.id)"
        case .safety: return "safety"
        case .choose(let category): return category?.identifier ?? "destination"
        case .shortcut(let slot, _): return "shortcut-\(slot.rawValue)"
        case .plans: return "plans"
        }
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
    @State private var ridePanelVisible = false
    @State private var panelSelection = RidePanelPosition.expanded.detent
    @State private var panelHeight: CGFloat = 0
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Namespace private var mapScope
    @Namespace private var cardSpace
    @StateObject private var artwork = HomeArtwork()
    @State private var deferredChoice: HomeChoice?
    @State private var removeRoute = false
    @Environment(\.scenePhase) private var scenePhase
    @State private var sheet: HomeSheet?
    @State private var locationAlert = false
    @State private var centeringOnUser = false
    @StateObject private var live = RideActivityCoordinator()
    @AppStorage("spector.liveActivity") private var wantsLiveActivity = true
    @State private var pendingRideLink: UUID?
    @Environment(\.dynamicTypeSize) private var dynamicType

    private var snapshot: RideActivitySnapshot? {
        guard let ride = store.ride else { return nil }
        return RideActivitySnapshot(ride: ride, demo: store.isSandbox, language: appPreferences.language.rawValue,
                                    eta: store.eta, verified: store.activityVerifiedAt ?? ride.createdAt, remote: store.isConnected,
                                    remoteUncertain: store.isConnected && (store.statusFailed || store.hasExpiredPairing || store.connectionChangePending),
                                    predictionDeadline: store.predictionDeadline)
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
                            release: connection.release, viewportInsets: store.ride == nil ? .zero :
                                UIEdgeInsets(top: 110 + geometry.safeAreaInsets.top, left: 0,
                                             bottom: covered.rounded() + geometry.safeAreaInsets.bottom, right: 0))
                    } else {
                        #if DEBUG
                        if store.isDemo {
                            PassengerMap(store: store, viewport: store.viewport, location: location, mapScope: mapScope) {
                                if store.ready, sheet == nil { sheet = .address(.pickup) }
                            }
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
                    .environment(\.layoutDirection, .leftToRight)
            }
            .overlay(alignment: .bottomTrailing) {
                if store.isHome && ridePanelVisible && panelSelection != .large {
                    MapGlassControls {
                        HStack(spacing: 8) {
                            if store.connection != nil {
                                MapRoundButton(icon: "map", label: "atlas.title") { sheet = .atlas }
                                    .accessibilityIdentifier("home.atlas")
                            }
                            HomeReturnButton(viewport: store.viewport, recenter: store.centerOnDraft)
                            locationButton
                        }
                    }
                        .padding(.trailing, 15)
                        .padding(.bottom, covered + 18)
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
                if dynamicType.isAccessibilitySize { panelSelection = RidePanelPosition.full.detent }
                ridePanelVisible = true
            }
        }
        .onChange(of: store.ride?.id) { _, _ in
            setPanel(dynamicType.isAccessibilitySize ? .full : .expanded)
        }
        .onChange(of: dynamicType) { _, size in
            if size.isAccessibilitySize { setPanel(.full) }
        }
        .onChange(of: store.draft.destination) { _, destination in
            if !dynamicType.isAccessibilitySize { setPanel(.expanded) }
        }
        // Nested sheets are hosted by the persistent ride sheet, avoiding
        // competing presentations from the map's underlying controller.
        .sheet(isPresented: $ridePanelVisible) {
            NativeRidePresentation(selection: $panelSelection, measuredHeight: $panelHeight, home: store.isHome) {
                ZStack { ridePanel }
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
                    .sheet(item: $sheet, onDismiss: applyChoice) { item in
                        destination(for: item)
                    }
            }
        }
    }

    /// Keep the zoom source alive until the OS has finished dismissing search.
    private func applyChoice() {
        guard let next = deferredChoice else { return }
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
        if let connection = store.connection, connection.maps06Enabled || place.directedStop != nil {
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
                    Button { sheet = .connection } label: {
                        TripCapsuleLabel(title: "backend.openConnection", symbol: "server.rack")
                    }.buttonStyle(SpectorPressStyle())
                }
            }.padding()
        } else if !store.ready {
            ProgressView()
        } else if store.ride != nil {
            ActiveRidePanel(store: store, compact: panelSelection == RidePanelPosition.compact.detent,
                            expand: { setPanel(dynamicType.isAccessibilitySize ? .full : .expanded) },
                            liveFailed: live.startFailed, onRetryLive: syncActivity,
                            onSafety: { sheet = .safety })
        } else if store.needsHistoryRetry {
            LocalDataNotice(store: store).padding(SpectorDesign.Space.page)
        } else if store.isHome {
            HomePanel(store: store, artwork: artwork, namespace: cardSpace, destination: showDestinations,
                      plan: { sheet = .plans },
                      shortcut: { slot, use in sheet = .shortcut(slot, use) }, quickRide: quickRide)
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
        case .atlas:
            SpectorAtlasBrowser(preferred: store.connection?.release.manifest.source.region)
                .presentationDetents([.large])
                .presentationDragIndicator(.visible)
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
                if store.isConnected && store.isHome && !store.hasExpiredPairing {
                    MapRoundButton(icon: "mappin.and.ellipse", label: "address.pickup") { sheet = .address(.pickup) }
                }
                MapRoundButton(icon: "person.crop.circle.fill", label: "profile.settings", initials: appPreferences.initials, avatar: appPreferences.avatar) {
                    sheet = .profile
                }
                .accessibilityIdentifier("settings.open")
            }
            if !store.isHome {
                HStack(spacing: 8) {
                    #if DEBUG
                    if !store.isConnected {
                        MapCompass(scope: mapScope)
                        MapScaleView(scope: mapScope)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .allowsHitTesting(false)
                    }
                    #endif
                    Spacer(minLength: 0)
                    MapGlassControls {
                        HStack(spacing: 8) {
                            #if DEBUG
                            if !store.isConnected {
                                MapRoundButton(icon: store.satellite ? "map" : "square.3.layers.3d", label: "map.layers") {
                                    store.satellite.toggle()
                                    selectionHaptic()
                                }
                            }
                            #endif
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

/// Only this control and MapKit subscribe to camera gestures. Restoring the
/// chosen pickup must never require permission to read the device location.
@MainActor
private struct HomeReturnButton: View {
    @ObservedObject var viewport: RideViewport
    let recenter: () -> Void
    @Environment(\.accessibilityReduceMotion) private var reduced

    var body: some View {
        Group {
            if viewport.camera.positionedByUser || viewport.nativeMoved {
                MapRoundButton(icon: "mappin.and.ellipse", label: "home.recenter") {
                    withAnimation(SpectorMotion.panel(reduceMotion: reduced)) { recenter() }
                }
                .accessibilityIdentifier("home.recenter")
                .transition(.opacity)
            }
        }
        .animation(SpectorMotion.reveal(reduceMotion: reduced), value: viewport.camera.positionedByUser || viewport.nativeMoved)
    }
}

#if DEBUG
@MainActor
private struct PassengerMap: View {
    @Environment(\.locale) private var copyLocale
    @ObservedObject var store: TripStore
    @ObservedObject var viewport: RideViewport
    @ObservedObject var location: LocationProvider
    let mapScope: Namespace.ID
    let editPickup: () -> Void
    @State private var expiredFix: Date?
    @State private var expiredLocation: Date?

    private var demoVehicles: [GeoPoint] {
        let p = store.draft.pickup.point
        return [(-0.005, 0.004), (0.007, -0.006), (0.003, 0.009)].map { GeoPoint(latitude: p.latitude + $0.0, longitude: p.longitude + $0.1) }.filter(\.isValid)
    }
    var body: some View {
        Map(position: $viewport.camera, interactionModes: .all, scope: mapScope) {
            if let line = store.routeLine {
                MapPolyline(line).stroke(Color.white.opacity(0.9), lineWidth: 9)
                MapPolyline(line).stroke(Color.black.opacity(0.85), lineWidth: 5)
            }
            if store.isHome {
                Annotation(SpectorCopy.text("map.pickup", locale: copyLocale), coordinate: store.draft.pickup.point.coordinate, anchor: .bottom) {
                    PickupBeacon(name: store.draft.pickup.name, minutes: store.homeMinutes, edit: editPickup)
                }
            } else {
                Annotation(SpectorCopy.text("map.pickup", locale: copyLocale), coordinate: store.draft.pickup.point.coordinate, anchor: .bottom) {
                    VStack(spacing: 4) {
                        if let quote = store.selectedQuote, store.ride == nil {
                            HStack(spacing: 4) { Text(verbatim: SpectorCopy.text("map.pickup", locale: copyLocale)); Text(verbatim: "\(quote.pickupMinutes)"); Text(verbatim: SpectorCopy.text("common.min", locale: copyLocale)) }
                                .font(.caption.weight(.semibold)).foregroundStyle(.primary)
                                .padding(.horizontal, 10).padding(.vertical, 7).background(.regularMaterial, in: Capsule())
                        }
                        Image(systemName: "circle.inset.filled").font(.system(size: 22, weight: .semibold))
                            .foregroundStyle(.black).padding(5).background(.white, in: Circle()).shadow(radius: 3)
                    }
                }
            }
            ForEach(Array(store.draft.stops.enumerated()), id: \.offset) { index, place in
                Annotation(SpectorCopy.text("map.stop", locale: copyLocale), coordinate: place.point.coordinate) {
                    Text(verbatim: "\(index + 1)").font(.caption.bold()).padding(8).foregroundStyle(.white).background(.black, in: Circle())
                }
            }
            if let destination = store.draft.destination {
                Annotation(SpectorCopy.text("map.destination", locale: copyLocale), coordinate: destination.point.coordinate, anchor: .bottom) {
                    VStack(spacing: 4) {
                        if let route = store.route, store.ride == nil { HStack(spacing: 4) { Text(verbatim: "\(route.minutes)"); Text(verbatim: SpectorCopy.text("common.min", locale: copyLocale)) }.font(.caption.weight(.semibold)).padding(.horizontal, 10).padding(.vertical, 7).background(.regularMaterial, in: Capsule()) }
                        Image(systemName: "flag.fill").font(.system(size: 16, weight: .semibold)).foregroundStyle(.white).padding(10).background(.black, in: SpectorDesign.card(SpectorDesign.Radius.mapGlyph))
                    }
                }
            }
            if let ride = store.ride, !ride.phase.isTerminal,
               let telemetry = ride.telemetry, telemetry.recordedAt != expiredFix,
               let point = telemetry.freshPoint(at: Date()) {
                Annotation(SpectorCopy.text("active.vehicle", locale: copyLocale), coordinate: point.coordinate) {
                    Image(systemName: "car.fill")
                        .font(.headline).foregroundStyle(.white)
                        .frame(width: 40, height: 40).background(.black, in: Circle())
                        .overlay(Circle().strokeBorder(.white, lineWidth: 2))
                }
            }
            if store.isDemo && store.ride == nil {
                ForEach(Array(demoVehicles.enumerated()), id: \.offset) { _, point in
                    Annotation(SpectorCopy.text("map.demoVehicle", locale: copyLocale), coordinate: point.coordinate) {
                        Image(systemName: "car.fill").font(.system(size: 14, weight: .semibold))
                            .foregroundStyle(.black).padding(6).background(.white, in: SpectorDesign.card(SpectorDesign.Radius.mapGlyph)).shadow(color: .black.opacity(0.16), radius: 3)
                    }
                }
            }
            if let fix = location.freshLocation(), expiredLocation != fix.timestamp { Annotation(SpectorCopy.text("location.title", locale: copyLocale), coordinate: fix.coordinate) { Image(systemName: "location.circle.fill").font(.system(size: 27)).foregroundStyle(.blue).background(.white, in: Circle()) } }
        }
        .mapStyle(store.satellite ? .imagery(elevation: .realistic) : .standard(elevation: .realistic, pointsOfInterest: .excludingAll))
        .mapControls { }
        .accessibilityIdentifier("ride.map")
        .task(id: location.location?.timestamp) {
            expiredLocation = nil
            guard let fix = location.location else { return }
            let remaining = min(LocationProvider.maximumFixAge, max(0, fix.timestamp.addingTimeInterval(LocationProvider.maximumFixAge).timeIntervalSinceNow))
            do {
                try await Task.sleep(for: .seconds(remaining))
                try Task.checkCancellation()
                expiredLocation = fix.timestamp
            } catch {}
        }
        .task(id: store.ride?.telemetry?.recordedAt) {
            guard let data = store.ride?.telemetry else { return }
            let remaining = min(RideTelemetry.maximumAge, max(0, data.validUntil.timeIntervalSinceNow))
            do {
                try await Task.sleep(for: .seconds(remaining))
                try Task.checkCancellation()
                expiredFix = data.recordedAt
            } catch { }
        }
    }
}
#endif
