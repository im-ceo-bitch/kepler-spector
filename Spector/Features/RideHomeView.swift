import SwiftUI
import MapKit
import CoreLocation
import Combine

private enum HomeSheet: Identifiable {
    case address(AddressTarget), payment, preferences, profile, fare(FareClass), review(BookingReview), safety
    var id: String { switch self { case .address(let target): return "address-\(target)"; case .payment: return "payment"; case .preferences: return "preferences"; case .profile: return "profile"; case .fare(let fare): return "fare-\(fare.rawValue)"; case .review(let review): return "review-\(review.quote.id)"; case .safety: return "safety" } }
}

@MainActor
struct RideHomeView: View {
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
        return RideActivitySnapshot(ride: ride, demo: store.isDemo, language: appPreferences.language.rawValue,
                                    eta: store.eta, verified: store.confirmedAt ?? ride.createdAt)
    }

    private func syncActivity() {
        guard store.ready else { return }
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

    var body: some View {
        GeometryReader { geometry in
            ZStack(alignment: .top) {
                PassengerMap(store: store, viewport: store.viewport, location: location, mapScope: mapScope)
                    .safeAreaInset(edge: .bottom, spacing: 0) {
                        // Reserve the settled panel height so route content and
                        // native map attribution are not intended to sit below it.
                        Color.clear
                            .frame(height: ridePanelVisible ? min(panelHeight > 0 ? panelHeight : geometry.size.height * 0.61, max(0, geometry.size.height - 120)) : 0)
                            .allowsHitTesting(false)
                            .accessibilityHidden(true)
                    }
                    .ignoresSafeArea(edges: .top)
                // Extend the blur behind the status bar without moving the
                // actual controls out of their safe-area layout.
                ProgressiveMapBlur()
                    .frame(height: geometry.safeAreaInsets.top + (reduceTransparency ? 110 : 174))
                    .offset(y: -geometry.safeAreaInsets.top)

                header
                    .padding(.horizontal, 16)
                    .padding(.top, 7)
                    .environment(\.layoutDirection, .leftToRight)
            }
        }
        .task { await store.start() }
        .task(id: scenePhase == .active ? store.observedRideID : nil) {
            if scenePhase == .active, let id = store.observedRideID { await store.observeStatus(id: id) }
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
        .onChange(of: scenePhase) { _, phase in
            syncActivity()
            if phase == .active && store.ready { store.refreshIfExpired() }
        }
        .onReceive(location.$location) { value in
            guard centeringOnUser, let value else { return }
            centeringOnUser = false
            if sheet == nil {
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
            if destination != nil && panelSelection == RidePanelPosition.compact.detent {
                setPanel(.expanded)
            }
        }
        // Nested sheets are hosted by the persistent ride sheet, avoiding
        // competing presentations from the map's underlying controller.
        .sheet(isPresented: $ridePanelVisible) {
            NativeRidePresentation(selection: $panelSelection, measuredHeight: $panelHeight) {
                Group { ridePanel }
                    .animation(SpectorMotion.reveal(reduceMotion: reduceMotion), value: store.ride?.id)
                    .alert("location.title", isPresented: $locationAlert) {
                        Button("common.ok", role: .cancel) { location.clearError() }
                    } message: { Text(LocalizedStringKey(location.errorKey ?? "location.unavailable")) }
                    .alert("common.error", isPresented: Binding(get: { store.errorKey != nil }, set: { if !$0 { store.errorKey = nil } })) {
                        Button("common.ok", role: .cancel) { store.errorKey = nil }
                    } message: { Text(LocalizedStringKey(store.errorKey ?? "error.serviceUnavailable")) }
                    .sheet(item: $sheet) { item in
                        destination(for: item)
                    }
            }
        }
    }

    private func setPanel(_ position: RidePanelPosition) {
        guard panelSelection != position.detent else { return }
        withAnimation(SpectorMotion.panel(reduceMotion: reduceMotion)) {
            panelSelection = position.detent
        }
    }

    @ViewBuilder private var ridePanel: some View {
        if store.recoveryFailed {
            VStack(spacing: 12) {
                Text("active.restoreError").multilineTextAlignment(.center)
                Button("common.retry") { Task { await store.start() } }.frame(minHeight: 44)
            }.padding()
        } else if !store.ready {
            ProgressView()
        } else if store.ride != nil {
            ActiveRidePanel(store: store, compact: panelSelection == RidePanelPosition.compact.detent,
                            expand: { setPanel(dynamicType.isAccessibilitySize ? .full : .expanded) },
                            liveFailed: live.startFailed, onRetryLive: syncActivity,
                            onSafety: { sheet = .safety })
        } else {
            RidePanel(store: store, address: { sheet = .address($0) }, pay: { sheet = .payment }, wishes: { sheet = .preferences }, details: { sheet = .fare($0) }, review: { if let review = store.makeReview() { sheet = .review(review) } })
        }
    }

    @ViewBuilder private func destination(for item: HomeSheet) -> some View {
        switch item {
        case .address(let target):
            AddressSearchView(store: store, location: location, target: target)
                .presentationDragIndicator(.visible)
        case .payment:
            PaymentPicker(store: store).presentationDetents([.medium, .large]).presentationDragIndicator(.visible).presentationBackground(Color.spectorSurface)
        case .preferences:
            RidePreferencesView(store: store).presentationDetents([.medium, .large]).presentationDragIndicator(.visible).presentationBackground(Color.spectorSurface)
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
                SpectorBrand()
                Spacer(minLength: 8)
                MapRoundButton(icon: "person.crop.circle.fill", label: "profile.settings", initials: appPreferences.initials, avatar: appPreferences.avatar) {
                    sheet = .profile
                }
                .accessibilityIdentifier("settings.open")
            }
            HStack(spacing: 8) {
                // Scoped, explicitly placed MapKit controls cannot compete
                // with the app's own profile button for the same corner.
                MapCompass(scope: mapScope)
                MapScaleView(scope: mapScope)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .allowsHitTesting(false)
                Spacer(minLength: 0)
                MapGlassControls {
                    HStack(spacing: 8) {
                        MapRoundButton(icon: store.satellite ? "map" : "square.3.layers.3d", label: "map.layers") {
                            store.satellite.toggle()
                            selectionHaptic()
                        }
                        MapRoundButton(icon: "location.fill", label: "map.locate") {
                            centeringOnUser = true
                            location.request()
                        }
                        .overlay(alignment: .topTrailing) {
                            if location.isRequesting {
                                ProgressView()
                                    .controlSize(.mini)
                                    .padding(4)
                                    .background(Color.spectorSurface, in: Circle())
                                    .allowsHitTesting(false)
                            }
                        }
                        MapRoundButton(icon: "arrow.up.left.and.arrow.down.right", label: "map.route") {
                            withAnimation(SpectorMotion.panel(reduceMotion: reduceMotion)) { store.centerOnDraft() }
                        }
                    }
                }
            }
        }
    }

}

@MainActor
private struct PassengerMap: View {
    @ObservedObject var store: TripStore
    @ObservedObject var viewport: RideViewport
    @ObservedObject var location: LocationProvider
    let mapScope: Namespace.ID
    @State private var expiredFix: Date?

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
            Annotation("map.pickup", coordinate: store.draft.pickup.point.coordinate, anchor: .bottom) {
                VStack(spacing: 4) {
                    if let quote = store.selectedQuote, store.ride == nil {
                        HStack(spacing: 4) { Text("map.pickup"); Text(verbatim: "\(quote.pickupMinutes)"); Text("common.min") }
                            .font(.caption.weight(.semibold)).foregroundStyle(.primary)
                            .padding(.horizontal, 10).padding(.vertical, 7).background(.regularMaterial, in: Capsule())
                    }
                    Image(systemName: "circle.inset.filled").font(.system(size: 22, weight: .semibold))
                        .foregroundStyle(.black).padding(5).background(.white, in: Circle()).shadow(radius: 3)
                }
            }
            ForEach(Array(store.draft.stops.enumerated()), id: \.offset) { index, place in
                Annotation("map.stop", coordinate: place.point.coordinate) {
                    Text(verbatim: "\(index + 1)").font(.caption.bold()).padding(8).foregroundStyle(.white).background(.black, in: Circle())
                }
            }
            if let destination = store.draft.destination {
                Annotation("map.destination", coordinate: destination.point.coordinate, anchor: .bottom) {
                    VStack(spacing: 4) {
                        if let route = store.route, store.ride == nil { HStack(spacing: 4) { Text(verbatim: "\(route.minutes)"); Text("common.min") }.font(.caption.weight(.semibold)).padding(.horizontal, 10).padding(.vertical, 7).background(.regularMaterial, in: Capsule()) }
                        Image(systemName: "flag.fill").font(.system(size: 16, weight: .semibold)).foregroundStyle(.white).padding(10).background(.black, in: RoundedRectangle(cornerRadius: 10))
                    }
                }
            }
            if let ride = store.ride, !ride.phase.isTerminal,
               let telemetry = ride.telemetry, telemetry.recordedAt != expiredFix,
               let point = telemetry.freshPoint(at: Date()) {
                Annotation("active.vehicle", coordinate: point.coordinate) {
                    Image(systemName: "car.fill")
                        .font(.headline).foregroundStyle(.white)
                        .frame(width: 40, height: 40).background(.black, in: Circle())
                        .overlay(Circle().strokeBorder(.white, lineWidth: 2))
                }
            }
            if store.isDemo && store.ride == nil {
                ForEach(Array(demoVehicles.enumerated()), id: \.offset) { _, point in
                    Annotation("map.demoVehicle", coordinate: point.coordinate) {
                        Image(systemName: "car.fill").font(.system(size: 14, weight: .semibold))
                            .foregroundStyle(.black).padding(6).background(.white, in: RoundedRectangle(cornerRadius: 8)).shadow(color: .black.opacity(0.16), radius: 3)
                    }
                }
            }
            if let fix = location.location { Annotation("location.title", coordinate: fix.coordinate) { Image(systemName: "location.circle.fill").font(.system(size: 27)).foregroundStyle(.blue).background(.white, in: Circle()) } }
        }
        .mapStyle(store.satellite ? .imagery(elevation: .realistic) : .standard(elevation: .realistic, pointsOfInterest: .excludingAll))
        .mapControls { }
        .accessibilityIdentifier("ride.map")
        .task(id: store.ride?.telemetry?.recordedAt) {
            guard let data = store.ride?.telemetry else { return }
            let remaining = min(90, max(0, data.validUntil.timeIntervalSinceNow))
            do {
                try await Task.sleep(for: .seconds(remaining))
                try Task.checkCancellation()
                expiredFix = data.recordedAt
            } catch { }
        }
    }
}
