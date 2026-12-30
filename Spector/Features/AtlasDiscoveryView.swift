import SwiftUI
import Combine
import CoreLocation

enum AtlasSearchTool: String, Hashable { case search, nearby, favorites }

/// Keep place identity independent of rank. A wider page shares the array's
/// existing storage instead of materializing all (offset, item) pairs again.
struct AtlasIndexedRows<Item: Identifiable>: RandomAccessCollection {
    typealias Index = Int

    struct Element: Identifiable {
        let offset: Int
        let item: Item
        var id: Item.ID { item.id }
    }

    private let items: [Item]
    let startIndex = 0
    let endIndex: Int

    init(_ items: [Item], limit: Int? = nil) {
        self.items = items
        endIndex = Swift.min(items.count, Swift.max(0, limit ?? items.count))
    }

    subscript(index: Int) -> Element { Element(offset: index, item: items[index]) }
}

/// Return wakes just the keystroke delay. The view task continues to own
/// the database read, including when Return arrives during an ongoing read.
@MainActor
final class AtlasLookupDelay {
    private var pending: Task<Void, Never>?

    func wait(_ duration: Duration) async throws {
        try Task.checkCancellation()
        let timer = Task<Void, Never> {
            do { try await Task.sleep(for: duration) } catch {}
        }
        pending = timer
        defer { if pending == timer { pending = nil } }
        await withTaskCancellationHandler {
            await timer.value
        } onCancel: {
            timer.cancel()
        }
        try Task.checkCancellation()
    }

    func submit() { pending?.cancel() }
}

/// Every exit from search has an explicit destination. A result opens a
/// card, never a purchase, a passenger stop or an automatically started trip.
@MainActor
struct AtlasSearchSheet: View {
    let directory: AtlasDirectory
    let center: GeoPoint
    let start: AtlasAddressQuery
    let tool: AtlasSearchTool
    let nearby: AtlasDiscoveryQuery?
    let selected: (GeoPoint, String)?
    let resume: AtlasSearchPage?
    let onEdit: () -> Void
    let onSelect: (AtlasAddressResult, AtlasSearchPage) -> Void
    let onFavorite: (AtlasFavorite) -> Void
    let onMap: (AtlasSearchPage) -> Void
    let onNearby: (AtlasDiscoveryResult, AtlasPlace) -> Void
    let onClose: () -> Void
    @Environment(\.locale) private var locale
    @State private var path = [AtlasSearchTool]()
    @State private var category: AtlasDiscoveryKind?

    private var initial: AtlasDiscoveryQuery {
        if let category { return AtlasDiscoveryQuery(center: center, category: category, language: start.language) }
        return nearby ?? AtlasDiscoveryQuery(center: center, language: start.language)
    }

    var body: some View {
        NavigationStack(path: $path) {
            content(tool)
                .navigationDestination(for: AtlasSearchTool.self) { content($0) }
        }
        .onChange(of: path) { _, _ in onEdit() }
    }

    private var closeButton: some View {
        Button(action: onClose) {
            Image(systemName: "xmark").font(.body.weight(.medium))
                .frame(width: 44, height: 44).contentShape(Rectangle())
        }
        .accessibilityLabel(SpectorCopy.text("common.close", locale: locale))
        .accessibilityIdentifier("atlas.sheet.close")
    }

    @ViewBuilder private func content(_ target: AtlasSearchTool) -> some View {
        switch target {
        case .search:
            AtlasSearchView(directory: directory, center: center, start: start, resume: resume,
                            onFavorite: onFavorite, openTool: { next, kind in
                onEdit()
                category = kind
                path.append(next)
            }, onSelect: onSelect, onMap: onMap, onEdit: onEdit, close: onClose)
        case .nearby:
            AtlasDiscoveryView(index: directory.index, region: directory.region, mapCenter: center, selected: selected,
                               initial: initial, resume: resume, onMap: onMap, onNearby: onNearby, onEdit: onEdit)
                .toolbar(.visible, for: .navigationBar)
                .toolbar { ToolbarItem(placement: .confirmationAction) { closeButton } }
        case .favorites:
            AtlasFavoritesView(directory: directory, onSelect: onFavorite, onEdit: onEdit)
                .toolbar(.visible, for: .navigationBar)
                .toolbar { ToolbarItem(placement: .confirmationAction) { closeButton } }
        }
    }
}

