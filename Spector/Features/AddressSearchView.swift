import SwiftUI
import CoreLocation

private struct AddressSearchKey: Equatable {
    let input: String
    let fields: PassengerAddressFields?
    let scope: AtlasPassengerScope?
    let point: GeoPoint
    let localeID: String
    let airport: Bool
    let retry: Int
    let paused: Bool
}

private enum AddressSearchState {
    case waiting
    case results(AddressSearchKey, PassengerSearchResult, String?)
    case failed(AddressSearchKey)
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
    @State private var fields: PassengerAddressFields?
    @State private var editingFields = false
    @FocusState private var searchFocused: Bool
    @State private var searchState: AddressSearchState = .waiting
    @State private var retry = 0
    @State private var pinPicker = false
    @State private var atlasOpen = false
    @State private var atlasTool: AtlasSearchTool = .search
    @State private var atlasStart: GeoPoint?
    @State private var atlasScope: AtlasPassengerScope?
    @State private var atlasSeed: AtlasStop?
    @State private var placeDetails: PassengerPlaceRequest?
    @State private var pendingReview: (request: PassengerPlaceRequest, seed: AtlasStop?)?
    @State private var reviewScope: AtlasPassengerScope?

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
    private var passengerScope: AtlasPassengerScope? { store.connection.map { AtlasPassengerScope($0) } }
    private var nearbyAirports: Bool { airportMode && trimmedQuery.isEmpty }
    private var searchKey: AddressSearchKey {
        .init(input: trimmedQuery, fields: fields, scope: passengerScope, point: startPoint,
              localeID: copyLocale.identifier, airport: airportMode, retry: retry,
              paused: pinPicker || atlasOpen || atlasSeed != nil)
    }
    private var prompt: String {
        airportMode ? "address.airportSearch" : "address.search"
    }

