import SwiftUI
import MapKit
import CoreLocation

private enum AddressSearchState {
    case waiting
    case results(String, [RidePlace])
    case failed(String)
}

@MainActor
struct AddressSearchView: View {
    @ObservedObject var store: TripStore
    @ObservedObject var location: LocationProvider
    let target: AddressTarget
    @Environment(\.dismiss) private var dismiss
    @Environment(\.locale) private var locale
    @State private var query = ""
    @State private var searchState: AddressSearchState = .waiting
    @State private var retry = 0
    @State private var pinPicker = false
    @State private var pendingPin: RidePlace?
    @State private var waitingForLocation = false
    @State private var locationError: String?
    @State private var selectionError: DraftEditError?
    @State private var confirmingClear = false
    @State private var committed = false

    private var title: LocalizedStringKey {
        switch target {
        case .pickup: return "address.pickup"
        case .destination: return "address.destination"
        case .newStop, .stop: return "address.stop"
        case .saved: return "profile.saved"
        }
    }
    private var trimmedQuery: String { query.trimmingCharacters(in: .whitespacesAndNewlines) }

    var body: some View {
        NavigationStack {
            List {
                if trimmedQuery.isEmpty {
                    shortcuts
                    suggestions
                } else {
                    matches
                    Section { chooseOnMap }
                }
            }
            .listStyle(.insetGrouped)
            .scrollDismissesKeyboard(.interactively)
            .searchable(text: $query, placement: .navigationBarDrawer(displayMode: .always), prompt: Text("address.search"))
            .navigationTitle(title).navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("common.close") {
                        waitingForLocation = false
                        dismiss()
                    }
                }
            }
            .task(id: "\(trimmedQuery)-\(retry)") { await search() }
            .onChange(of: query) { _, _ in
                abandonLocationRequest()
                selectionError = nil
            }
            .onReceive(location.$location) { value in
                guard waitingForLocation, !pinPicker, !committed, let value else { return }
                select(RidePlace(name: String(localized: "location.title", locale: locale), point: GeoPoint(value.coordinate)))
            }
            .onReceive(location.$errorKey) { error in
                guard waitingForLocation, let error else { return }
                waitingForLocation = false
                locationError = error
            }
            .onDisappear { waitingForLocation = false }
            .sheet(isPresented: $pinPicker, onDismiss: {
                guard let point = pendingPin else { return }
                pendingPin = nil
                select(point)
            }) {
                MapPinPicker(start: startPoint) { point in
                    pendingPin = point
                    pinPicker = false
                }
                .presentationBackground(Color.spectorSurface)
            }
            .alert("common.error", isPresented: Binding(
                get: { selectionError != nil },
                set: { if !$0 { selectionError = nil } }
            )) {
                Button("common.ok", role: .cancel) { selectionError = nil }
            } message: {
                Text(LocalizedStringKey(selectionError?.titleKey ?? "booking.invalidPoint"))
                    .accessibilityIdentifier("booking.addressError")
            }
            .confirmationDialog("address.clearStops", isPresented: $confirmingClear, titleVisibility: .visible) {
                Button("address.clearDestination", role: .destructive) { clearDestination() }
                Button("common.back", role: .cancel) {}
            }
        }
    }

    private var chooseOnMap: some View {
        Button {
            abandonLocationRequest()
            pinPicker = true
        } label: { SectionRow(icon: "map", title: "address.mapPick") }
    }

    private var shortcuts: some View {
        Section {
            chooseOnMap
            Button {
                locationError = nil
                waitingForLocation = true
                location.request()
            } label: {
                HStack {
                    SectionRow(icon: "location.fill", title: "location.title")
                    if waitingForLocation && location.isRequesting { ProgressView().controlSize(.small) }
                }
            }
            .disabled(location.isRequesting)
            if let locationError {
                Text(LocalizedStringKey(locationError)).font(.footnote).foregroundStyle(.secondary)
            }
            if target == .destination, store.draft.destination != nil {
                Button(role: .destructive) {
                    abandonLocationRequest()
                    if store.draft.stops.isEmpty { clearDestination() }
                    else { confirmingClear = true }
                } label: { SectionRow(icon: "xmark.circle", title: "address.clearDestination") }
            }
        }
    }

    @ViewBuilder private var suggestions: some View {
        let savedPoints = Set(store.savedPlaces.map(\.point))
        let recent = store.recentPlaces.filter { !savedPoints.contains($0.point) }
        let listed = savedPoints.union(recent.map(\.point))
        let examples = RidePlace.examples.filter { !listed.contains($0.point) }

        if target != .saved && !store.savedPlaces.isEmpty {
            Section("profile.saved") {
                ForEach(store.savedPlaces) { place in placeRow(place, symbol: "bookmark") }
            }
        }
        if !recent.isEmpty {
            Section("booking.recentPlaces") {
                ForEach(recent) { place in placeRow(place, symbol: "clock") }
            }
        }
        if store.isDemo && !examples.isEmpty {
            Section("address.examples") {
                ForEach(examples) { place in placeRow(place, symbol: "mappin.circle") }
            }
        }
    }

    private var matches: some View {
        Section("address.results") {
            if trimmedQuery.count < 2 {
                Text("booking.searchMin").foregroundStyle(.secondary)
            } else {
                switch searchState {
                case .results(let input, let results) where input == trimmedQuery:
                    if results.isEmpty {
                        Text("address.noResults").foregroundStyle(.secondary)
                    } else {
                        ForEach(results) { place in placeRow(place, symbol: "mappin.circle") }
                    }
                case .failed(let input) where input == trimmedQuery:
                    Text("address.searchUnavailable").foregroundStyle(.secondary)
                    Button("common.retry") { retry += 1 }
                default:
                    ProgressView().frame(maxWidth: .infinity, minHeight: 44)
                }
            }
        }
    }

    private var startPoint: GeoPoint {
        switch target {
        case .destination: return store.draft.destination?.point ?? store.draft.pickup.point
        case .stop(let index):
            return store.draft.stops.indices.contains(index) ? store.draft.stops[index].point : store.draft.pickup.point
        default: return store.draft.pickup.point
        }
    }

    private func search() async {
        let input = trimmedQuery
        searchState = .waiting
        guard input.count >= 2 else { return }
        do {
            try await Task.sleep(for: .milliseconds(300))
            let values = try await store.mapService.search(input, nearby: startPoint)
            try Task.checkCancellation()
            guard trimmedQuery == input else { return }
            searchState = .results(input, values)
        } catch {
            guard !Task.isCancelled, trimmedQuery == input else { return }
            searchState = .failed(input)
        }
    }

    private func placeRow(_ place: RidePlace, symbol: String) -> some View {
        Button { select(place) } label: {
            HStack(spacing: 12) {
                Image(systemName: symbol).font(.title3).foregroundStyle(.secondary).frame(width: 25)
                VStack(alignment: .leading, spacing: 4) {
                    Text(verbatim: place.name).font(.body.weight(.medium))
                    if !place.detail.isEmpty { Text(verbatim: place.detail).font(.subheadline).foregroundStyle(.secondary) }
                }
                Spacer(minLength: 4)
            }
            .multilineTextAlignment(.leading)
            .frame(minHeight: 44).contentShape(Rectangle())
            .foregroundStyle(Color.primary)
        }
        .buttonStyle(SpectorPressStyle())
        .accessibilityIdentifier("booking.place.\(place.id)")
    }

    private func abandonLocationRequest() {
        waitingForLocation = false
        locationError = nil
    }

    private func clearDestination() {
        guard !committed else { return }
        committed = true
        store.clearDestination()
        dismiss()
    }

    private func select(_ place: RidePlace) {
        guard !committed else { return }
        abandonLocationRequest()
        if let error = store.applyAddress(place, target: target) {
            selectionError = error
            return
        }
        committed = true
        selectionHaptic()
        dismiss()
    }
}

