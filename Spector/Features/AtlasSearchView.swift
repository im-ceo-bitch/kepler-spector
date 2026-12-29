import SwiftUI

@MainActor
struct AtlasSearchView: View {
    let directory: AtlasDirectory
    let center: GeoPoint
    let onFavorite: (AtlasFavorite) -> Void
    let openTool: (AtlasSearchTool, AtlasDiscoveryKind?) -> Void
    let onSelect: (AtlasAddressResult) -> Void
    @Environment(\.locale) private var locale
    @EnvironmentObject private var saved: AtlasSavedModel
    @State private var choices: [String] = []
    @State private var query: AtlasAddressQuery
    @State private var results: [AtlasAddressResult] = []
    @State private var completed: AtlasAddressQuery?
    @State private var failed = false
    @FocusState private var focused: Field?
    private enum Field { case name, number }

    init(directory: AtlasDirectory, center: GeoPoint, start: AtlasAddressQuery,
         onFavorite: @escaping (AtlasFavorite) -> Void,
         openTool: @escaping (AtlasSearchTool, AtlasDiscoveryKind?) -> Void,
         onSelect: @escaping (AtlasAddressResult) -> Void) {
        self.directory = directory
        self.center = center
        self.onFavorite = onFavorite
        self.openTool = openTool
        self.onSelect = onSelect
        _query = State(initialValue: start)
    }

    private var region: AtlasCatalog.Region { directory.region }
    private var pending: Bool { query.ready && completed != query }
    private var scopes: [AtlasScope] { region.overview ? [.all, .cities] : AtlasScope.allCases }
    private var prompt: String {
        switch query.scope {
        case .cities: return copy("address.fieldCity")
        case .areas: return copy("addressBook.areas")
        case .streets, .houses: return copy("address.fieldStreet")
        case .all: return copy(region.overview ? "address.fieldCity" : "atlas.search")
        }
    }
    private func copy(_ key: String) -> String { SpectorCopy.text(key, locale: locale) }

    var body: some View {
        Group {
            VStack(spacing: 0) {
                fields
                scopesBar
                if let area = query.area {
                    Button {
                        query.area = nil
                        query.limit = 24
                    } label: {
                        HStack {
                            Image(systemName: "scope")
                            Text(verbatim: copy("addressBook.radius") + " · " + area.title)
                                .multilineTextAlignment(.leading)
                            Spacer()
                            Image(systemName: "xmark.circle.fill")
                        }.font(.subheadline).padding(.horizontal).frame(minHeight: 44)
                    }.accessibilityIdentifier("atlas.removeArea")
                }
                List {
                    if region.overview || query.scope == .areas || query.scope == .houses {
                        Text(verbatim: copy(region.overview ? "addressBook.overview" :
                            (query.scope == .areas ? "addressBook.areaHint" : "addressBook.houseHint")))
                            .font(.footnote).foregroundStyle(.secondary).listRowSeparator(.hidden)
                    }
                    if query.scope == .all {
                        shortcuts
                    }
                    if !query.ready {
                        Text(verbatim: copy("atlas.hint")).foregroundStyle(.secondary)
                    } else if !pending {
                        if !choices.isEmpty {
                            AtlasSpellingOptions(choices: choices) { proposal in
                                query.text = proposal
                                query.limit = 24
                                focused = nil
                            }
                        }
                        if region.id.hasPrefix("sa-") && query.resemblesSaudiCode {
                            Text(verbatim: copy("address.shortAddressUnavailable")).foregroundStyle(.secondary)
                        } else if failed {
                            Text(verbatim: copy("address.searchUnavailable"))
                        } else if results.isEmpty && choices.isEmpty && bookmarks.isEmpty {
                            Text(verbatim: copy(query.scope == .houses ? "addressBook.noHouse" : "atlas.none"))
                                .foregroundStyle(.secondary)
                        }
                        ForEach(results) { result in
                            if query.scope == .streets, let name = result.place.street, result.place.hasStreetNumber {
                                streetGroup(name)
                            } else {
                                row(result)
                            }
                        }
                        if results.count == query.limit && query.limit < 240 {
                            Button(copy("addressBook.more")) { query.limit += 24 }
                        }
                    }
                }
                .listStyle(.plain).scrollDismissesKeyboard(.interactively)
            }
            .navigationTitle(copy("atlas." + region.id)).navigationBarTitleDisplayMode(.inline)
            .onAppear { focused = query.lockedStreet != nil ? .number : (query.scope == .all ? .name : nil) }
            .task(id: query) { await refresh(query) }
        }
    }

    private var bookmarks: [AtlasFavorite] {
        guard query.scope == .all, query.ready, !query.plan(for: region.id).invalid else { return [] }
        return Array(saved.items.lazy.filter { item in
            guard directory.allowRegionChange || item.regionID == region.id,
                  let source = directory.catalog.regions.first(where: { $0.id == item.regionID }),
                  item.isCurrent(in: source) else { return false }
            return item.matches(query.text)
        }.prefix(3))
    }

