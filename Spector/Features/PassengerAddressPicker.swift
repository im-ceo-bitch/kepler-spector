import SwiftUI

/// Native passenger search with the local city index. The selected point is a
/// draft hint only. A carrier must validate the stop before accepting a ride.
@MainActor
struct PassengerAddressPicker: View {
    let catalog: AtlasCatalog
    let region: AtlasCatalog.Region
    let pickup: Bool
    let center: GeoPoint
    var airport = false
    let onSelect: (AtlasStop) -> Void

    @Environment(\.locale) private var locale
    @Environment(\.dismiss) private var dismiss
    @FocusState private var focused: Bool
    @State private var query = ""
    @State private var directory: AtlasDirectory?
    @State private var favorites: [AtlasFavorite] = []
    @State private var results: [AtlasPlace] = []
    @State private var suggestions: [String] = []
    @State private var completed: Search?
    @State private var issue: String?
    @State private var attempt = 0
    @State private var resolving: Task<Void, Never>?
    @State private var site: AtlasSelection?
    @State private var committed = false

    private struct Search: Equatable {
        let text, language: String
        let region: AtlasCatalog.Region
        let center: GeoPoint
        let airport: Bool
        let attempt: Int
    }

    private var search: Search {
        Search(text: query.trimmingCharacters(in: .whitespacesAndNewlines),
               language: locale.language.languageCode?.identifier ?? "en", region: region,
               center: region.contains(center) ? center : region.anchor, airport: airport, attempt: attempt)
    }
    private func copy(_ key: String) -> String { SpectorCopy.text(key, locale: locale) }