@MainActor
private struct MapPinPicker: View {
    let onPick: (RidePlace) -> Void
    @Environment(\.dismiss) private var dismiss
    @Environment(\.locale) private var locale
    @State private var camera: MapCameraPosition
    @State private var pinCenter: CGPoint?
    @State private var invalidPoint = false
    @Namespace private var mapSpace

    init(start: GeoPoint, onPick: @escaping (RidePlace) -> Void) {
        self.onPick = onPick
        _camera = State(initialValue: .region(.init(center: start.coordinate, latitudinalMeters: 2200, longitudinalMeters: 2200)))
    }

    var body: some View {
        NavigationStack {
            MapReader { map in
                VStack(spacing: 0) {
                    Map(position: $camera)
                        .overlay {
                            GeometryReader { bounds in
                                let frame = bounds.frame(in: .named(mapSpace))
                                Color.clear
                                    .onChange(of: frame, initial: true) { _, rect in
                                        pinCenter = CGPoint(x: rect.midX, y: rect.midY)
                                    }
                            }
                            .allowsHitTesting(false)
                        }
                        .overlay {
                            ZStack {
                                Circle().fill(.black).frame(width: 8, height: 8)
                                    .overlay(Circle().strokeBorder(.white, lineWidth: 1.5))
                                Image(systemName: "mappin.circle.fill").font(.system(size: 40))
                                    .foregroundStyle(.black).background(.white, in: Circle()).offset(y: -23)
                            }
                            .allowsHitTesting(false).accessibilityHidden(true)
                        }
                    VStack(spacing: 11) {
                        Text("address.mapInstruction").font(.subheadline).foregroundStyle(.secondary)
                            .multilineTextAlignment(.center)
                        SpectorPrimaryButton(title: "address.confirmPin", enabled: pinCenter != nil) {
                            // Resolve the visible marker at tap time, including an interrupted pan.
                            guard let pinCenter, let coordinate = map.convert(pinCenter, from: .named(mapSpace)),
                                  CLLocationCoordinate2DIsValid(coordinate) else { invalidPoint = true; return }
                            let point = GeoPoint(coordinate)
                            let label = String(format: "%.5f, %.5f", point.latitude, point.longitude)
                            onPick(RidePlace(name: label, detail: String(localized: "address.mapPick", locale: locale), point: point))
                        }
                    }
                    .padding(16).background(Color.spectorSurface)
                }
                .coordinateSpace(name: mapSpace)
            }
            .navigationTitle("address.mapPick").navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("common.close") { dismiss() } } }
            .alert("booking.invalidPoint", isPresented: $invalidPoint) {
                Button("common.ok", role: .cancel) {}
            }
        }
    }
}