struct AtlasSpellingOptions: View {
    let choices: [String]
    let accept: (String) -> Void
    @Environment(\.locale) private var locale

    var body: some View {
        if !choices.isEmpty {
            VStack(alignment: .leading, spacing: 0) {
                Text(verbatim: SpectorCopy.text("near.suggest", locale: locale))
                    .font(.footnote.weight(.medium)).foregroundStyle(.secondary)
                ForEach(choices, id: \.self) { choice in
                    Button { accept(choice) } label: {
                        HStack(spacing: 10) {
                            Image(systemName: "magnifyingglass")
                            Text(verbatim: choice).font(.body.weight(.medium))
                            Spacer()
                            Image(systemName: "arrow.turn.down.left").font(.caption)
                        }.multilineTextAlignment(.leading).frame(minHeight: 44).contentShape(Rectangle())
                    }
                    .buttonStyle(.borderless)
                    .accessibilityIdentifier("atlas.suggestion")
                }
            }
        }
    }
}

@MainActor
private struct AtlasDiscoveryView: View {
    /// StateObject's autoclosure runs once per presentation, including when
    /// resuming a selected row several pages deep in a large search circle.
    @MainActor private final class Session: ObservableObject {
        let engine: AtlasDiscoverySearch
        let delay = AtlasLookupDelay()
        @Published var page: Int

        init(index: AtlasIndex, restored: AtlasDiscoveryResult?, target: String?) {
            let offset = target.flatMap { id in restored?.rows.firstIndex(where: { $0.id == id }) } ?? 0
            page = (offset / 24 + 1) * 24
            engine = AtlasDiscoverySearch(index: index)
        }
    }

    let region: AtlasCatalog.Region
    let mapCenter: GeoPoint
    private let queryLanguage: String
    let selected: (GeoPoint, String)?
    let onMap: (AtlasSearchPage) -> Void
    let onNearby: (AtlasDiscoveryResult, AtlasPlace) -> Void
    let onEdit: () -> Void
    @State private var returnRow: String?
    @State private var input: AtlasDiscoveryQuery
    @StateObject private var session: Session
    @State private var result: AtlasDiscoveryResult?
    @State private var failed: AtlasDiscoveryQuery?
    @State private var submitted: AtlasDiscoveryQuery?
    @State private var retry = 0
    @StateObject private var location = LocationProvider()
    @State private var waiting = false
    @State private var locationIssue: String?
    @Environment(\.locale) private var locale
    @FocusState private var focused: Bool

    init(index: AtlasIndex, region: AtlasCatalog.Region, mapCenter: GeoPoint, selected: (GeoPoint, String)?,
         initial: AtlasDiscoveryQuery, resume: AtlasSearchPage?, onMap: @escaping (AtlasSearchPage) -> Void,
         onNearby: @escaping (AtlasDiscoveryResult, AtlasPlace) -> Void, onEdit: @escaping () -> Void) {
        self.region = region
        self.mapCenter = mapCenter
        queryLanguage = initial.language
        self.selected = selected
        self.onNearby = onNearby
        self.onMap = onMap
        self.onEdit = onEdit
        let restored: AtlasDiscoveryResult? = (resume?.nearby).flatMap { $0.input == initial ? $0 : nil }
        let target = restored == nil ? nil : resume?.selectedID
        _returnRow = State(initialValue: target)
        _result = State(initialValue: restored)
        _input = State(initialValue: initial)
        _session = StateObject(wrappedValue: Session(index: index, restored: restored, target: target))
    }

    private struct Lookup: Equatable {
        let input: AtlasDiscoveryQuery
        let retry: Int
    }

