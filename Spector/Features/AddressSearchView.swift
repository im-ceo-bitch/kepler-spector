import SwiftUI
import MapKit
import CoreLocation

private enum AddressSearchState {
    case waiting
    case results(String, PassengerSearchResult)
    case failed(String)
}

@MainActor
struct AddressSearchView: View {
    @Environment(\.locale) private var copyLocale
    @ObservedObject var store: TripStore
    @ObservedObject var location: LocationProvider
    let target: AddressTarget
    private let customTitle: String?
    private let airportMode: Bool
    private let onPick: ((RidePlace) -> DraftEditError?)?
    @Environment(\.dismiss) private var dismiss
    @State private var query = ""
    @FocusState private var searchFocused: Bool
    @State private var searchState: AddressSearchState = .waiting
    @State private var retry = 0
    @State private var pinPicker = false
    @State private var atlasOpen = false
    @State private var atlasScope: AtlasPassengerScope?
    @State private var atlasSeed: AtlasStop?

    @State private var pinSource: RidePlace?
    @State private var pinFix: CLLocation?
    @State private var pendingPin: RidePlace?
    @State private var pendingLocation: RidePlace?
    @State private var pendingLocationStamp: Date?
    @State private var waitingForLocation = false
    @State private var locationRequestID = UUID()
    @State private var locationLookup: Task<Void, Never>?
    @State private var locationError: String?
    @State private var selectionError: DraftEditError?
    @State private var confirmingClear = false
    @State private var committed = false

    init(store: TripStore, location: LocationProvider, target: AddressTarget,
         customTitle: String? = nil, airportMode: Bool = false,
         onPick: ((RidePlace) -> DraftEditError?)? = nil) {
        self.store = store
        self.location = location
        self.target = target
        self.customTitle = customTitle
        self.airportMode = airportMode
        self.onPick = onPick
    }

