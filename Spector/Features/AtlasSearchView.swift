import SwiftUI

@MainActor
struct AtlasSearchView: View {
    /// The source page is immutable. Changes to focus, the query or the
    /// interface locale can reuse the same set while that page stays visible.
    @MainActor private final class Results {
        let page: AtlasSearchPage
        private let region: AtlasCatalog.Region
        private lazy var eligible = page.canMap(in: region)

        init(_ page: AtlasSearchPage, in region: AtlasCatalog.Region) {
            self.page = page
            self.region = region
        }

        func showsMapButton(in region: AtlasCatalog.Region) -> Bool {
            self.region == region ? eligible : page.canMap(in: region)
        }

        lazy var repeated: Set<String> = {
            var seen = Set<String>()
            var duplicates = Set<String>()
            for result in page.address?.matches ?? [] {
                if let address = result.place.address, !seen.insert(address).inserted { duplicates.insert(address) }
            }
            return duplicates
        }()
    }

    let directory: AtlasDirectory
    private let queryLanguage: String
    let center: GeoPoint
    let onFavorite: (AtlasFavorite) -> Void
    let openTool: (AtlasSearchTool, AtlasDiscoveryKind?) -> Void
    let onSelect: (AtlasAddressResult, AtlasSearchPage) -> Void
    let onMap: (AtlasSearchPage) -> Void
    let onEdit: () -> Void
    let close: () -> Void
    @Environment(\.locale) private var locale
    @EnvironmentObject private var saved: AtlasSavedModel
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.dynamicTypeSize) private var typeSize
    @State private var appeared = false
    @State private var query: AtlasAddressQuery
    @State private var results: Results?
    @State private var delay = AtlasLookupDelay()
    @State private var failed: AtlasAddressQuery?
    @State private var submitted: AtlasAddressQuery?
    @State private var retry = 0
    @FocusState private var focused: Field?
    private enum Field { case name, number }
    private struct Lookup: Equatable {
        let query: AtlasAddressQuery
        let retry: Int
    }

    init(directory: AtlasDirectory, center: GeoPoint, start: AtlasAddressQuery, resume: AtlasSearchPage?,
         onFavorite: @escaping (AtlasFavorite) -> Void,
         openTool: @escaping (AtlasSearchTool, AtlasDiscoveryKind?) -> Void,
         onSelect: @escaping (AtlasAddressResult, AtlasSearchPage) -> Void,
         onMap: @escaping (AtlasSearchPage) -> Void, onEdit: @escaping () -> Void,
         close: @escaping () -> Void) {
        self.directory = directory
        queryLanguage = start.language
        self.center = center
        self.onFavorite = onFavorite
        self.openTool = openTool
        self.onSelect = onSelect
        self.onMap = onMap
        self.onEdit = onEdit
        self.close = close
        _query = State(initialValue: resume?.address?.query ?? start)
        if let resume, resume.address != nil {
            _results = State(initialValue: Results(resume, in: directory.region))
        } else {
            _results = State(initialValue: nil)
        }
    }

    private var page: AtlasSearchPage? { results?.page }
    private var region: AtlasCatalog.Region { directory.region }
    private var current: Bool { page?.address?.query == query && failed != query && query.ready }
    private var pending: Bool { page?.address?.query != query && failed != query && query.ready }
    private var refining: Bool {
        guard pending, var previous = page?.address?.query,
              previous.text.hasPrefix(query.text) || query.text.hasPrefix(previous.text) else { return false }
        previous.text = query.text
        previous.limit = query.limit
        return previous == query
    }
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
        VStack(spacing: 0) {
            fields.layoutPriority(1)
            scopesBar
            ScrollViewReader { proxy in
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 0) {
                        Color.clear.frame(height: 0).id("atlas.start")
                        context
                        content
                    }
                    .padding(.horizontal, 16).padding(.bottom, 16)
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
                .accessibilityIdentifier("atlas.search.results")
                .scrollDismissesKeyboard(.interactively)
                .scrollBounceBehavior(.basedOnSize)
                .onAppear {
                    guard !appeared else { return }
                    appeared = true
                    if let page, current {
                        if let row = page.selectedID { proxy.scrollTo(region.id + "/" + row, anchor: .center) }
                    } else {
                        focused = query.lockedStreet != nil ? .number : (query.scope == .all ? .name : nil)
                    }
                }
                .onChange(of: query) { old, new in
                    onEdit()
                    if submitted != new { submitted = nil }
                    var prior = old
                    prior.limit = new.limit
                    if prior != new { proxy.scrollTo("atlas.start", anchor: .top) }
                }
            }
        }
        .safeAreaInset(edge: .bottom, spacing: 0) {
            if focused == nil, current, let results, results.showsMapButton(in: region) {
                let page = results.page
                let count = min(page.rows.count, AtlasDiscoveryResult.markerLimit)
                AtlasShowResultsButton(count: count, identifier: "atlas.query.show") {
                    guard accepts(page), page.canMap(in: region) else { return }
                    onMap(page)
                }
            }
        }
        .toolbar(.hidden, for: .navigationBar)
        .onChange(of: queryLanguage, initial: true) { _, language in
            guard language != query.language else { return }
            submitted = nil
            query.language = language
        }
        .task(id: Lookup(query: query, retry: retry)) { [query] in await refresh(query) }
        .onDisappear { submitted = nil }
    }

    @ViewBuilder private var context: some View {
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
                }.font(.subheadline).frame(minHeight: 44).contentShape(Rectangle())
            }.buttonStyle(SpectorPressStyle()).accessibilityIdentifier("atlas.removeArea")
        }
        if region.overview || query.scope == .areas || query.scope == .houses {
            Text(verbatim: copy(region.overview ? "addressBook.overview" :
                (query.scope == .areas ? "addressBook.areaHint" : "addressBook.houseHint")))
                .font(.footnote).foregroundStyle(.secondary).padding(.vertical, 8)
        }
    }

    @ViewBuilder private var content: some View {
        let blank = query.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        let hasText = query.scope == .all && !blank
        let savedMatches = hasText ? bookmarks : []
        let category = hasText ? categoryShortcut : nil
        let interactive = current
        if query.scope == .all { shortcuts(savedMatches, category: category, blank: blank) }
        if !query.ready {
            if !blank {
                message("atlas.hint", icon: "magnifyingglass")
            }
        } else if failed == query {
            message("address.searchUnavailable", icon: "exclamationmark.circle")
            Button { failed = nil; retry += 1 } label: {
                Label(copy("common.retry"), systemImage: "arrow.clockwise")
                    .frame(maxWidth: .infinity, minHeight: 48).background(Color.spectorField, in: Capsule())
            }.buttonStyle(SpectorPressStyle()).accessibilityIdentifier("atlas.query.retry")
        } else if let results, let address = results.page.address, interactive || refining {
            let page = results.page
            if interactive {
                if region.id.hasPrefix("sa-") && query.resemblesSaudiCode {
                    message("address.shortAddressUnavailable", icon: "info.circle")
                } else if !address.suggestions.isEmpty {
                    AtlasSpellingOptions(choices: address.suggestions) { proposal in
                        guard accepts(page) else { return }
                        query.text = proposal
                        query.limit = 24
                        focused = nil
                    }.padding(.vertical, 8)
                } else if address.matches.isEmpty && savedMatches.isEmpty && category == nil {
                    message(query.scope == .houses ? "addressBook.noHouse" : "atlas.none",
                            icon: "magnifyingglass")
                }
            }
            let repeated = results.repeated
            ForEach(AtlasIndexedRows(address.matches)) { ranked in
                let match = ranked.item
                VStack(spacing: 0) {
                    if query.scope == .streets, let name = match.place.street, match.place.hasStreetNumber {
                        streetGroup(name, page: page)
                    } else {
                        row(match, offset: ranked.offset, repeatedAddresses: repeated, page: page)
                    }
                    if ranked.offset + 1 < address.matches.count { Divider().padding(.leading, 46) }
                }
                .id(match.id)
                .disabled(!interactive)
                .allowsHitTesting(interactive)
                .accessibilityHidden(!interactive)
                .opacity(interactive ? 1 : 0.42)
            }
            if interactive, address.matches.count == query.limit && query.limit < 240 {
                Button { if accepts(page) { query.limit += 24 } } label: {
                    Text(verbatim: copy("addressBook.more")).font(.body.weight(.medium))
                        .frame(maxWidth: .infinity, minHeight: 48)
                }.buttonStyle(SpectorPressStyle()).accessibilityIdentifier("atlas.query.more")
            }
        }
    }

    private func message(_ key: String, icon: String) -> some View {
        VStack(spacing: 10) {
            Image(systemName: icon).font(.title2).accessibilityHidden(true)
            Text(verbatim: copy(key)).font(.subheadline).multilineTextAlignment(.center)
        }
        .foregroundStyle(.secondary).frame(maxWidth: .infinity)
        .padding(.horizontal, 22).padding(.vertical, 28)
        .accessibilityIdentifier("atlas.query.message")
    }

    private var bookmarks: [AtlasFavorite] {
        guard query.scope == .all, !saved.items.isEmpty, query.ready,
              !query.plan(for: region.id).invalid else { return [] }
        return Array(saved.items.lazy.filter { item in
            guard directory.allowRegionChange || item.regionID == region.id,
                  let source = directory.catalog.regions.first(where: { $0.id == item.regionID }),
                  item.isCurrent(in: source) else { return false }
            return item.matches(query.text)
        }.prefix(3))
    }

    private var categoryShortcut: AtlasDiscoveryKind? {
        guard !region.overview, query.scope == .all else { return nil }
        return AtlasDiscoveryKind.shortcut(query.text)
    }

    private func shortcut(_ kind: AtlasDiscoveryKind, typed: Bool) -> some View {
        Button {
            guard !typed || categoryShortcut == kind else { return }
            focused = nil
            submitted = nil
            openTool(.nearby, kind)
        } label: {
            HStack(spacing: 12) {
                AtlasCategoryBadge(symbol: kind.navigatorSymbol).frame(width: 34, height: 34)
                Text(verbatim: typed ? copy(kind.key) + " · " + copy("near.title") : copy(kind.key))
                    .font(.body.weight(.medium)).multilineTextAlignment(.leading)
                Spacer(minLength: 0)
                if typed {
                    Image(systemName: "chevron.forward").font(.caption.bold()).foregroundStyle(.tertiary)
                }
            }
            .padding(.vertical, 9).frame(minHeight: 58).contentShape(Rectangle())
        }
        .buttonStyle(SpectorPressStyle())
        .accessibilityIdentifier(typed ? "atlas.categoryShortcut" : "atlas.shortcut." + kind.rawValue)
    }

    @ViewBuilder private func shortcuts(_ savedMatches: [AtlasFavorite], category: AtlasDiscoveryKind?,
                                        blank: Bool) -> some View {
        if blank {
            HStack(spacing: 10) {
                if !region.overview {
                    Button { submitted = nil; focused = nil; openTool(.nearby, nil) } label: {
                        HStack(spacing: 6) {
                            Text(verbatim: copy("near.title")).font(.title3.bold())
                            Image(systemName: "chevron.forward").font(.caption.bold()).foregroundStyle(.secondary)
                        }.frame(minHeight: 44).contentShape(Rectangle())
                    }.accessibilityIdentifier("atlas.search.nearby")
                    Spacer(minLength: 0)
                }
                Button { submitted = nil; focused = nil; openTool(.favorites, nil) } label: {
                    Label(copy("favorites.title"), systemImage: "star")
                        .font(.subheadline.weight(.medium)).frame(minHeight: 44)
                }.accessibilityIdentifier("atlas.search.favorites")
            }
            .buttonStyle(SpectorPressStyle())
            if !region.overview {
                ForEach(AtlasDiscoveryKind.allCases.filter { $0 != .all }, id: \.self) { kind in
                    VStack(spacing: 0) {
                        shortcut(kind, typed: false)
                        if kind != .park { Divider().padding(.leading, 46) }
                    }
                }
            }
        } else {
            if let category { shortcut(category, typed: true) }
            ForEach(savedMatches) { item in
                Button {
                    guard bookmarks.contains(where: { $0.id == item.id }) else { return }
                    submitted = nil
                    onFavorite(item)
                } label: {
                    HStack(spacing: 12) {
                        Image(systemName: "star.fill").foregroundStyle(.orange)
                            .frame(width: 34, height: 34).background(Color.spectorField, in: Circle())
                        VStack(alignment: .leading, spacing: 3) {
                            Text(verbatim: item.kind == "pin" ? (item.label ?? copy("atlas.pin")) : item.title)
                                .font(.body.weight(.semibold))
                            let door = item.doorNumber.map { " · " + copy("atlas.entrance") + " " + String($0) } ?? ""
                            Text(verbatim: copy("atlas." + item.regionID) + door)
                                .font(.footnote).foregroundStyle(.secondary)
                        }
                    }
                    .multilineTextAlignment(.leading)
                    .frame(maxWidth: .infinity, minHeight: 58, alignment: .leading).contentShape(Rectangle())
                }.buttonStyle(SpectorPressStyle()).accessibilityIdentifier("atlas.savedMatch")
            }
        }
    }

    private var clearLabel: some View {
        Image(systemName: "xmark.circle.fill").foregroundStyle(.secondary)
            .frame(width: 44, height: 44).contentShape(Rectangle())
    }

    // Editing after "More" must never issue a lookup or submit Return with
    // the previous page's limit, even for one render pass.
    private func field(_ key: WritableKeyPath<AtlasAddressQuery, String>) -> Binding<String> {
        Binding(get: { query[keyPath: key] }, set: { value in
            var next = query
            if next[keyPath: key] != value { next.limit = 24 }
            next[keyPath: key] = value
            query = next
        })
    }

    private var fields: some View {
        HStack(alignment: .top, spacing: 10) {
            VStack(spacing: 0) {
                HStack(spacing: 8) {
                    Group {
                        if pending { ProgressView().controlSize(.small) }
                        else { Image(systemName: "magnifyingglass").foregroundStyle(.secondary) }
                    }.frame(width: 20, height: 48)
                    if let name = query.lockedStreet {
                        Text(verbatim: name).lineLimit(2).frame(maxWidth: .infinity, alignment: .leading)
                    } else {
                        TextField(prompt, text: field(\.text))
                            .focused($focused, equals: .name).autocorrectionDisabled().submitLabel(.search)
                            .accessibilityIdentifier("atlas.query")
                            .onSubmit(submit)
                    }
                    if !query.text.isEmpty || query.lockedStreet != nil {
                        Button {
                            query.text = ""
                            query.number = ""
                            query.street = nil
                            query.streetName = nil
                            query.limit = 24
                            focused = .name
                        } label: { clearLabel }
                        .accessibilityLabel(copy("atlas.clear"))
                        .accessibilityIdentifier("atlas.query.clear")
                    }
                }
                if query.scope == .houses {
                    Divider()
                    HStack(spacing: 8) {
                        Image(systemName: "number").foregroundStyle(.secondary).frame(width: 20, height: 48)
                        TextField(copy("address.fieldHouse"), text: field(\.number))
                            .autocorrectionDisabled().textInputAutocapitalization(.never)
                            .focused($focused, equals: .number).submitLabel(.search)
                            .accessibilityIdentifier("atlas.number")
                            .onSubmit(submit)
                        if !query.number.isEmpty {
                            Button { query.number = ""; query.limit = 24; focused = .number } label: { clearLabel }
                                .accessibilityLabel(copy("atlas.clear")).accessibilityIdentifier("atlas.number.clear")
                        }
                    }
                }
            }
            .padding(.leading, 14).padding(.trailing, 4)
            .background(Color.spectorField, in: SpectorDesign.card(24))
            Button(action: close) {
                Image(systemName: "xmark").font(.system(size: 17, weight: .semibold))
                    .frame(width: 48, height: 48).background(Color.spectorField, in: Circle())
            }.accessibilityLabel(copy("common.close")).accessibilityIdentifier("atlas.sheet.close")
        }
        .buttonStyle(SpectorPressStyle())
        .padding(.horizontal, 16).padding(.top, 21).padding(.bottom, 7)
    }

    private var scopesBar: some View {
        ScrollViewReader { proxy in
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 6) {
                    ForEach(scopes, id: \.rawValue) { scope in
                        let active = scope == query.scope
                        Button {
                            guard !active else { return }
                            query = AtlasAddressQuery(text: query.text, scope: scope,
                                area: scope == .houses || scope == .streets ? query.area : nil, language: query.language)
                            focused = nil
                            RideFeedback.changed()
                        } label: {
                            Text(verbatim: copy("addressBook." + scope.rawValue))
                                .font(.subheadline.weight(.medium))
                                .foregroundStyle(active ? Color.spectorSurface : Color.primary)
                                .padding(.horizontal, 13).padding(.vertical, 8)
                                .background(active ? Color.primary : Color.spectorField, in: Capsule())
                                .animation(SpectorMotion.selection(reduceMotion: reduceMotion), value: active)
                                .frame(minHeight: 44).contentShape(Rectangle())
                        }.buttonStyle(SpectorPressStyle()).id(scope.rawValue)
                            .accessibilityAddTraits(active ? .isSelected : [])
                            .accessibilityIdentifier("atlas.scope." + scope.rawValue)
                    }
                }.padding(.horizontal, 16)
            }
            .accessibilityIdentifier("atlas.scopes")
            .onChange(of: query.scope, initial: true) { old, value in
                withAnimation(old == value ? nil : SpectorMotion.selection(reduceMotion: reduceMotion)) {
                    proxy.scrollTo(value.rawValue, anchor: .center)
                }
            }
        }
    }

    private func streetGroup(_ name: String, page: AtlasSearchPage) -> some View {
        Button {
            guard accepts(page) else { return }
            query = AtlasAddressQuery(scope: .houses, area: query.area, streetName: name, language: query.language)
            focused = .number
        } label: {
            HStack(spacing: 12) {
                AtlasCategoryBadge(symbol: "road.lanes").frame(width: 34, height: 34)
                VStack(alignment: .leading, spacing: 4) {
                    Text(verbatim: name).font(.body.weight(.medium))
                    Text(verbatim: copy("addressBook.streetHouses")).font(.subheadline).foregroundStyle(.secondary)
                }
                Spacer()
                Image(systemName: "chevron.forward").font(.caption.bold()).foregroundStyle(.tertiary)
            }.multilineTextAlignment(.leading).padding(.vertical, 10).frame(minHeight: 60).contentShape(Rectangle())
        }.buttonStyle(SpectorPressStyle()).accessibilityIdentifier("atlas.streetGroup")
    }

    private func row(_ result: AtlasAddressResult, offset: Int, repeatedAddresses: Set<String>,
                     page: AtlasSearchPage) -> some View {
        let place = result.place
        let outsideRoads = result.regionID == "sa-national" && !directory.catalog.regions.contains {
            $0.graph_sha256 != nil && $0.id.hasPrefix("sa-") && $0.contains(place.point)
        }
        // Address rows follow directory order even for a mixed-region page.
        // A sheet reopened at a different center needs a fresh measurement.
        let distance = page.origin == center ? page.rows[offset].metres :
            place.metres(from: query.area?.point ?? query.street?.point ?? center)
        let distanceLabel = distance < 1000
            ? String(format: copy("address.distanceM"), locale: locale, Double(distance))
            : String(format: copy("address.distanceKm"), locale: locale, Double(distance) / 1000)
        let listed = place.address
        let address = listed.flatMap { $0 == place.title || $0.isEmpty ? nil : $0 }
        let context = copy(place.categoryKey) + " · " + copy("atlas." + result.regionID)
        let names = place.cardTitles(language: query.language)
        let layout = typeSize.isAccessibilitySize
            ? AnyLayout(VStackLayout(alignment: .leading, spacing: 0)) : AnyLayout(HStackLayout(spacing: 8))
        return layout {
            Button {
                guard accepts(page) else { return }
                submitted = nil
                focused = nil
                onSelect(result, page.selecting(place.id))
            } label: {
                HStack(spacing: 12) {
                    AtlasCategoryBadge(symbol: place.categoryIcon).frame(width: 34, height: 34)
                    VStack(alignment: .leading, spacing: 3) {
                        Text(verbatim: names.first ?? place.title).font(.body.weight(.medium))
                        if let other = names.dropFirst().first {
                            Text(verbatim: other).font(.subheadline).foregroundStyle(.secondary)
                        }
                        Text(verbatim: distanceLabel + " · " + (address ?? context))
                            .font(.subheadline).foregroundStyle(.secondary)
                        if address != nil, result.regionID != region.id {
                            Text(verbatim: context).font(.caption).foregroundStyle(.secondary)
                        }
                        if place.addressText != nil && !place.hasStreetNumber {
                            Text(verbatim: copy("atlas.textOnly")).font(.caption).foregroundStyle(.secondary)
                        }
                        if outsideRoads {
                            Text(verbatim: copy("route.unavailable")).font(.caption).foregroundStyle(.secondary)
                        }
                        if place.hasStreetNumber, let address = listed, repeatedAddresses.contains(address) {
                            Text(verbatim: String(format: "%.5f, %.5f", locale: Locale(identifier: "en_US_POSIX"),
                                                  place.point.latitude, place.point.longitude))
                                .font(.caption.monospacedDigit()).environment(\.layoutDirection, .leftToRight)
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
                .multilineTextAlignment(.leading).fixedSize(horizontal: false, vertical: true)
                .padding(.vertical, 10).frame(minHeight: 64).contentShape(Rectangle())
            }
            .buttonStyle(SpectorPressStyle())
            .accessibilityValue(Text(verbatim: address != nil && result.regionID == region.id ? context : ""))
            .accessibilityIdentifier("atlas.result." + place.id)
            if place.isArea || (place.kind == "road" && !region.overview) {
                Button {
                    guard accepts(page) else { return }
                    if place.isArea {
                        query = AtlasAddressQuery(scope: .streets, area: place, language: query.language)
                        focused = nil
                    } else {
                        query = AtlasAddressQuery(scope: .houses, area: query.area, street: place, language: query.language)
                        focused = .number
                    }
                } label: {
                    Text(verbatim: copy(place.isArea ? "addressBook.streets" : "addressBook.houses"))
                        .font(.footnote.weight(.semibold)).padding(.horizontal, 12).padding(.vertical, 9)
                        .background(Color.spectorField, in: Capsule())
                        .frame(minWidth: 44, minHeight: 44).contentShape(Rectangle())
                }.buttonStyle(SpectorPressStyle()).accessibilityIdentifier("atlas.browse." + place.id)
            }
        }
    }

    private func accepts(_ candidate: AtlasSearchPage) -> Bool {
        current && page?.id == candidate.id && candidate.address?.query == query
    }

    private func submit() {
        focused = nil
        guard query.ready else { return }
        if pending {
            // Return can arrive before debounce or the SQLite read finishes.
            submitted = query
            delay.submit()
        } else if let page, accepts(page), page.canMap(in: region) {
            onMap(page)
        }
    }

    private func publish(_ next: AtlasSearchPage) {
        guard let address = next.address, address.query == query else { return }
        failed = nil
        results = Results(next, in: region)
        if submitted == address.query {
            submitted = nil
            if next.canMap(in: region) { onMap(next) }
        }
    }

    private func refresh(_ input: AtlasAddressQuery) async {
        guard !Task.isCancelled, input == query else { return }
        guard input.ready else { results = nil; failed = nil; return }
        if current { return }
        do {
            // Load more, scope changes and explicit submit are discrete
            // actions. Coalesce typing, including edits to the house number.
            let previous = page?.address?.query
            let typed = !input.text.isEmpty || !input.number.isEmpty
            if typed, submitted != input, previous?.text != input.text || previous?.number != input.number {
                try await delay.wait(.milliseconds(150))
            }
            guard !Task.isCancelled, input == query else { return }
            let found = try await directory.results(input, near: center)
            try Task.checkCancellation()
            guard query == input else { return }
            let checkSpelling = !input.text.isEmpty && input.lockedStreet == nil && (found.isEmpty ||
                (input.scope == .all && found.count <= 3 && input.text.count >= 5 &&
                    found.allSatisfy { AtlasTerms.fold($0.place.title) != AtlasTerms.fold(input.text) }))
            // Never hold up valid rows for spelling. Do not show an empty
            // state between the last keystroke and a possible correction.
            if !found.isEmpty || !checkSpelling {
                publish(AtlasSearchPage(query: input, origin: center, matches: found, suggestions: []))
            }
            if checkSpelling {
                let hints = (try? await directory.suggestions(input, near: center)) ?? []
                try Task.checkCancellation()
                guard query == input, !hints.isEmpty || found.isEmpty else { return }
                publish(AtlasSearchPage(query: input, origin: center, matches: found, suggestions: hints))
            }
        } catch {
            guard !Task.isCancelled, input == query else { return }
            submitted = nil
            results = nil
            failed = input
        }
    }
}

extension AtlasDiscoveryKind {
    var navigatorSymbol: String { self == .bank ? "banknote.fill" : icon }
}

struct AtlasShowResultsButton: View {
    let count: Int
    let identifier: String
    let action: () -> Void
    @Environment(\.locale) private var locale

    var body: some View {
        Button(action: action) {
            Label(SpectorCopy.text("near.map", locale: locale) + " · " + count.formatted(.number.locale(locale)),
                  systemImage: "map")
                .font(.body.weight(.semibold)).multilineTextAlignment(.center)
                .foregroundStyle(Color.spectorSurface)
                .padding(.vertical, 10).padding(.horizontal, 16)
                .frame(maxWidth: .infinity, minHeight: 50)
                .background(Color.primary, in: Capsule()).contentShape(Capsule())
        }
        .buttonStyle(SpectorPressStyle())
        .padding(.horizontal, 16).padding(.vertical, 8).background(Color.spectorSurface)
        .accessibilityIdentifier(identifier)
    }
}