    private func copy(_ key: String) -> String { SpectorCopy.text(key, locale: locale) }
    private var origin: String {
        switch input.anchor {
        case .map: return copy("near.center")
        case .place(let name): return name
        case .fix(let timestamp, let accuracy):
            return copy("near.fix") + " · " + timestamp.formatted(.dateTime.hour().minute().locale(locale)) +
                " · ±" + accuracy.formatted(.number.locale(locale)) + " " + copy("atlas.metres")
        }
    }
    private var isCurrent: Bool { result?.input == input && !waiting && failed != input }
    private var refining: Bool {
        guard !waiting, failed != input, var previous = result?.input,
              previous.text != input.text,
              previous.text.hasPrefix(input.text) || input.text.hasPrefix(previous.text) else { return false }
        previous.text = input.text
        return previous == input
    }
    private func radiusLabel(_ metres: Int) -> String {
        (metres / 1000).formatted(.number.locale(locale)) + " " + copy("booking.km")
    }

    var body: some View {
        VStack(spacing: 0) {
            searchField
            filters
            results
        }
        .navigationTitle(copy("near.title")).navigationBarTitleDisplayMode(.inline)
        .onChange(of: queryLanguage, initial: true) { _, language in
            guard language != input.language else { return }
            submitted = nil
            input.language = language
        }
        .task(id: Lookup(input: input, retry: retry)) { [input] in await load(input) }
        .onReceive(location.$location) { fix in
            guard waiting, let fix else { return }
            waiting = false
            let point = GeoPoint(fix.coordinate)
            guard location.authorized && LocationProvider.isFresh(fix, at: Date()) else {
                locationIssue = "location.unavailable"
                return
            }
            guard region.contains(point) else { locationIssue = "near.outside"; return }
            guard let next = input.usingFix(point, accuracy: fix.horizontalAccuracy, timestamp: fix.timestamp,
                                             now: Date(), region: region) else {
                locationIssue = "near.imprecise"
                return
            }
            input = next
        }
        .onReceive(location.$errorKey) { key in
            if waiting, let key { waiting = false; locationIssue = key }
        }
        .onChange(of: location.authorizationStatus, initial: true) { _, _ in
            if !location.authorized, case .fix = input.anchor {
                input = input.recentered(mapCenter)
                locationIssue = "location.denied"
            }
        }
        .onDisappear { waiting = false; submitted = nil }
        .onChange(of: input) { _, next in
            if submitted != next { submitted = nil }
            returnRow = nil
            onEdit()
        }
        .onChange(of: waiting) { _, value in if value { submitted = nil; onEdit() } }
    }

    private var originMenu: some View {
        Menu {
            Button {
                waiting = false
                locationIssue = nil
                input = input.recentered(mapCenter)
            } label: { Label(copy("near.center"), systemImage: "scope") }
            if let selected {
                Button {
                    waiting = false
                    locationIssue = nil
                    input.center = selected.0
                    input.anchor = .place(selected.1)
                } label: { Label(selected.1, systemImage: "mappin") }
            }
            Button {
                focused = false
                waiting = true
                locationIssue = nil
                location.request()
            } label: { Label(copy("near.gps"), systemImage: "location.fill") }
                .disabled(location.isRequesting)
                .accessibilityIdentifier("atlas.near.gps")
        } label: {
            HStack(spacing: 7) {
                if waiting { ProgressView().controlSize(.small) } else { Image(systemName: "scope") }
                Text(verbatim: waiting ? copy("near.locating") : origin).lineLimit(2)
                Image(systemName: "chevron.down").font(.caption2.bold())
            }.font(.subheadline.weight(.medium)).multilineTextAlignment(.leading)
                .frame(minHeight: 44).contentShape(Rectangle())
        }.foregroundStyle(Color.primary).accessibilityIdentifier("atlas.near.origin")
    }

    private var radiusMenu: some View {
        Menu {
            ForEach(AtlasDiscoveryQuery.radii, id: \.self) { radius in
                Button {
                    guard radius != input.radius else { return }
                    focused = false
                    input.radius = radius
                    RideFeedback.changed()
                } label: {
                    if input.radius == radius { Label(radiusLabel(radius), systemImage: "checkmark") }
                    else { Text(verbatim: radiusLabel(radius)) }
                }.accessibilityIdentifier("atlas.near.radius." + String(radius))
            }
        } label: {
            HStack(spacing: 5) {
                Text(verbatim: radiusLabel(input.radius))
                Image(systemName: "chevron.down").font(.caption2.bold()).accessibilityHidden(true)
            }
            .font(.subheadline.weight(.medium))
            .frame(minWidth: 44, minHeight: 44).contentShape(Rectangle())
        }
        .foregroundStyle(Color.primary)
        .accessibilityLabel(copy("near.radius"))
        .accessibilityValue(radiusLabel(input.radius))
        .accessibilityIdentifier("atlas.near.radius")
    }