    private var title: String {
        if let customTitle { return customTitle }
        if airportMode { return "address.airportTitle" }
        switch target {
        case .pickup: return "address.pickup"
        case .destination: return "address.destination"
        case .newStop, .stop: return "address.stop"
        case .saved: return "profile.saved"
        }
    }
    private var trimmedQuery: String { query.trimmingCharacters(in: .whitespacesAndNewlines) }
    private var nearbyAirports: Bool { airportMode && trimmedQuery.isEmpty }
    private var prompt: String {
        airportMode ? "address.airportSearch" : "address.search"
    }

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                searchToolbar
                    .padding(.horizontal, SpectorDesign.Space.page)
                    .padding(.top, SpectorDesign.Space.xs)
                    .padding(.bottom, SpectorDesign.Space.sm)
                    .background(Color.spectorPage)
                ScrollView {
                    VStack(alignment: .leading, spacing: SpectorDesign.Space.lg) {
                        if nearbyAirports {
                            if store.isDemo {
                                addressGroup("address.examples") {
                                    placeRow(.airport, symbol: "airplane.departure")
                                }
                            }
                            addressGroup { chooseOnMap }
                            matches
                        } else if trimmedQuery.isEmpty {
                            if target == .destination && store.draft.destination == nil {
                                suggestions
                                shortcuts
                            } else {
                                shortcuts
                                suggestions
                            }
                        } else {
                            matches
                            addressGroup { chooseOnMap }
                        }
                    }
                    .padding(.horizontal, SpectorDesign.Space.page)
                    .padding(.top, SpectorDesign.Space.xs)
                    .padding(.bottom, SpectorDesign.Space.lg)
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
                .scrollDismissesKeyboard(.interactively)
                .scrollBounceBehavior(.basedOnSize)
            }
            .background(Color.spectorPage)
            .navigationTitle(SpectorCopy.text(title, locale: copyLocale)).navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(SpectorCopy.text("common.close", locale: copyLocale)) {
                        abandonLocationRequest()
                        searchFocused = false
                        dismiss()
                    }
                    .accessibilityIdentifier("address.close")
                }
            }
            .task(id: "\(trimmedQuery)-\(retry)-\(copyLocale.identifier)-\(pinPicker)-\(atlasOpen)") {
                if !pinPicker && !atlasOpen && atlasSeed == nil { await search() }
            }
            .onChange(of: query) { _, _ in
                abandonLocationRequest()
                selectionError = nil
            }
            .onReceive(location.$location) { value in
                guard waitingForLocation, !pinPicker, !committed, let value,
                      location.authorized, LocationProvider.isFresh(value, at: Date()) else { return }
                let point = GeoPoint(value.coordinate)
                if let connection = store.connection {
                    guard connection.release.contains(point) else {
                        abandonLocationRequest()
                        locationError = "map.outsideCoverage"
                        return
                    }
                    if target == .pickup || (connection.maps06Enabled && target == .destination) {
                        // A location fix initializes the picker; only the final visible pin can be booked.
                        openPin(from: RidePlace(name: SpectorCopy.text("location.title", locale: copyLocale), point: point), fix: value)
                        return
                    }
                    let id = locationRequestID
                    let language = copyLocale.language.languageCode?.identifier ?? "en"
                    locationLookup?.cancel()
                    locationLookup = Task {
                        do {
                            let place = try await store.mapService.reverse(point, language: language)
                            try Task.checkCancellation()
                            guard waitingForLocation, !committed, !pinPicker, locationRequestID == id else { return }
                            guard location.authorized, LocationProvider.isFresh(value, at: Date()) else {
                                waitingForLocation = false; locationError = "location.unavailable"; return
                            }
                            // Reverse lookup describes the GPS fix, but does not
                            // certify a safe or accessible pickup. Explicitly
                            // select the result rather than committing silently.
                            pendingLocation = place
                            pendingLocationStamp = value.timestamp
                            waitingForLocation = false
                        } catch {
                            guard !Task.isCancelled, waitingForLocation, locationRequestID == id else { return }
                            waitingForLocation = false; locationError = "address.searchUnavailable"
                        }
                    }
                } else {
                    pendingLocation = RidePlace(name: SpectorCopy.text("location.title", locale: copyLocale), point: point)
                    pendingLocationStamp = value.timestamp
                    waitingForLocation = false
                }
            }
            .onReceive(location.$errorKey) { error in
                guard waitingForLocation, let error else { return }
                abandonLocationRequest()
                locationError = error
            }
            .task(id: pendingLocationStamp) {
                guard let stamp = pendingLocationStamp else { return }
                let delay = max(0, min(LocationProvider.maximumFixAge, stamp.addingTimeInterval(LocationProvider.maximumFixAge).timeIntervalSinceNow))
                do { try await Task.sleep(for: .seconds(delay)); try Task.checkCancellation() }
                catch { return }
                guard pendingLocationStamp == stamp else { return }
                abandonLocationRequest()
                locationError = "location.unavailable"
            }
            .onChange(of: location.authorizationStatus) { _, _ in
                if !location.authorized {
                    if pendingLocation != nil { abandonLocationRequest() }
                    if pinFix != nil {
                        pendingPin = nil
                        pinPicker = false
                        locationError = "location.denied"
                    }
                }
            }
            .onDisappear { abandonLocationRequest(); searchFocused = false }
            .fullScreenCover(isPresented: $atlasOpen, onDismiss: returnFromAtlas) {
                if let scope = atlasScope {
                    SpectorAtlasBrowser(preferred: scope.release.manifest.region_policy?.region_id,
                        ridePicker: AtlasRidePick(scope: scope, pickup: target == .pickup) { stop in
                            guard atlasOpen, scope == atlasScope, scope.accepts(stop) else { return }
                            atlasSeed = stop
                            atlasOpen = false
                        })
                }
            }
            .sheet(isPresented: $pinPicker, onDismiss: finishPin) {
                pinContent.presentationBackground(Color.spectorSurface)
            }
            .alert(SpectorCopy.text("common.error", locale: copyLocale), isPresented: Binding(
                get: { selectionError != nil },
                set: { if !$0 { selectionError = nil } }
            )) {
                Button(SpectorCopy.text("common.ok", locale: copyLocale), role: .cancel) { selectionError = nil }
            } message: {
                Text(verbatim: SpectorCopy.text(selectionError?.titleKey ?? "booking.invalidPoint", locale: copyLocale))
                    .accessibilityIdentifier("booking.addressError")
            }
            .confirmationDialog(SpectorCopy.text("address.clearStops", locale: copyLocale), isPresented: $confirmingClear, titleVisibility: .visible) {
                Button(SpectorCopy.text("address.clearDestination", locale: copyLocale), role: .destructive) { clearDestination() }
                Button(SpectorCopy.text("common.back", locale: copyLocale), role: .cancel) {}
            }
        }
    }

    private var searchToolbar: some View {
        HStack(spacing: SpectorDesign.Space.sm) {
            Image(systemName: "magnifyingglass")
                .font(.body.weight(.semibold))
                .foregroundStyle(.secondary)
                .accessibilityHidden(true)
            TextField(SpectorCopy.text(prompt, locale: copyLocale), text: $query)
                .font(.body)
                .textFieldStyle(.plain)
                .autocorrectionDisabled()
                .textInputAutocapitalization(.words)
                .submitLabel(.search)
                .focused($searchFocused)
                .onSubmit { searchFocused = false }
                .accessibilityIdentifier("address.query")
            if !query.isEmpty {
                Button {
                    query = ""
                    searchFocused = true
                    selectionHaptic()
                } label: {
                    Image(systemName: "xmark.circle.fill")
                        .font(.title3)
                        .foregroundStyle(.secondary)
                        .frame(width: SpectorDesign.Size.tap, height: SpectorDesign.Size.tap)
                }
                .buttonStyle(.plain)
                .accessibilityLabel(Text(verbatim: SpectorCopy.text("address.clearSearch", locale: copyLocale)))
                .accessibilityIdentifier("address.query.clear")
            }
        }
        .padding(.horizontal, SpectorDesign.Size.controlInset)
        .padding(.vertical, 4)
        .frame(minHeight: SpectorDesign.Size.primary)
        .background(Color.spectorCard, in: Capsule())
        .overlay { Capsule().strokeBorder(Color.spectorLine, lineWidth: searchFocused ? 1.4 : 0.7).allowsHitTesting(false) }
    }

    private func addressGroup<Content: View>(_ key: String? = nil, @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: SpectorDesign.Space.xs) {
            if let key {
                Text(verbatim: SpectorCopy.text(key, locale: copyLocale))
                    .font(.headline)
                    .accessibilityAddTraits(.isHeader)
                    .padding(.horizontal, SpectorDesign.Space.xs)
            }
            SpectorSurfaceCard {
                VStack(spacing: 0, content: content)
            }
        }
    }

    private var rowDivider: some View {
        Divider().padding(.leading, 70).accessibilityHidden(true)
    }

    private var acceptsAtlasPin: Bool {
        guard let scope = atlasScope, let seed = atlasSeed else { return false }
        return scope.accepts(seed) && scope.current(store.connection,
            ready: store.canEditTripOptions && store.passengerMapReady && !committed)
    }

    private func returnFromAtlas() {
        guard atlasSeed != nil else { atlasScope = nil; return }
        guard acceptsAtlasPin, !pinPicker else {
            atlasScope = nil
            atlasSeed = nil
            selectionError = .invalidPoint
            return
        }
        // Supply only a camera position. The server resolves the address,
        // road side, permitted access and any directed stop from scratch.
        openPin(from: nil)
    }

    private func finishPin() {
        defer {
            pinSource = nil
            pinFix = nil
            atlasSeed = nil
            atlasScope = nil
            pendingPin = nil
        }
        guard let point = pendingPin else { return }
        guard atlasSeed == nil || acceptsAtlasPin else { selectionError = .invalidPoint; return }
        select(point)
    }

    @ViewBuilder private var pinContent: some View {
        if atlasSeed != nil && !acceptsAtlasPin {
            VStack(spacing: 12) {
                Text(verbatim: SpectorCopy.text("booking.invalidPoint", locale: copyLocale))
                Button(SpectorCopy.text("common.close", locale: copyLocale)) { pinPicker = false }
            }.padding()
        } else if let connection = store.connection {
            SpectorPinPicker(connection: connection, service: store.mapService, pickup: target == .pickup,
                             start: atlasSeed?.point ?? pinSource?.point ?? startPoint,
                             source: pinSource, initialFix: pinFix, selectingStop: target != .saved,
                             enabled: !store.hasExpiredPairing && !store.connectionChangePending && store.ready) { point in
                pendingPin = point
                pinPicker = false
            }
        } else {
            MapPinPicker(start: startPoint) { point in
                pendingPin = point
                pinPicker = false
            }
        }
    }

    private func openPin(from place: RidePlace?, fix: CLLocation? = nil) {
        guard !pinPicker, !committed else { return }
        abandonLocationRequest()
        searchFocused = false
        if let connection = store.connection, let place, !connection.release.contains(place.passengerPin.point) {
            selectionError = .invalidPoint
            return
        }
        pinSource = place
        pinFix = fix
        pendingPin = nil
        pinPicker = true
    }

    @ViewBuilder private var chooseOnMap: some View {
        Button {
            let source: RidePlace?
            switch target {
            case .pickup: source = store.draft.pickup
            case .destination: source = airportMode ? nil : store.draft.destination
            default: source = nil
            }
            openPin(from: source)
        } label: {
            SpectorPlaceRow(icon: "map", title: SpectorCopy.text("address.mapPick", locale: copyLocale))
        }
        .buttonStyle(SpectorPressStyle())
        .accessibilityIdentifier("address.mapPick")
        if !airportMode, target == .pickup || target == .destination, let connection = store.connection {
            rowDivider
            Button {
                guard !committed, !pinPicker, !atlasOpen else { return }
                abandonLocationRequest()
                searchFocused = false
                atlasScope = AtlasPassengerScope(connection)
                atlasSeed = nil
                atlasOpen = true
            } label: {
                SpectorPlaceRow(icon: "globe.asia.australia", title: SpectorCopy.text("journey.browse", locale: copyLocale))
            }
            .buttonStyle(SpectorPressStyle())
            .disabled(!store.canEditTripOptions || !store.passengerMapReady)
            .accessibilityIdentifier("address.atlas")
        }
    }

    private var shortcuts: some View {
        addressGroup("address.quickActions") {
            chooseOnMap
            rowDivider
            Button {
                guard !location.isRequesting else { return }
                abandonLocationRequest()
                searchFocused = false
                waitingForLocation = true
                location.request()
            } label: {
                SpectorPlaceRow(icon: "location.fill", title: SpectorCopy.text("location.title", locale: copyLocale),
                                loading: waitingForLocation)
            }
            .buttonStyle(SpectorPressStyle())
            .disabled(location.isRequesting || waitingForLocation)
            .accessibilityIdentifier("address.location")
            if let pendingLocation {
                VStack(alignment: .leading, spacing: 7) {
                    Text(verbatim: SpectorCopy.text("location.confirmFix", locale: copyLocale))
                        .font(.footnote).foregroundStyle(.secondary)
                    Button {
                        guard location.authorized, let stamp = pendingLocationStamp,
                              Date().timeIntervalSince(stamp) >= 0,
                              Date().timeIntervalSince(stamp) <= LocationProvider.maximumFixAge else {
                            abandonLocationRequest(); locationError = "location.unavailable"; return
                        }
                        select(pendingLocation)
                    } label: {
                        SpectorPlaceRow(icon: "checkmark.circle", title: pendingLocation.name, detail: pendingLocation.detail)
                    }.buttonStyle(SpectorPressStyle())
                        .accessibilityIdentifier("address.confirmLocation")
                }.padding(.horizontal, SpectorDesign.Space.md)
            }
            if let locationError {
                Text(verbatim: SpectorCopy.text(locationError, locale: copyLocale))
                    .font(.footnote).foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, SpectorDesign.Space.md)
                    .padding(.bottom, SpectorDesign.Space.sm)
            }
            if onPick == nil, target == .destination, store.draft.destination != nil {
                rowDivider
                Button(role: .destructive) {
                    abandonLocationRequest()
                    searchFocused = false
                    if store.draft.stops.isEmpty { clearDestination() }
                    else { confirmingClear = true }
                } label: {
                    SpectorPlaceRow(icon: "xmark.circle", title: SpectorCopy.text("address.clearDestination", locale: copyLocale),
                                    destructive: true, chevron: false)
                }
                .buttonStyle(SpectorPressStyle())
                .accessibilityIdentifier("address.clearDestination")
            }
        }
    }

    private func placeRows(_ places: [RidePlace], symbol: String) -> some View {
        ForEach(places) { place in
            placeRow(place, symbol: symbol)
            if place.id != places.last?.id { rowDivider }
        }
    }

    @ViewBuilder private var suggestions: some View {
        // Omit the actual pickup only for destination edits, not for saved
        // places or the caller-provided plan/shortcut selection.
        let blocked = target == .destination && onPick == nil && store.pickupConfirmed ? Set([store.draft.pickup.point]) : Set<GeoPoint>()
        let saved = store.savedPlaces.filter { !blocked.contains($0.point) }
        let savedPoints = Set(saved.map(\.point)).union(blocked)
        let recent = store.recentPlaces.filter { !savedPoints.contains($0.point) }
        let listed = savedPoints.union(recent.map(\.point))
        let examples = RidePlace.examples.filter { !listed.contains($0.point) }

        if target != .saved && !saved.isEmpty {
            addressGroup("profile.saved") { placeRows(saved, symbol: "bookmark") }
        }
        if !recent.isEmpty {
            addressGroup("booking.recentPlaces") { placeRows(recent, symbol: "clock") }
        }
        if store.isDemo && !examples.isEmpty {
            addressGroup("address.examples") { placeRows(examples, symbol: "mappin.circle") }
        }
    }

    private func status(_ key: String, icon: String) -> some View {
        VStack(alignment: .leading, spacing: SpectorDesign.Space.sm) {
            Image(systemName: icon).font(.title2).foregroundStyle(.secondary).accessibilityHidden(true)
            Text(verbatim: SpectorCopy.text(key, locale: copyLocale))
                .font(.subheadline).foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityIdentifier("address.search.status")
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(SpectorDesign.Space.page)
    }

    private var matches: some View {
        addressGroup(nearbyAirports ? "address.airportNearby" : "address.results") {
            if !nearbyAirports && trimmedQuery.count < 2 {
                status("booking.searchMin", icon: "magnifyingglass")
            } else {
                switch searchState {
                case .results(let input, let results) where input == trimmedQuery:
                    ForEach(results.noticeKeys, id: \.self) { key in
                        status(key, icon: "info.circle")
                    }
                    if results.places.isEmpty {
                        if results.metadata?.status != .officialShortAddressUnavailable {
                            status(nearbyAirports ? "address.airportEmpty" : "address.noResults", icon: "mappin.slash.circle")
                        }
                    } else {
                        placeRows(results.places, symbol: nearbyAirports ? "airplane" : "mappin.circle")
                    }
                case .failed(let input) where input == trimmedQuery:
                    VStack(alignment: .leading, spacing: 2) {
                        status("address.searchUnavailable", icon: "wifi.exclamationmark")
                        Button(SpectorCopy.text("common.retry", locale: copyLocale)) { retry += 1 }
                            .font(.headline)
                            .frame(maxWidth: .infinity, minHeight: SpectorDesign.Size.tap)
                            .background(Color.spectorField, in: Capsule())
                            .buttonStyle(SpectorPressStyle())
                            .padding([.horizontal, .bottom], SpectorDesign.Space.md)
                    }
                default:
                    HStack(spacing: SpectorDesign.Space.sm) {
                        ProgressView().controlSize(.small)
                        Text(verbatim: SpectorCopy.text("address.searching", locale: copyLocale))
                            .font(.subheadline).foregroundStyle(.secondary)
                            .accessibilityIdentifier("address.search.status")
                        Spacer(minLength: 0)
                    }
                    .padding(SpectorDesign.Space.page)
                    .frame(minHeight: 60)
                }
            }
        }
    }

    private var startPoint: GeoPoint {
        if airportMode { return store.draft.pickup.point }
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
        guard nearbyAirports || input.count >= 2 else { return }
        do {
            let values: PassengerSearchResult
            if nearbyAirports && !store.isConnected {
                values = PassengerSearchResult(places: try await airports(near: startPoint), metadata: nil)
            } else {
                try await Task.sleep(for: .milliseconds(300))
                let language = copyLocale.language.languageCode?.identifier ?? "en"
                let query = nearbyAirports ? (language == "ar" ? "مطار" : "airport") : input
                values = try await store.mapService.search(query, nearby: startPoint, language: language, airport: nearbyAirports)
            }
            try Task.checkCancellation()
            guard trimmedQuery == input else { return }
            searchState = .results(input, values)
        } catch {
            guard !Task.isCancelled, trimmedQuery == input else { return }
            searchState = .failed(input)
        }
    }

    /// Keep the terminal and street search unrestricted when the person types.
    /// Only the initial suggestions are restricted to airport points of interest.
    private func airports(near point: GeoPoint) async throws -> [RidePlace] {
        guard !store.isConnected else { throw RideError.serviceUnavailable }
        let request = MKLocalSearch.Request()
        request.naturalLanguageQuery = "airport"
        request.resultTypes = .pointOfInterest
        request.pointOfInterestFilter = MKPointOfInterestFilter(including: [.airport])
        request.region = MKCoordinateRegion(center: point.coordinate,
                                            latitudinalMeters: 140_000, longitudinalMeters: 140_000)
        let lookup = MKLocalSearch(request: request)
        let response = try await withTaskCancellationHandler {
            try await lookup.start()
        } onCancel: {
            Task { @MainActor in lookup.cancel() }
        }
        try Task.checkCancellation()
        let origin = CLLocation(latitude: point.latitude, longitude: point.longitude)
        var names = Set<String>()
        if store.isDemo { names.insert(RidePlace.airport.name.lowercased()) }
        return response.mapItems.compactMap { item -> (distance: Double, place: RidePlace)? in
            guard let name = item.name, !name.isEmpty,
                  let location = item.placemark.location,
                  CLLocationCoordinate2DIsValid(location.coordinate) else { return nil }
            let distance = location.distance(from: origin)
            guard distance <= 100_000, names.insert(name.lowercased()).inserted else { return nil }
            let detail = [item.placemark.locality, item.placemark.country].compactMap { $0 }.joined(separator: ", ")
            return (distance, RidePlace(name: name, detail: detail, point: GeoPoint(location.coordinate)))
        }
        .sorted { $0.distance < $1.distance }
        .map(\.place)
    }

    private func rowIdentifier(_ place: RidePlace) -> String {
        let example: String
        switch place.point {
        case RidePlace.kingdom.point: example = "kingdom"
        case RidePlace.airport.point: example = "airport"
        case RidePlace.olaya.point: example = "olaya"
        case RidePlace.kafd.point: example = "kafd"
        default: return "booking.place.\(place.id)"
        }
        return "address.example.\(example)"
    }

    private func placeRow(_ place: RidePlace, symbol: String) -> some View {
        Button {
            if store.isConnected && (target == .pickup || target == .destination) {
                openPin(from: place)
            } else {
                select(place)
            }
        } label: {
            SpectorPlaceRow(icon: symbol, title: place.name, detail: place.detail)
        }
        .buttonStyle(SpectorPressStyle())
        .accessibilityIdentifier(rowIdentifier(place))
    }

    private func abandonLocationRequest() {
        locationRequestID = UUID()
        locationLookup?.cancel()
        locationLookup = nil
        waitingForLocation = false
        pendingLocation = nil
        pendingLocationStamp = nil
        locationError = nil
    }

    private func clearDestination() {
        guard onPick == nil, !committed else { return }
        committed = true
        searchFocused = false
        store.clearDestination()
        dismiss()
    }

    private func select(_ place: RidePlace) {
        guard !committed else { return }
        abandonLocationRequest()
        // A callback returning nil means it consumed the selection. Never fall
        // through to an edit of the passenger's active draft in that case.
        let error: DraftEditError?
        if let onPick { error = onPick(place) }
        else { error = store.applyAddress(place, target: target) }
        if let error {
            selectionError = error
            return
        }
        committed = true
        searchFocused = false
        selectionHaptic()
        dismiss()
    }
}

