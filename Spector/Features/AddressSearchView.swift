import SwiftUI
import MapKit
import CoreLocation

@MainActor
struct AddressSearchView: View {
    @ObservedObject var store: TripStore
    @ObservedObject var location: LocationProvider
    let target: AddressTarget
    @Environment(\.dismiss) private var dismiss
    @Environment(\.locale) private var locale
    @State private var query = ""
    @State private var results: [RidePlace] = []
    @State private var searching = false
    @State private var failed = false
    @State private var pinPicker = false
    @State private var waitingForLocation = false

    private var title: LocalizedStringKey {
        switch target { case .pickup: return "address.pickup"; case .destination: return "address.destination"; case .newStop, .stop: return "address.stop"; case .saved: return "profile.saved" }
    }
    var body: some View {
        NavigationStack {
            List {
                Section {
                    HStack(spacing: 9) {
                        Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
                        TextField("address.search", text: $query).textInputAutocapitalization(.words).autocorrectionDisabled()
                        if !query.isEmpty { Button { query = "" } label: { Image(systemName: "xmark.circle.fill").foregroundStyle(.secondary) }.buttonStyle(.plain).accessibilityLabel(Text("common.clear")) }
                    }.frame(minHeight: 44)
                    Button { pinPicker = true } label: { SectionRow(icon: "map", title: "address.mapPick") }
                    if target == .destination, store.draft.destination != nil { Button(role: .destructive) { store.clearDestination(); dismiss() } label: { SectionRow(icon: "xmark.circle", title: "address.clearDestination") } }
                    Button { waitingForLocation = true; location.request() } label: { SectionRow(icon: "location.fill", title: "location.title") }.disabled(location.isRequesting)
                    if waitingForLocation && location.isRequesting { ProgressView() }
                    if let error = location.errorKey, !location.isRequesting { Text(LocalizedStringKey(error)).font(.footnote).foregroundStyle(.secondary) }
                }
                if query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    if !store.savedPlaces.isEmpty { Section("profile.saved") { ForEach(store.savedPlaces) { place in placeRow(place) } } }
                    Section("address.examples") { ForEach(RidePlace.examples) { place in placeRow(place) } }
                } else {
                    Section("address.results") {
                        if searching { ProgressView() }
                        else if failed { Text("address.searchUnavailable").foregroundStyle(.secondary) }
                        else if results.isEmpty { Text("address.noResults").foregroundStyle(.secondary) }
                        ForEach(results) { place in placeRow(place) }
                    }
                }
            }
            .listStyle(.insetGrouped)
            .navigationTitle(title).navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("common.close") { dismiss() } } }
            .task(id: query) {
                let input = query.trimmingCharacters(in: .whitespacesAndNewlines)
                guard input.count >= 2 else { results = []; searching = false; failed = false; return }
                searching = true; failed = false; results = []
                do {
                    try await Task.sleep(nanoseconds: 350_000_000)
                    let values = try await store.mapService.search(input, nearby: store.draft.pickup.point)
                    guard !Task.isCancelled, query.trimmingCharacters(in: .whitespacesAndNewlines) == input else { return }
                    results = values; searching = false
                } catch {
                    guard !Task.isCancelled, query.trimmingCharacters(in: .whitespacesAndNewlines) == input else { return }
                    results = []; searching = false; failed = true
                }
            }
            .onReceive(location.$location) { value in
                guard waitingForLocation, let value else { return }; waitingForLocation = false
                select(RidePlace(name: String(localized: "location.title", locale: locale), point: GeoPoint(value.coordinate)))
            }
            .onReceive(location.$errorKey) { if $0 != nil { waitingForLocation = false } }
            .sheet(isPresented: $pinPicker) { MapPinPicker(start: store.draft.pickup.point) { point in pinPicker = false; select(point) } }
        }
    }
    private func placeRow(_ place: RidePlace) -> some View {
        Button { select(place) } label: {
            HStack(spacing: 12) {
                Image(systemName: "mappin.circle").font(.title3).foregroundStyle(.secondary)
                VStack(alignment: .leading, spacing: 4) { Text(verbatim: place.name).font(.body.weight(.medium)); if !place.detail.isEmpty { Text(verbatim: place.detail).font(.caption).foregroundStyle(.secondary) } }
                Spacer(); Image(systemName: "chevron.right").font(.caption).foregroundStyle(.tertiary)
            }.frame(minHeight: 40).contentShape(Rectangle())
        }.buttonStyle(.plain)
    }
    private func select(_ place: RidePlace) {
        switch target {
        case .pickup: store.setPickup(place)
        case .destination: store.setDestination(place)
        case .newStop: store.addStop(place)
        case .stop(let index): store.editStop(index, place)
        case .saved: if !store.savedPlaces.contains(where: { $0.point == place.point }) { store.savedPlaces.append(place) }
        }
        selectionHaptic(); dismiss()
    }
}

@MainActor
private struct MapPinPicker: View {
    let start: GeoPoint
    let onPick: (RidePlace) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var camera: MapCameraPosition
    @State private var point: GeoPoint
    init(start: GeoPoint, onPick: @escaping (RidePlace) -> Void) {
        self.start = start; self.onPick = onPick
        _point = State(initialValue: start)
        _camera = State(initialValue: .region(.init(center: start.coordinate, latitudinalMeters: 2200, longitudinalMeters: 2200)))
    }
    var body: some View {
        NavigationStack {
            ZStack {
                Map(position: $camera).onMapCameraChange(frequency: .onEnd) { context in point = GeoPoint(context.region.center) }
                Image(systemName: "mappin.circle.fill").font(.system(size: 40)).foregroundStyle(.black).background(.white, in: Circle()).offset(y: -20).allowsHitTesting(false)
            }
            .safeAreaInset(edge: .bottom) {
                VStack(spacing: 11) {
                    Text("address.mapInstruction").font(.subheadline).foregroundStyle(.secondary)
                    SpectorPrimaryButton(title: "address.confirmPin", enabled: point.isValid) {
                        let label = String(format: "%.5f, %.5f", point.latitude, point.longitude)
                        onPick(RidePlace(name: label, detail: String(localized: "address.mapPick"), point: point))
                    }
                }.padding().background(.regularMaterial)
            }
            .navigationTitle("address.mapPick").navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("common.close") { dismiss() } } }
        }
    }
}
