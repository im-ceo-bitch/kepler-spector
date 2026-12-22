import SwiftUI
import MapKit
import CoreLocation
import Combine

public enum AddressTarget: Hashable { case pickup, destination, newStop, stop(Int), saved }
private enum HomeSheet: Identifiable {
    case address(AddressTarget), payment, preferences, profile, fare(FareClass), safety
    var id: String { switch self { case .address(let target): return "address-\(target)"; case .payment: return "payment"; case .preferences: return "preferences"; case .profile: return "profile"; case .fare(let fare): return "fare-\(fare.rawValue)"; case .safety: return "safety" } }
}

@MainActor
struct RideHomeView: View {
    @ObservedObject var store: TripStore
    @ObservedObject var location: LocationProvider
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Namespace private var mapScope
    @Environment(\.scenePhase) private var scenePhase
    @State private var sheet: HomeSheet?
    @State private var locationAlert = false

    var body: some View {
        GeometryReader { geometry in
            ZStack(alignment: .top) {
                rideMap
                    .safeAreaInset(edge: .bottom, spacing: 0) {
                        VStack(spacing: 0) {
                            if store.ride != nil {
                                ActiveRidePanel(store: store, onSafety: { sheet = .safety })
                            } else {
                                RidePanel(store: store, address: { sheet = .address($0) }, pay: { sheet = .payment }, wishes: { sheet = .preferences }, details: { sheet = .fare($0) })
                            }
                        }
                        .frame(maxHeight: store.panelExpanded || store.ride != nil ? min(geometry.size.height * 0.68, 540) : 120)
                        .padding(.horizontal, 8).padding(.bottom, 3)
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
            }
        }
        .task { store.start() }
        .onReceive(Timer.publish(every: 30, on: .main, in: .common).autoconnect()) { _ in store.refreshIfExpired() }
        .onChange(of: scenePhase) { _, phase in if phase == .active { store.refreshIfExpired() } }
        .onReceive(location.$location) { value in if let value { store.focusOnLocation(value) } }
        .onReceive(location.$errorKey) { value in if value != nil { locationAlert = true } }
        .alert("location.title", isPresented: $locationAlert) { Button("common.ok", role: .cancel) {} } message: { Text(LocalizedStringKey(location.errorKey ?? "location.unavailable")) }
        .alert("common.error", isPresented: Binding(get: { store.errorKey != nil }, set: { if !$0 { store.errorKey = nil } })) { Button("common.ok", role: .cancel) { store.errorKey = nil } } message: { Text(LocalizedStringKey(store.errorKey ?? "error.serviceUnavailable")) }
        .sheet(item: $sheet) { item in
            switch item {
            case .address(let target):
                AddressSearchView(store: store, location: location, target: target).presentationDragIndicator(.visible)
            case .payment:
                PaymentPicker(store: store).presentationDetents([.medium, .large]).presentationDragIndicator(.visible)
            case .preferences:
                RidePreferencesView(store: store).presentationDetents([.medium, .large]).presentationDragIndicator(.visible)
            case .profile:
                ProfileView(store: store).presentationDragIndicator(.visible)
            case .fare(let fare):
                FareDetailView(fare: fare, quote: store.quotes.first(where: { $0.fare == fare })).presentationDetents([.medium, .large]).presentationDragIndicator(.visible)
            case .safety:
                SafetyView(ride: store.ride).presentationDetents([.medium, .large]).presentationDragIndicator(.visible)
            }
        }
    }

    private var header: some View {
        VStack(spacing: 7) {
            HStack(spacing: 12) {
                SpectorBrand()
                Spacer(minLength: 8)
                MapRoundButton(icon: "person.crop.circle.fill", label: "profile.title") {
                    sheet = .profile
                }
            }
            HStack(spacing: 8) {
                // Scoped, explicitly placed MapKit controls cannot compete
                // with the app's own profile button for the same corner.
                MapCompass(scope: mapScope)
                MapScaleView(scope: mapScope)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .allowsHitTesting(false)
                Spacer(minLength: 0)
                MapRoundButton(icon: store.satellite ? "map" : "square.3.layers.3d", label: "map.layers") {
                    store.satellite.toggle()
                    selectionHaptic()
                }
                MapRoundButton(icon: "location.fill", label: "map.locate") {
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
                    store.centerOnDraft()
                }
            }
        }
    }

    private var demoVehicles: [GeoPoint] {
        let p = store.draft.pickup.point
        return [(-0.005, 0.004), (0.007, -0.006), (0.003, 0.009)].map { GeoPoint(latitude: p.latitude + $0.0, longitude: p.longitude + $0.1) }.filter(\.isValid)
    }
    private var rideMap: some View {
        Map(position: $store.camera, interactionModes: .all, scope: mapScope) {
            if let route = store.route, route.coordinates.count > 1 {
                MapPolyline(coordinates: route.coordinates.map(\.coordinate)).stroke(Color.white.opacity(0.9), lineWidth: 9)
                MapPolyline(coordinates: route.coordinates.map(\.coordinate)).stroke(Color.black.opacity(0.85), lineWidth: 5)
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
                        if let route = store.route { HStack(spacing: 4) { Text(verbatim: "\(route.minutes)"); Text("common.min") }.font(.caption.weight(.semibold)).padding(.horizontal, 10).padding(.vertical, 7).background(.regularMaterial, in: Capsule()) }
                        Image(systemName: "flag.fill").font(.system(size: 16, weight: .semibold)).foregroundStyle(.white).padding(10).background(.black, in: RoundedRectangle(cornerRadius: 10))
                    }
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
    }
}