    @ViewBuilder private var shortcuts: some View {
        if query.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            HStack(spacing: 24) {
                if !region.overview {
                    Button { focused = nil; openTool(.nearby, nil) } label: {
                        Label(copy("near.title"), systemImage: "scope").frame(minHeight: 44)
                    }.accessibilityIdentifier("atlas.search.nearby")
                }
                Button { focused = nil; openTool(.favorites, nil) } label: {
                    Label(copy("favorites.title"), systemImage: "star").frame(minHeight: 44)
                }.accessibilityIdentifier("atlas.search.favorites")
            }.buttonStyle(.borderless).font(.body.weight(.medium))
            if !region.overview {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 16) {
                        ForEach([AtlasDiscoveryKind.coffee, .food, .hotel, .fuel, .pharmacy, .worship], id: \.self) { kind in
                            Button { focused = nil; openTool(.nearby, kind) } label: {
                                VStack(spacing: 6) {
                                    Image(systemName: kind.icon).font(.body)
                                        .foregroundStyle(Color.accentColor).frame(width: 44, height: 44)
                                        .background(Color.accentColor.opacity(0.1), in: Circle())
                                    Text(verbatim: copy(kind.key)).font(.footnote)
                                }
                            }.buttonStyle(.plain).accessibilityIdentifier("atlas.shortcut." + kind.rawValue)
                        }
                    }
                }.listRowSeparator(.hidden)
            }
        } else {
            if !region.overview, let kind = AtlasDiscoveryKind.shortcut(query.text) {
                Button { focused = nil; openTool(.nearby, kind) } label: {
                    Label(copy(kind.key) + " · " + copy("near.title"), systemImage: kind.icon).frame(minHeight: 44)
                }.buttonStyle(.borderless).accessibilityIdentifier("atlas.categoryShortcut")
            }
            if query.ready, !bookmarks.isEmpty {
                ForEach(bookmarks) { item in
                    Button { onFavorite(item) } label: {
                        HStack {
                            Image(systemName: "star.fill").foregroundStyle(Color.accentColor)
                            VStack(alignment: .leading, spacing: 3) {
                                Text(verbatim: item.kind == "pin" ? (item.label ?? copy("atlas.pin")) : item.title)
                                    .font(.headline)
                                let door = item.doorNumber.map { " · " + copy("atlas.entrance") + " " + String($0) } ?? ""
                                Text(verbatim: copy("atlas." + item.regionID) + door).font(.footnote).foregroundStyle(.secondary)
                            }
                        }.frame(minHeight: 44)
                    }.buttonStyle(.plain).accessibilityIdentifier("atlas.savedMatch")
                }
            }
        }
    }

    private var fields: some View {
        VStack(spacing: 8) {
            HStack(spacing: 8) {
                Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
                if let name = query.lockedStreet {
                    Text(verbatim: name).frame(maxWidth: .infinity, alignment: .leading)
                } else {
                    TextField(prompt, text: $query.text)
                        .focused($focused, equals: .name).autocorrectionDisabled().submitLabel(.search)
                        .accessibilityIdentifier("atlas.query")
                        .onSubmit { focused = nil }
                }
                if pending { ProgressView().controlSize(.small) }
                if !query.text.isEmpty || query.lockedStreet != nil {
                    Button {
                        query.text = ""
                        query.street = nil
                        query.streetName = nil
                        focused = .name
                    } label: { Image(systemName: "xmark.circle.fill").foregroundStyle(.secondary) }
                        .accessibilityLabel(copy("atlas.clear"))
                }
            }
            if query.scope == .houses {
                Divider()
                HStack {
                    Image(systemName: "number").foregroundStyle(.secondary)
                    TextField(copy("address.fieldHouse"), text: $query.number)
                        .autocorrectionDisabled().textInputAutocapitalization(.never)
                        .focused($focused, equals: .number).submitLabel(.search)
                        .accessibilityIdentifier("atlas.number")
                        .onSubmit { focused = nil }
                    if !query.number.isEmpty {
                        Button { query.number = "" } label: { Image(systemName: "xmark.circle.fill").foregroundStyle(.secondary) }
                            .accessibilityLabel(copy("atlas.clear"))
                    }
                }
            }
        }
        .onChange(of: query.text) { _, _ in query.limit = 24 }
        .onChange(of: query.number) { _, _ in query.limit = 24 }
        .padding(12).background(.quaternary, in: RoundedRectangle(cornerRadius: 16))
        .padding(.horizontal).padding(.top, 8)
    }

    private var scopesBar: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 6) {
                ForEach(scopes, id: \.rawValue) { scope in
                    let active = scope == query.scope
                    Button {
                        guard !active else { return }
                        query = AtlasAddressQuery(text: query.text, scope: scope,
                            area: scope == .houses || scope == .streets ? query.area : nil, language: query.language)
                        focused = nil
                    } label: {
                        Text(verbatim: copy("addressBook." + scope.rawValue))
                            .font(.subheadline.weight(.medium))
                            .foregroundStyle(active ? Color(uiColor: .systemBackground) : Color.primary)
                            .padding(.horizontal, 13).padding(.vertical, 8)
                            .background(active ? Color.primary : Color(uiColor: .secondarySystemFill), in: Capsule())
                            .frame(minHeight: 44)
                    }.buttonStyle(.plain).accessibilityAddTraits(active ? .isSelected : [])
                        .accessibilityIdentifier("atlas.scope." + scope.rawValue)
                }
            }.padding(.horizontal).padding(.vertical, 4)
        }.accessibilityIdentifier("atlas.scopes")
    }

    private func streetGroup(_ name: String) -> some View {
        Button {
            query = AtlasAddressQuery(scope: .houses, area: query.area, streetName: name, language: query.language)
            focused = .number
        } label: {
            HStack {
                VStack(alignment: .leading, spacing: 5) {
                    Text(verbatim: name).font(.headline)
                    Text(verbatim: copy("addressBook.streetHouses")).font(.subheadline).foregroundStyle(.secondary)
                }
                Spacer()
                Image(systemName: "chevron.forward").foregroundStyle(.secondary)
            }.multilineTextAlignment(.leading).contentShape(Rectangle())
        }.buttonStyle(.plain).accessibilityIdentifier("atlas.streetGroup")
    }

    private func row(_ result: AtlasAddressResult) -> some View {
        let place = result.place
        let outsideRoads = result.regionID == "sa-national" && !directory.catalog.regions.contains {
            $0.graph_sha256 != nil && $0.id.hasPrefix("sa-") && $0.contains(place.point)
        }
        let distance = place.metres(from: query.area?.point ?? query.street?.point ?? center)
        let distanceLabel = distance < 1000
            ? String(format: copy("address.distanceM"), locale: locale, Double(distance))
            : String(format: copy("address.distanceKm"), locale: locale, Double(distance) / 1000)
        return HStack {
            Button { onSelect(result) } label: {
                VStack(alignment: .leading, spacing: 5) {
                    Text(verbatim: place.title).font(.headline).multilineTextAlignment(.leading)
                    if let address = place.address, address != place.title {
                        Text(verbatim: address).font(.subheadline).multilineTextAlignment(.leading)
                    }
                    Text(verbatim: copy(place.categoryKey) + " · " + copy("atlas." + result.regionID))
                        .font(.subheadline).foregroundStyle(.secondary)
                    if place.addressText != nil && !place.hasStreetNumber {
                        Text(verbatim: copy("atlas.textOnly")).font(.caption).foregroundStyle(.secondary)
                    }
                    Text(verbatim: outsideRoads ? distanceLabel + " · " + copy("route.unavailable") : distanceLabel)
                        .font(.caption).foregroundStyle(.secondary)
                    if place.hasStreetNumber && results.contains(where: { $0.id != result.id && $0.place.address == place.address }) {
                        Text(verbatim: String(format: "%.5f, %.5f", locale: Locale(identifier: "en_US_POSIX"),
                                              place.point.latitude, place.point.longitude))
                            .font(.caption.monospacedDigit()).environment(\.layoutDirection, .leftToRight)
                    }
                }.frame(maxWidth: .infinity, alignment: .leading).contentShape(Rectangle())
            }.buttonStyle(.plain).accessibilityIdentifier("atlas.result." + place.id)
            if place.isArea || (place.kind == "road" && !region.overview) {
                Button {
                    if place.isArea {
                        query = AtlasAddressQuery(scope: .streets, area: place, language: query.language)
                        focused = nil
                    } else {
                        query = AtlasAddressQuery(scope: .houses, area: query.area, street: place, language: query.language)
                        focused = .number
                    }
                } label: {
                    Label(copy(place.isArea ? "addressBook.streets" : "addressBook.houses"),
                          systemImage: place.isArea ? "road.lanes" : "house")
                        .font(.footnote.weight(.semibold)).labelStyle(.titleOnly)
                        .frame(minWidth: 44, minHeight: 44)
                }.buttonStyle(.borderless).accessibilityIdentifier("atlas.browse." + place.id)
            }
        }
    }

    private func refresh(_ input: AtlasAddressQuery) async {
        choices = []
        guard input.ready else { completed = nil; results = []; return }
        do {
            try await Task.sleep(for: .milliseconds(150))
            let found = try await directory.results(input, near: center)
            try Task.checkCancellation()
            guard query == input else { return }
            // Do not delay a valid result for a correction. Keep proposals
            // separate from entries and never replace the passenger's text.
            let hints: [String]
            if !input.text.isEmpty && input.lockedStreet == nil && (found.isEmpty ||
                (input.scope == .all && found.count <= 3 && input.text.count >= 5 &&
                    found.allSatisfy { AtlasTerms.fold($0.place.title) != AtlasTerms.fold(input.text) })) {
                // Existing prefix matches remain selectable while we check for
                // a better spelling. A new query cancels this work.
                if !found.isEmpty {
                    results = found
                    completed = input
                    failed = false
                }
                hints = (try? await directory.suggestions(input, near: center)) ?? []
            } else { hints = [] }
            try Task.checkCancellation()
            guard query == input else { return }
            results = found
            choices = hints
            failed = false
            completed = input
        } catch {
            guard !Task.isCancelled && input == query else { return }
            results = []
            failed = true
            completed = input
        }
    }
}