@MainActor
private struct MapPinPicker: View {
    @Environment(\.locale) private var copyLocale
    let onPick: (RidePlace) -> Void
    @Environment(\.dismiss) private var dismiss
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
                        Text(verbatim: SpectorCopy.text("address.mapInstruction", locale: copyLocale)).font(.subheadline).foregroundStyle(.secondary)
                            .multilineTextAlignment(.center)
                        SpectorPrimaryButton(title: "address.confirmPin", enabled: pinCenter != nil) {
                            // Resolve the visible marker at tap time, including an interrupted pan.
                            guard let pinCenter, let coordinate = map.convert(pinCenter, from: .named(mapSpace)),
                                  CLLocationCoordinate2DIsValid(coordinate) else { invalidPoint = true; return }
                            let point = GeoPoint(coordinate)
                            let label = String(format: "%.5f, %.5f", point.latitude, point.longitude)
                            onPick(RidePlace(name: label, detail: SpectorCopy.text("address.mapPick", locale: copyLocale), point: point))
                        }
                        .accessibilityIdentifier("address.confirmPin")
                    }
                    .padding(16).background(Color.spectorSurface)
                }
                .coordinateSpace(name: mapSpace)
            }
            .navigationTitle(SpectorCopy.text("address.mapPick", locale: copyLocale)).navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button(SpectorCopy.text("common.close", locale: copyLocale)) { dismiss() } } }
            .alert(SpectorCopy.text("booking.invalidPoint", locale: copyLocale), isPresented: $invalidPoint) {
                Button(SpectorCopy.text("common.ok", locale: copyLocale), role: .cancel) {}
            }
        }
    }
}