    var body: some View {
        let key = searchKey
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
                        } else if trimmedQuery.isEmpty && fields == nil {
                            if !airportMode, target == .pickup || target == .destination, let scope = passengerScope {
                                atlasTools(scope)
                            }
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
            .task(id: key) {
                if !key.paused { await search(key) }
            }
            .onChange(of: passengerScope) { _, _ in
                // A refreshed release must not inherit details or results from
                // an older session, even if the visible text is unchanged.
                placeDetails = nil
                pendingReview = nil
                if atlasOpen {
                    atlasSeed = nil
                    atlasOpen = false
                }
                searchState = .waiting
                retry += 1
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
                    if target == .pickup || target == .destination {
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
                            guard atlasOpen, scope == atlasScope, scope.accepts(stop),
                                  scope.current(store.connection, ready: store.canEditTripOptions &&
                                      store.passengerMapReady && !committed) else { return }
                            atlasSeed = stop
                            atlasOpen = false
                        }, initialTool: atlasTool, initialCenter: atlasStart)
                }
            }
            .sheet(item: $placeDetails, onDismiss: finishPlaceReview) { request in
                PassengerPlaceCard(request: request, enabled: canReview(request), service: store.mapService) { seed in
                    guard placeDetails?.id == request.id else { return }
                    pendingReview = (request, seed)
                    placeDetails = nil
                }
            }
            .sheet(isPresented: $editingFields) {
                PassengerAddressForm(initial: fields ?? .init(),
                    country: store.connection?.release.manifest.region_policy?.country_iso) { address in
                    applyFields(address)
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

    private func editFields() {
        abandonLocationRequest()
        searchFocused = false
        editingFields = true
    }

    private func applyFields(_ address: PassengerAddressFields?) {
        abandonLocationRequest()
        searchState = .waiting
        selectionError = nil
        query = ""
        fields = address
        retry += 1
    }

    private var searchToolbar: some View {
        HStack(spacing: SpectorDesign.Space.xs) {
            if let fields {
                Button(action: editFields) {
                    HStack {
                        Image(systemName: "slider.horizontal.3").accessibilityHidden(true)
                        Text(verbatim: fields.parts.map { "\u{2068}" + $0 + "\u{2069}" }.joined(separator: " · "))
                            .lineLimit(2).multilineTextAlignment(.leading)
                    }
                    .padding(.horizontal, SpectorDesign.Size.controlInset)
                    .frame(maxWidth: .infinity, minHeight: SpectorDesign.Size.primary, alignment: .leading)
                    .background(Color.spectorCard, in: Capsule())
                }
                .buttonStyle(SpectorPressStyle())
                .accessibilityIdentifier("address.parts.active")
                Button { applyFields(nil) } label: {
                    Image(systemName: "xmark.circle.fill")
                        .font(.title3)
                        .frame(width: SpectorDesign.Size.tap, height: SpectorDesign.Size.tap)
                }
                .accessibilityLabel(Text(verbatim: SpectorCopy.text("address.clearSearch", locale: copyLocale)))
                .accessibilityIdentifier("address.parts.clear")
            } else {
                textSearch
                if store.isConnected && !airportMode {
                    Button(action: editFields) {
                        Image(systemName: "slider.horizontal.3").font(.body.weight(.medium))
                            .frame(width: SpectorDesign.Size.tap, height: SpectorDesign.Size.tap)
                            .background(Color.spectorCard, in: Circle())
                    }
                    .buttonStyle(SpectorPressStyle())
                    .accessibilityLabel(Text(verbatim: SpectorCopy.text("address.byParts", locale: copyLocale)))
                    .accessibilityIdentifier("address.parts")
                }
            }
        }
    }

    private var textSearch: some View {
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

    private func canReview(_ request: PassengerPlaceRequest) -> Bool {
        guard !committed, !atlasOpen, !pinPicker,
              case .results(let key, let result, _) = searchState,
              key == searchKey, key.scope == request.scope,
              result.places.contains(request.hit) else { return false }
        return request.scope.current(store.connection, ready: store.canEditTripOptions && store.passengerMapReady)
    }

    private func finishPlaceReview() {
        guard let review = pendingReview else { return }
        pendingReview = nil
        guard canReview(review.request) else { selectionError = .invalidPoint; return }
        if let seed = review.seed {
            guard seed.doorID != nil, review.request.scope.accepts(seed) else {
                selectionError = .invalidPoint
                return
            }
            // An entrance is only a camera seed. Do not send its local identity
            // as a site or silently substitute the original building position.
            atlasScope = review.request.scope
            atlasSeed = seed
            openPin(from: nil)
        } else {
            // The original result is a real server hit, so preserve its site
            // identity for the passenger service's ordinary stop checks.
            reviewScope = review.request.scope
            openPin(from: review.request.hit)
        }
    }

    private var acceptsReviewPin: Bool {
        guard let scope = reviewScope else { return true }
        return scope.current(store.connection, ready: store.canEditTripOptions && store.passengerMapReady && !committed)
    }

    private var acceptsAtlasPin: Bool {
        guard let scope = atlasScope, let seed = atlasSeed else { return false }
        return scope.accepts(seed) && scope.current(store.connection,
            ready: store.canEditTripOptions && store.passengerMapReady && !committed)
    }

    private func returnFromAtlas() {
        atlasTool = .search
        atlasStart = nil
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
            reviewScope = nil
            atlasSeed = nil
            atlasScope = nil
            pendingPin = nil
        }
        guard let point = pendingPin else { return }
        guard acceptsReviewPin, atlasSeed == nil || acceptsAtlasPin else { selectionError = .invalidPoint; return }
        select(point)
    }

    @ViewBuilder private var pinContent: some View {
        if !acceptsReviewPin || (atlasSeed != nil && !acceptsAtlasPin) {
            VStack(spacing: 12) {
                Text(verbatim: SpectorCopy.text("booking.invalidPoint", locale: copyLocale))
                Button(SpectorCopy.text("common.close", locale: copyLocale)) { pinPicker = false }
            }.padding()
        } else if let connection = store.connection {
            SpectorPinPicker(connection: connection, service: store.mapService, pickup: target == .pickup,
                             start: atlasSeed?.point ?? pinSource?.point ?? startPoint,
                             source: pinSource, initialFix: pinFix, selectingStop: target != .saved,
                             atlasHint: atlasSeed.map { TaxiEntranceHint(point: $0.point, title: $0.title, number: $0.doorNumber) },
                             enabled: !store.hasExpiredPairing && !store.connectionChangePending && store.ready) { point in
                pendingPin = point
                pinPicker = false
            }
        } else {
            #if DEBUG
            DemoAtlasPicker(start: startPoint) { point in
                pendingPin = point
                pinPicker = false
            }
            #else
            Text(verbatim: SpectorCopy.text("map.spectorUnavailable", locale: copyLocale))
            #endif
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
                openAtlas(.search, scope: AtlasPassengerScope(connection))
            } label: {
                SpectorPlaceRow(icon: "globe.asia.australia", title: SpectorCopy.text("journey.browse", locale: copyLocale))
            }
            .buttonStyle(SpectorPressStyle())
            .disabled(!store.canEditTripOptions || !store.passengerMapReady)
            .accessibilityIdentifier("address.atlas")
        }
    }

    private func openAtlas(_ tool: AtlasSearchTool, scope: AtlasPassengerScope) {
        guard !airportMode, target == .pickup || target == .destination,
              !committed, !pinPicker, !atlasOpen, placeDetails == nil,
              scope.current(store.connection, ready: store.canEditTripOptions && store.passengerMapReady) else { return }
        abandonLocationRequest()
        searchFocused = false
        atlasScope = scope
        atlasStart = tool == .search ? nil : startPoint
        atlasTool = tool
        atlasSeed = nil
        atlasOpen = true
        selectionHaptic()
    }

    private func atlasTools(_ scope: AtlasPassengerScope) -> some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: SpectorDesign.Space.xs) {
                atlasToolButtons(scope)
            }.fixedSize(horizontal: true, vertical: false)
            VStack(spacing: SpectorDesign.Space.xs) {
                atlasToolButtons(scope)
            }
        }
        .disabled(!store.canEditTripOptions || !store.passengerMapReady)
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    @ViewBuilder private func atlasToolButtons(_ scope: AtlasPassengerScope) -> some View {
        atlasButton(.nearby, scope: scope, key: "passengerDiscovery.nearby", icon: "scope", id: "address.atlas.nearby")
        atlasButton(.favorites, scope: scope, key: "favorites.title", icon: "star", id: "address.atlas.favorites")
    }

    private func atlasButton(_ tool: AtlasSearchTool, scope: AtlasPassengerScope, key: String,
                             icon: String, id: String) -> some View {
        Button {
            openAtlas(tool, scope: scope)
        } label: {
            Label(SpectorCopy.text(key, locale: copyLocale), systemImage: icon)
                .font(.subheadline.weight(.medium))
                .padding(.horizontal, SpectorDesign.Space.sm)
                .frame(minHeight: SpectorDesign.Size.tap)
                .background(Color.spectorCard, in: Capsule())
        }
        .buttonStyle(SpectorPressStyle())
        .accessibilityIdentifier(id)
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
                        SpectorPlaceRow(icon: "checkmark.circle", title: pendingLocation.name, detail: rowDetail(pendingLocation))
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

    private func placeRows(_ places: [RidePlace], symbol: String, results: PassengerSearchResult? = nil) -> some View {
        ForEach(places) { place in
            placeRow(place, symbol: symbol, results: results)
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
            if fields == nil && !nearbyAirports && trimmedQuery.count < 2 {
                status("booking.searchMin", icon: "magnifyingglass")
            } else {
                switch searchState {
                case .results(let key, let results, let correction) where key == searchKey:
                    if let correction {
                        correctionButton(correction, key: key)
                        if !results.places.isEmpty || !results.noticeKeys.isEmpty { rowDivider }
                    }
                    ForEach(results.noticeKeys, id: \.self) { key in
                        status(key, icon: "info.circle")
                    }
                    if results.places.isEmpty {
                        if correction == nil && results.metadata?.status != .officialShortAddressUnavailable {
                            status(fields != nil ? "address.exactEmpty" : (nearbyAirports ? "address.airportEmpty" : "address.noResults"),
                                   icon: "mappin.slash.circle")
                        }
                    } else {
                        placeRows(results.places, symbol: nearbyAirports ? "airplane" : "mappin.circle", results: results)
                    }
                case .failed(let key) where key == searchKey:
                    VStack(alignment: .leading, spacing: 2) {
                        status("address.searchUnavailable", icon: "wifi.exclamationmark")
                        Button(SpectorCopy.text("common.retry", locale: copyLocale)) { retry += 1 }
                            .font(.headline)
                            .frame(maxWidth: .infinity, minHeight: SpectorDesign.Size.tap)
                            .background(Color.spectorCard, in: Capsule())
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

    private func correctionButton(_ suggestion: String, key: AddressSearchKey) -> some View {
        Button {
            guard key == searchKey, !committed, !key.paused, !editingFields, placeDetails == nil,
                  let scope = key.scope,
                  scope.current(store.connection, ready: store.canEditTripOptions && store.passengerMapReady),
                  case .results(let active, _, let offered) = searchState,
                  active == key, offered == suggestion else { return }
            abandonLocationRequest()
            searchFocused = false
            searchState = .waiting
            query = suggestion
            selectionHaptic()
        } label: {
            SpectorPlaceRow(icon: "magnifyingglass", title: suggestion,
                            detail: SpectorCopy.text("passengerDiscovery.try", locale: copyLocale))
        }
        .buttonStyle(SpectorPressStyle())
        .disabled(!store.canEditTripOptions || !store.passengerMapReady)
        .accessibilityIdentifier("address.spelling")
    }

    private func search(_ key: AddressSearchKey) async {
        guard !Task.isCancelled, key == searchKey, !key.paused else { return }
        let input = key.input
        let parts = key.fields
        searchState = .waiting
        guard parts != nil || nearbyAirports || input.count >= 2 else { return }
        do {
            try await Task.sleep(for: .milliseconds(300))
            guard key == searchKey, !committed else { return }
            let language = copyLocale.language.languageCode?.identifier ?? "en"
            let query = nearbyAirports
                ? PassengerDiscovery.airportWord(release: key.scope?.release, language: language) : input
            let values: PassengerSearchResult
            if let parts {
                guard store.isConnected, let service = store.mapService as? any PassengerStructuredSearch
                else { throw RideError.serviceUnavailable }
                values = try await service.search(address: parts, nearby: startPoint, language: language)
            } else {
                values = try await store.mapService.search(query, nearby: startPoint, language: language, airport: nearbyAirports)
            }
            try Task.checkCancellation()
            guard key == searchKey, !committed else { return }
            // Publish once so an empty message never flashes before a
            // correction and approximate rows cannot jump under the finger.
            var proposal: String?
            if let scope = key.scope, let root = AtlasCatalog.resourceDirectory,
               scope.current(store.connection, ready: store.canEditTripOptions && store.passengerMapReady) {
                proposal = try? await PassengerDiscovery.suggestion(for: input, fields: parts,
                    airport: key.airport, response: values, release: scope.release,
                    near: key.point, language: language, root: root)
                if !scope.current(store.connection, ready: store.canEditTripOptions && store.passengerMapReady) {
                    proposal = nil
                }
            }
            // A missing local index cannot suppress the passenger service's answer.
            guard !Task.isCancelled, key == searchKey, !committed else { return }
            searchState = .results(key, values, proposal)
        } catch {
            guard !Task.isCancelled, key == searchKey, !committed else { return }
            searchState = .failed(key)
        }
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

    private func rowDetail(_ place: RidePlace, results: PassengerSearchResult? = nil) -> String {
        var lines = [String]()
        if !place.detail.isEmpty { lines.append(place.detail) }
        if let key = results?.contextKeys[place.id] {
            lines.append(SpectorCopy.text(key, locale: copyLocale))
        }
        if let distance = place.nearbyDistance, distance.isFinite, distance >= 0 {
            if results != nil {
                let key = distance < 1000 ? "address.distanceM" : "address.distanceKm"
                lines.append(String(format: SpectorCopy.text(key, locale: copyLocale),
                                    locale: copyLocale, distance < 1000 ? distance : distance / 1000))
            } else if place.sourceID == nil {
                lines.append(String(format: SpectorCopy.text("pin.nearby", locale: copyLocale), locale: copyLocale, distance))
            }
        }
        return lines.joined(separator: "\n")
    }

    @ViewBuilder
    private func placeRow(_ place: RidePlace, symbol: String, results: PassengerSearchResult? = nil) -> some View {
        let card: PassengerPlaceRequest? = {
            guard let results, let scope = passengerScope else { return nil }
            return PassengerPlaceRequest(hit: place, scope: scope, target: target, contextKey: results.contextKeys[place.id])
        }()
        HStack(spacing: 0) {
            Button {
                if store.isConnected && (target == .pickup || target == .destination) {
                    openPin(from: place)
                } else {
                    select(place)
                }
            } label: {
                SpectorPlaceRow(icon: symbol, title: place.name, detail: rowDetail(place, results: results), chevron: card == nil)
            }
            .buttonStyle(SpectorPressStyle())
            .accessibilityIdentifier(rowIdentifier(place))
            if let card {
                Button {
                    guard !committed, !pinPicker, !atlasOpen, placeDetails == nil,
                          passengerScope == card.scope else { return }
                    abandonLocationRequest()
                    searchFocused = false
                    pendingReview = nil
                    placeDetails = card
                } label: {
                    Image(systemName: "info.circle").font(.title3)
                        .frame(width: SpectorDesign.Size.tap, height: SpectorDesign.Size.tap)
                        .contentShape(Rectangle())
                }
                .padding(.trailing, SpectorDesign.Space.xs)
                .buttonStyle(.plain)
                .accessibilityLabel(Text(verbatim: SpectorCopy.text("rideCard.title", locale: copyLocale) + " · " + place.name))
                .accessibilityIdentifier("passengerCard.open")
            }
        }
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

/// A separate sheet keeps partially edited fields away from live search.
/// Cancel leaves the original query, result identities and pin selection intact.
@MainActor
private struct PassengerAddressForm: View {
    @Environment(\.locale) private var locale
    @Environment(\.dismiss) private var dismiss
    @State private var draft: PassengerAddressFields
    let country: String?
    let apply: (PassengerAddressFields) -> Void

    init(initial: PassengerAddressFields, country: String?, apply: @escaping (PassengerAddressFields) -> Void) {
        _draft = State(initialValue: initial)
        self.country = country
        self.apply = apply
    }

    private func copy(_ key: String) -> String { SpectorCopy.text(key, locale: locale) }

    var body: some View {
        let address = draft.trimmed
        let error = address.validationError(country: country)
        NavigationStack {
            Form {
                Section {
                    TextField(copy("address.fieldCity"), text: $draft.city)
                        .accessibilityIdentifier("address.parts.city")
                    TextField(copy("address.fieldDistrict"), text: $draft.district)
                        .accessibilityIdentifier("address.parts.district")
                    TextField(copy("address.fieldStreet"), text: $draft.street)
                        .accessibilityIdentifier("address.parts.street")
                    TextField(copy("address.fieldHouse"), text: $draft.buildingNumber)
                        .keyboardType(country == "UZ" ? .default : .numberPad)
                        .accessibilityIdentifier("address.parts.house")
                } footer: {
                    Text(verbatim: copy("address.exactHelp"))
                }
                if !address.parts.isEmpty, let error {
                    Text(verbatim: copy(error)).foregroundStyle(.secondary)
                }
                Button(copy("address.exactSearch")) {
                    guard error == nil else { return }
                    apply(address)
                    dismiss()
                }
                .disabled(error != nil)
                .accessibilityIdentifier("address.parts.submit")
            }
            .autocorrectionDisabled()
            .scrollDismissesKeyboard(.interactively)
            .navigationTitle(copy("address.byParts"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button(copy("common.back")) { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button(copy("common.clear")) { draft = .init() }.disabled(address.parts.isEmpty)
                }
            }
        }
    }
}