    private var anchor: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 12) {
                originMenu
                Spacer(minLength: 0)
                radiusMenu.fixedSize()
            }
            if let locationIssue {
                Text(verbatim: copy(locationIssue)).font(.footnote).foregroundStyle(.secondary)
                    .accessibilityIdentifier("atlas.near.locationError")
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var searchField: some View {
        HStack(spacing: 8) {
            Group {
                if !waiting && !isCurrent && failed != input { ProgressView().controlSize(.small) }
                else { Image(systemName: "magnifyingglass").foregroundStyle(.secondary) }
            }.frame(width: 20, height: 48)
            TextField(copy("near.placeholder"), text: $input.text)
                .autocorrectionDisabled().submitLabel(.search).focused($focused)
                .onSubmit(submit).accessibilityIdentifier("atlas.near.query")
            if !input.text.isEmpty {
                Button { input.text = "" } label: {
                    Image(systemName: "xmark.circle.fill").foregroundStyle(.secondary)
                        .frame(width: 44, height: 44).contentShape(Rectangle())
                }.accessibilityLabel(copy("atlas.clear")).accessibilityIdentifier("atlas.near.clear")
            }
        }
        .padding(.leading, 14).padding(.trailing, 4)
        .background(Color.spectorField, in: Capsule())
        .padding(.horizontal).padding(.top, 8)
    }

    private var filters: some View {
        AtlasKindStrip(category: input.category, prefix: "atlas.near.") { kind in
            focused = false
            input.category = kind
        }
    }

    private var results: some View {
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 0) {
                    Color.clear.frame(height: 0).id("atlas.near.top")
                    anchor
                    if let result, isCurrent || (refining && !result.rows.isEmpty) {
                        matches(result)
                    } else if failed == input {
                        Button { retry += 1 } label: {
                            Label(copy("common.retry"), systemImage: "arrow.clockwise")
                                .frame(maxWidth: .infinity, minHeight: 48)
                                .background(Color.spectorField, in: Capsule())
                        }.buttonStyle(SpectorPressStyle()).accessibilityIdentifier("atlas.near.retry")
                    } else if !waiting {
                        ProgressView().frame(maxWidth: .infinity, minHeight: 64)
                    }
                }
                .padding(.horizontal, 16).padding(.bottom, 18)
            }
            .scrollDismissesKeyboard(.interactively)
            .scrollBounceBehavior(.basedOnSize)
            .accessibilityIdentifier("atlas.near.results")
            .onAppear {
                guard let target = returnRow else { return }
                proxy.scrollTo(target, anchor: .center)
                returnRow = nil
            }
            .onChange(of: input) { _, _ in proxy.scrollTo("atlas.near.top", anchor: .top) }
        }
        .safeAreaInset(edge: .bottom, spacing: 0) {
            if let result, isCurrent, !result.rows.isEmpty, !focused {
                let count = min(result.rows.count, AtlasDiscoveryResult.markerLimit)
                AtlasShowResultsButton(count: count, identifier: "atlas.near.show") {
                    guard isCurrent, result.input == input else { return }
                    onMap(AtlasSearchPage(nearby: result))
                }
            }
        }
    }

    @ViewBuilder private func matches(_ result: AtlasDiscoveryResult) -> some View {
        let total = result.rows.count
        if result.clipped {
            Label(copy("near.edge"), systemImage: "info.circle")
                .font(.footnote).foregroundStyle(.secondary).padding(.vertical, 6)
        }
        if total == 0 {
            AtlasSpellingOptions(choices: result.suggestions) { proposal in
                guard isCurrent, result.input == input else { return }
                input.text = proposal
                focused = false
            }
            VStack(spacing: 10) {
                Image(systemName: "magnifyingglass").font(.title2).foregroundStyle(.secondary).accessibilityHidden(true)
                Text(verbatim: copy("near.empty")).font(.headline)
                if let wider = AtlasDiscoveryQuery.radii.first(where: { $0 > input.radius }) {
                    Button {
                        guard isCurrent, result.input == input else { return }
                        input.radius = wider
                        focused = false
                    } label: {
                        Text(verbatim: copy("near.wider") + " · " + radiusLabel(wider))
                            .font(.subheadline.weight(.semibold)).padding(.horizontal, 14)
                            .frame(minHeight: 46).background(Color.spectorField, in: Capsule())
                    }.buttonStyle(SpectorPressStyle()).accessibilityIdentifier("atlas.near.widen")
                } else {
                    Text(verbatim: copy("near.tryOther")).font(.subheadline).foregroundStyle(.secondary)
                }
            }
            .multilineTextAlignment(.center)
            .frame(maxWidth: .infinity).padding(.vertical, 26)
        } else {
            let interactive = isCurrent
            Text(verbatim: total.formatted(.number.locale(locale)) + " · " + copy("near.straight"))
                .foregroundStyle(.secondary).font(.footnote).padding(.bottom, 6)
                .accessibilityHidden(!interactive)
                .accessibilityIdentifier("atlas.near.count")
            ForEach(AtlasIndexedRows(result.rows, limit: session.page)) { ranked in
                let item = ranked.item
                let offset = ranked.offset
                VStack(spacing: 0) {
                    Button {
                        guard isCurrent, result.input == input else { return }
                        focused = false
                        onNearby(result, item.place)
                    } label: { AtlasDiscoveryLabel(row: item, number: offset + 1, language: input.language) }
                        .buttonStyle(SpectorPressStyle())
                        .accessibilityIdentifier("atlas.near.result." + item.id)
                    if offset + 1 < total { Divider().padding(.leading, 46) }
                }
                .id(item.id)
                .disabled(!interactive)
                .allowsHitTesting(interactive)
                .accessibilityHidden(!interactive)
                .opacity(interactive ? 1 : 0.42)
            }
            if total > session.page && interactive {
                Button { if isCurrent && result.input == input { session.page += 24 } } label: {
                    Text(verbatim: copy("addressBook.more")).font(.body.weight(.medium))
                        .frame(maxWidth: .infinity, minHeight: 48)
                }.buttonStyle(SpectorPressStyle()).accessibilityIdentifier("atlas.near.more")
            }
        }
    }

    private func submit() {
        focused = false
        guard !waiting, failed != input else { return }
        if isCurrent, let result {
            if !result.rows.isEmpty { onMap(AtlasSearchPage(nearby: result)) }
        } else {
            submitted = input
            session.delay.submit()
        }
    }

    private func load(_ request: AtlasDiscoveryQuery) async {
        guard !Task.isCancelled, request == input else { return }
        failed = nil
        guard result?.input != request else { return }
        do {
            if !request.text.isEmpty, submitted != request, result?.input.text != request.text {
                try await session.delay.wait(.milliseconds(155))
            }
            guard !Task.isCancelled, input == request else { return }
            let next = try await session.engine.search(request)
            try Task.checkCancellation()
            guard input == request else { return }
            if session.page != 24 { session.page = 24 }
            result = next
            if submitted == request {
                submitted = nil
                if !waiting, !next.rows.isEmpty { onMap(AtlasSearchPage(nearby: next)) }
            }
        } catch {
            guard !Task.isCancelled, input == request else { return }
            submitted = nil
            failed = request
        }
    }
}