    var body: some View {
        let request = search
        NavigationStack {
            VStack(spacing: SpectorDesign.Space.sm) {
                searchBar.padding(.horizontal, SpectorDesign.Space.page)
                ScrollView {
                    VStack(alignment: .leading, spacing: SpectorDesign.Space.lg) {
                        if !airport && request.text.isEmpty && region.contains(center) {
                            SpectorSurfaceCard {
                                Button(action: chooseCenter) {
                                    SpectorPlaceRow(icon: "scope", title: copy("near.center"),
                                                    detail: copy("atlas." + region.id))
                                }
                                .buttonStyle(SpectorPressStyle()).accessibilityIdentifier("guest.center")
                            }
                        }
                        if completed == request { matches(request) }
                        else { ProgressView(copy("address.searching")).frame(maxWidth: .infinity) }
                    }
                    .padding(.horizontal, SpectorDesign.Space.page).padding(.bottom, SpectorDesign.Space.lg)
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
                .scrollDismissesKeyboard(.interactively)
                .scrollBounceBehavior(.basedOnSize)
            }
            .padding(.top, SpectorDesign.Space.xs)
            .background(Color.spectorPage)
            .navigationTitle(copy(airport ? "address.airportTitle" : (pickup ? "address.pickup" : "address.destination")))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(copy("common.close")) { cancelLookup(); dismiss() }
                        .accessibilityIdentifier("address.close")
                }
            }
            .navigationDestination(isPresented: Binding(get: { site != nil }, set: { if !$0 { site = nil } })) {
                if let site { entrances(site) }
            }
        }
        .task(id: request) { await refresh(request) }
        .onChange(of: request) { previous, current in
            cancelLookup()
            if previous.region != current.region { site = nil }
        }
        .onDisappear { cancelLookup() }
    }

    private var searchBar: some View {
        HStack(spacing: SpectorDesign.Space.sm) {
            Image(systemName: "magnifyingglass").font(.body.weight(.semibold))
                .foregroundStyle(.secondary).accessibilityHidden(true)
            TextField(copy(airport ? "address.airportSearch" : "atlas.search"), text: $query)
                .textFieldStyle(.plain).autocorrectionDisabled().textInputAutocapitalization(.words)
                .focused($focused).submitLabel(.search).onSubmit { focused = false }
                .accessibilityIdentifier("address.query")
            if resolving != nil { ProgressView().controlSize(.small) }
            if !query.isEmpty {
                Button { query = ""; focused = true } label: {
                    Image(systemName: "xmark.circle.fill").font(.title3).foregroundStyle(.secondary)
                        .frame(width: SpectorDesign.Size.tap, height: SpectorDesign.Size.tap)
                }
                .buttonStyle(.plain).accessibilityLabel(copy("address.clearSearch"))
                .accessibilityIdentifier("address.query.clear")
            }
        }
        .padding(.horizontal, SpectorDesign.Size.controlInset)
        .frame(minHeight: SpectorDesign.Size.primary)
        .background(Color.spectorCard, in: Capsule())
        .overlay { Capsule().strokeBorder(Color.spectorLine, lineWidth: focused ? 1.4 : 0.7).allowsHitTesting(false) }
    }

    @ViewBuilder private func matches(_ request: Search) -> some View {
        if let issue {
            VStack(alignment: .leading, spacing: 8) {
                Text(verbatim: copy(issue)).foregroundStyle(.secondary)
                Button(copy("common.retry")) { attempt += 1 }.frame(minHeight: 44)
            }
        } else {
            if !favorites.isEmpty {
                group(copy("favorites.title")) {
                    ForEach(favorites) { item in
                        Button { inspect(favorite: item) } label: {
                            SpectorPlaceRow(icon: "star.fill", title: item.title,
                                detail: item.doorNumber.map { copy("atlas.entrance") + " " + $0.formatted(.number.locale(locale)) })
                        }.buttonStyle(SpectorPressStyle()).accessibilityIdentifier("guest.favorite." + item.id)
                    }
                }
            }
            if !suggestions.isEmpty {
                AtlasSpellingOptions(choices: suggestions) { query = $0; focused = false }
            }
            if !results.isEmpty {
                let title = request.text.isEmpty ? (airport ? "near.airport" : "atlas.nearby") : "address.results"
                group(copy(title)) {
                    ForEach(results) { place in
                        if place.id != results.first?.id { Divider().padding(.leading, 70) }
                        Button { inspect(place: place) } label: {
                            SpectorPlaceRow(icon: place.categoryIcon, title: place.title,
                                            detail: detail(place, origin: request.center))
                        }.buttonStyle(SpectorPressStyle()).accessibilityIdentifier("guest.result." + place.id)
                    }
                }
            } else if suggestions.isEmpty && favorites.isEmpty {
                Text(verbatim: copy(emptyMessage(request))).foregroundStyle(.secondary)
            }
        }
    }

    private func group<Rows: View>(_ title: String, @ViewBuilder rows: () -> Rows) -> some View {
        VStack(alignment: .leading, spacing: SpectorDesign.Space.xs) {
            Text(verbatim: title).font(.headline).accessibilityAddTraits(.isHeader)
                .padding(.horizontal, SpectorDesign.Space.xs)
            SpectorSurfaceCard { VStack(spacing: 0, content: rows) }
        }
    }

    private func emptyMessage(_ request: Search) -> String {
        if request.text.isEmpty { return airport ? "address.airportEmpty" : "near.empty" }
        let input = AtlasAddressQuery(text: request.text)
        if region.id.hasPrefix("sa-") && input.resemblesSaudiCode { return "address.shortAddressUnavailable" }
        return input.ready ? "address.noResults" : "atlas.hint"
    }

    private func detail(_ place: AtlasPlace, origin: GeoPoint) -> String {
        let metres = Double(place.metres(from: origin))
        let distance = metres < 1000 ? String(format: copy("address.distanceM"), locale: locale, metres) :
            String(format: copy("address.distanceKm"), locale: locale, metres / 1000)
        let address = place.address.flatMap { $0 == place.title || $0.isEmpty ? nil : $0 }
        return (address ?? copy(place.categoryKey)) + " · " + distance
    }

    private func refresh(_ request: Search) async {
        do {
            if !request.text.isEmpty { try await Task.sleep(for: .milliseconds(150)) }
            guard !region.overview else { throw AtlasFailure.unavailable }
            let source: AtlasDirectory
            if let directory, directory.region == region { source = directory }
            else {
                let index = try await catalog.openIndex(region)
                try Task.checkCancellation()
                source = AtlasDirectory(catalog: catalog, region: region, index: index, allowRegionChange: false)
                directory = source
            }
            let input = AtlasAddressQuery(text: request.text, language: request.language)
            let found: [AtlasPlace]
            if request.text.isEmpty {
                if airport { found = try await source.index.passengerAirports(language: request.language) }
                else {
                    let local = try await source.index.discover(at: request.center, radius: 1000)
                    found = local.rows.prefix(8).map { $0.place.localized(request.language) }
                }
            } else {
                found = try await source.results(input, near: request.center).map(\.place)
            }
            let saved = (try? await AtlasFavorites.shared.list(region: region)) ?? []
            guard !Task.isCancelled, search == request else { return }
            issue = nil
            results = found
            suggestions = []
            let showFavorites = !airport && (request.text.isEmpty || !input.plan(for: region.id).invalid)
            favorites = showFavorites
                ? Array(saved.lazy.filter { $0.isCurrent(in: request.region) && $0.matches(request.text) }.prefix(3))
                : []
            completed = request
            if found.isEmpty && input.ready {
                let choices = (try? await source.suggestions(input, near: request.center)) ?? []
                guard !Task.isCancelled, search == request else { return }
                suggestions = choices
            }
        } catch {
            guard !Task.isCancelled, search == request else { return }
            issue = "address.searchUnavailable"
            completed = request
        }
    }

    private func chooseCenter() {
        guard region.contains(center) else { return }
        let point = AtlasPlace(id: "", kind: "pin", title: copy("atlas.pin"), point: center, source: "Spector")
        finish(AtlasSelection(place: point, doors: [], nearby: [], indexed: false), door: nil)
    }

    private func cancelLookup() { resolving?.cancel(); resolving = nil }

    private func inspect(place: AtlasPlace? = nil, favorite: AtlasFavorite? = nil) {
        guard let directory, completed == search, !committed else { return }
        cancelLookup()
        let request = search
        focused = false
        resolving = Task {
            do {
                let selection: AtlasSelection
                let door: AtlasDoor?
                if let favorite {
                    (selection, door) = try await directory.index.resolveFavorite(favorite, language: request.language,
                                                                                  pinTitle: copy("atlas.pin"))
                } else if let place {
                    let card = try await directory.index.inspect(place, language: request.language)
                    guard card.indexed, card.place.id == place.id, card.place.point.represents(place.point)
                    else { throw AtlasFailure.index }
                    selection = card
                    door = nil
                } else { throw AtlasFailure.index }
                guard !Task.isCancelled, search == request else { return }
                resolving = nil
                if door == nil && !selection.doors.isEmpty { site = selection }
                else { finish(selection, door: door) }
            } catch {
                guard !Task.isCancelled, search == request else { return }
                resolving = nil
                issue = favorite == nil ? "address.searchUnavailable" : "favorites.stale"
            }
        }
    }

    private func entrances(_ selection: AtlasSelection) -> some View {
        ScrollView {
            group(selection.place.title) {
                ForEach(selection.badges(selected: nil), id: \.door.id) { item in
                    Button { finish(selection, door: item.door) } label: {
                        let label = copy(item.door.main ? "atlas.mainEntrance" : "atlas.entrance")
                        SpectorPlaceRow(icon: "door.left.hand.open",
                                        title: label + " " + item.number.formatted(.number.locale(locale)),
                                        detail: copy(item.door.linked ? "atlas.linked" : "atlas.uncertain"))
                    }
                    .buttonStyle(SpectorPressStyle()).accessibilityIdentifier("guest.door." + String(item.number))
                    Divider().padding(.leading, 70)
                }
                Button { finish(selection, door: nil) } label: {
                    SpectorPlaceRow(icon: "mappin", title: copy("card.point"), detail: selection.place.address)
                }
                .buttonStyle(SpectorPressStyle()).accessibilityIdentifier("guest.site")
            }.padding(SpectorDesign.Space.page)
        }
        .background(Color.spectorPage)
        .navigationTitle(copy("card.allDoors")).navigationBarTitleDisplayMode(.inline)
    }

    private func finish(_ selection: AtlasSelection, door: AtlasDoor?) {
        guard !committed else { return }
        guard let stop = AtlasStop(selection, door: door, region: region) else {
            site = nil; issue = "favorites.stale"; return
        }
        committed = true
        cancelLookup()
        selectionHaptic()
        onSelect(stop)
        dismiss()
    }
}

private extension AtlasIndex {
    /// The airport shortcut covers the entire city, including terminals beyond
    /// the usual one-kilometre nearby radius. Never synthesize a location.
    func passengerAirports(language: String) throws -> [AtlasPlace] {
        try withDatabase { db in
            let sql = "SELECT " + columns + " FROM cards c WHERE c.kind='airport' ORDER BY c.title,c.id LIMIT 64"
            let items = try rows(db, sql, [], card)
            func priority(_ place: AtlasPlace) -> Int {
                let names = ([place.title] + place.aliases).map(AtlasTerms.fold)
                if names.contains(where: { $0.contains("international airport") || $0.contains("xalqaro aeroporti") }) { return 0 }
                if names.contains(where: { $0.hasPrefix("terminal ") || $0.contains("airlines") }) { return 1 }
                return 2
            }
            // The airport category also contains cargo facilities and air
            // bases. Suggest only labeled international airports and passenger
            // terminals. Typed queries still search the complete directory.
            let ranked = items.map { (priority($0), $0) }.filter { $0.0 < 2 }
            return ranked.sorted { $0.0 < $1.0 }.map { $0.1.localized(language) }
        }
    }
}