@MainActor
struct AtlasKindStrip: View {
    let category: AtlasDiscoveryKind
    let prefix: String
    let select: (AtlasDiscoveryKind) -> Void
    @Environment(\.locale) private var locale
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    private func copy(_ key: String) -> String { SpectorCopy.text(key, locale: locale) }

    var body: some View {
        VStack(spacing: 4) {
            ScrollViewReader { proxy in
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 7) {
                        ForEach(AtlasDiscoveryKind.allCases, id: \.self) { kind in
                            let active = category == kind
                            Button {
                                guard category != kind else { return }
                                select(kind)
                                RideFeedback.changed()
                            } label: {
                                HStack(spacing: 6) {
                                    if kind == .all {
                                        Image(systemName: kind.icon).frame(width: 26, height: 26)
                                            .accessibilityHidden(true)
                                    } else {
                                        AtlasCategoryBadge(symbol: kind.navigatorSymbol).frame(width: 26, height: 26)
                                    }
                                    Text(verbatim: copy(kind.key))
                                }
                                .font(.subheadline.weight(.medium))
                                .padding(.leading, 5).padding(.trailing, 13).padding(.vertical, 5)
                                .foregroundStyle(active ? Color(uiColor: .systemBackground) : Color.primary)
                                .background(active ? Color.primary : Color.spectorField, in: Capsule())
                                .animation(SpectorMotion.selection(reduceMotion: reduceMotion), value: active)
                                .frame(minHeight: 44).contentShape(Rectangle())
                            }
                            .buttonStyle(SpectorPressStyle()).id(kind)
                            .accessibilityAddTraits(active ? .isSelected : [])
                            .accessibilityIdentifier(prefix + kind.rawValue)
                        }
                    }.padding(.horizontal)
                }.accessibilityIdentifier(prefix + "kinds")
                .onChange(of: category, initial: true) { old, value in
                    withAnimation(reduceMotion || old == value ? nil : .snappy(duration: 0.2)) {
                        proxy.scrollTo(value, anchor: .center)
                    }
                }
            }
        }
        .padding(.top, 6)
    }
}

struct AtlasDiscoveryLabel: View {
    let row: AtlasDiscoveryRow
    let number: Int
    let language: String
    @Environment(\.locale) private var locale
    private func copy(_ key: String) -> String { SpectorCopy.text(key, locale: locale) }
    @Environment(\.dynamicTypeSize) private var typeSize
    private var distance: String {
        let metres = row.metres
        if metres < 1000 { return metres.formatted(.number.locale(locale)) + " " + copy("atlas.metres") }
        return (Double(metres) / 1000).formatted(.number.precision(.fractionLength(1)).locale(locale)) + " " + copy("booking.km")
    }

    var body: some View {
        let names = row.place.cardTitles(language: language)
        HStack(alignment: .center, spacing: 12) {
            Group {
                if number <= AtlasDiscoveryResult.markerLimit {
                    Text(verbatim: String(number)).font(.subheadline.bold()).monospacedDigit()
                        .lineLimit(1).minimumScaleFactor(0.6).dynamicTypeSize(...DynamicTypeSize.xxxLarge)
                        .foregroundStyle(.white).frame(width: 30, height: 30)
                        .background(Color(uiColor: AtlasPalette.tint(row.place.categoryIcon)), in: Circle())
                } else {
                    AtlasCategoryBadge(symbol: row.place.categoryIcon).frame(width: 34, height: 34)
                }
            }.frame(width: 34, height: 34)
            VStack(alignment: .leading, spacing: 4) {
                Text(verbatim: names.first ?? row.place.title).font(.body.weight(.medium))
                if let other = names.dropFirst().first {
                    Text(verbatim: other).font(.subheadline).foregroundStyle(.secondary)
                }
                if let address = row.place.address, address != row.place.title {
                    Text(verbatim: address).font(.subheadline).foregroundStyle(.secondary)
                }
                Text(verbatim: copy(row.place.categoryKey))
                    .font(.subheadline).foregroundStyle(.secondary)
                if row.place.addressText != nil && !row.place.hasStreetNumber {
                    Text(verbatim: copy("atlas.textOnly")).font(.caption).foregroundStyle(.secondary)
                }
                if typeSize.isAccessibilitySize {
                    Text(verbatim: distance).font(.subheadline).monospacedDigit()
                }
            }.frame(maxWidth: .infinity, alignment: .leading)
            if !typeSize.isAccessibilitySize {
                Text(verbatim: distance).font(.subheadline.weight(.medium)).monospacedDigit().fixedSize()
            }
        }
        .multilineTextAlignment(.leading).fixedSize(horizontal: false, vertical: true)
        .padding(.vertical, 10).frame(minHeight: 64).contentShape(Rectangle())
    }
}
