import SwiftUI
import CoreLocation

enum AtlasSearchTool: String, Hashable { case search, nearby, favorites }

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
    let onSelect: (AtlasAddressResult) -> Void
    let onFavorite: (AtlasFavorite) -> Void
    let onMap: (AtlasDiscoveryResult) -> Void
    let onNearby: (AtlasDiscoveryResult, AtlasPlace) -> Void
    @Environment(\.dismiss) private var dismiss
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
                .toolbar {
                    ToolbarItem(placement: .confirmationAction) {
                        Button(SpectorCopy.text("common.close", locale: locale)) { dismiss() }
                            .accessibilityIdentifier("atlas.sheet.close")
                    }
                }
        }
    }

    @ViewBuilder private func content(_ target: AtlasSearchTool) -> some View {
        switch target {
        case .search:
            AtlasSearchView(directory: directory, center: center, start: start, onFavorite: onFavorite, openTool: { next, kind in
                category = kind
                path.append(next)
            }, onSelect: onSelect)
        case .nearby:
            AtlasDiscoveryView(index: directory.index, region: directory.region, mapCenter: center, selected: selected,
                               initial: initial, onMap: onMap, onNearby: onNearby)
        case .favorites:
            AtlasFavoritesView(directory: directory, onSelect: onFavorite)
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
    let region: AtlasCatalog.Region
    let mapCenter: GeoPoint
    let selected: (GeoPoint, String)?
    let onMap: (AtlasDiscoveryResult) -> Void
    let onNearby: (AtlasDiscoveryResult, AtlasPlace) -> Void
    @State private var input: AtlasDiscoveryQuery
    @State private var engine: AtlasDiscoverySearch
    @State private var result: AtlasDiscoveryResult?
    @State private var page = 24
    @State private var failed: AtlasDiscoveryQuery?
    @State private var retry = 0
    @StateObject private var location = LocationProvider()
    @State private var waiting = false
    @State private var locationIssue: String?
    @Environment(\.locale) private var locale
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @FocusState private var focused: Bool

    init(index: AtlasIndex, region: AtlasCatalog.Region, mapCenter: GeoPoint, selected: (GeoPoint, String)?,
         initial: AtlasDiscoveryQuery, onMap: @escaping (AtlasDiscoveryResult) -> Void,
         onNearby: @escaping (AtlasDiscoveryResult, AtlasPlace) -> Void) {
        self.region = region
        self.mapCenter = mapCenter
        self.selected = selected
        self.onNearby = onNearby
        self.onMap = onMap
        _input = State(initialValue: initial)
        _engine = State(initialValue: AtlasDiscoverySearch(index: index))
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
    private func radiusLabel(_ metres: Int) -> String {
        (metres / 1000).formatted(.number.locale(locale)) + " " + copy("booking.km")
    }

    var body: some View {
        VStack(spacing: 0) {
            anchor
            searchField
            filters
            Divider()
            results
        }
        .navigationTitle(copy("near.title")).navigationBarTitleDisplayMode(.inline)
        .task(id: Lookup(input: input, retry: retry)) { await load(input) }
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
        .onChange(of: location.authorizationStatus) { _, _ in
            if !location.authorized, case .fix = input.anchor {
                input = input.recentered(mapCenter)
                locationIssue = "location.denied"
            }
        }
        .onDisappear { waiting = false }
        .sensoryFeedback(.selection, trigger: input.category)
    }

    private var anchor: some View {
        VStack(alignment: .leading, spacing: 4) {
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
                }.font(.subheadline.weight(.medium)).frame(minHeight: 44)
            }.accessibilityIdentifier("atlas.near.origin")
            if let locationIssue {
                Text(verbatim: copy(locationIssue)).font(.footnote).foregroundStyle(.secondary)
                    .accessibilityIdentifier("atlas.near.locationError")
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading).padding(.horizontal)
    }

    private var searchField: some View {
        HStack(spacing: 8) {
            Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
            TextField(copy("near.placeholder"), text: $input.text)
                .autocorrectionDisabled().submitLabel(.search).focused($focused)
                .onSubmit { focused = false }.accessibilityIdentifier("atlas.near.query")
            if !input.text.isEmpty {
                Button { input.text = "" } label: {
                    Image(systemName: "xmark.circle.fill").foregroundStyle(.secondary).frame(width: 38, height: 44)
                }.accessibilityLabel(copy("atlas.clear"))
            }
        }.padding(.leading, 12).frame(minHeight: 44)
            .background(Color(uiColor: .secondarySystemFill), in: RoundedRectangle(cornerRadius: 14))
            .padding(.horizontal).padding(.top, 4)
    }

    private var filters: some View {
        VStack(spacing: 4) {
            ScrollViewReader { proxy in
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 7) {
                        ForEach(AtlasDiscoveryKind.allCases, id: \.self) { kind in
                            let active = input.category == kind
                            Button {
                                focused = false
                                input.category = kind
                            } label: {
                                Label(copy(kind.key), systemImage: kind.icon).font(.subheadline.weight(.medium))
                                    .padding(.horizontal, 13).padding(.vertical, 9)
                                    .foregroundStyle(active ? Color(uiColor: .systemBackground) : Color.primary)
                                    .background(active ? Color.primary : Color(uiColor: .secondarySystemFill), in: Capsule())
                                    .frame(minHeight: 44)
                            }
                            .buttonStyle(.plain).id(kind)
                            .accessibilityAddTraits(active ? .isSelected : [])
                            .accessibilityIdentifier("atlas.near." + kind.rawValue)
                        }
                    }.padding(.horizontal)
                }.accessibilityIdentifier("atlas.near.kinds")
                .onChange(of: input.category, initial: true) { old, value in
                    withAnimation(reduceMotion || old == value ? nil : .snappy(duration: 0.2)) {
                        proxy.scrollTo(value, anchor: .center)
                    }
                }
            }
            Picker(copy("near.radius"), selection: $input.radius) {
                ForEach(AtlasDiscoveryQuery.radii, id: \.self) { r in
                    Text(verbatim: radiusLabel(r)).tag(r).accessibilityIdentifier("atlas.near.radius." + String(r))
                }
            }
            .pickerStyle(.segmented).padding(.horizontal)
            .accessibilityIdentifier("atlas.near.radius")
        }.padding(.vertical, 8)
    }

    private var results: some View {
        List {
            if let result, isCurrent {
                let total = result.rows.count
                if result.clipped {
                    Label(copy("near.edge"), systemImage: "info.circle").font(.footnote).foregroundStyle(.secondary)
                }
                if total == 0 {
                    AtlasSpellingOptions(choices: result.suggestions) { input.text = $0; focused = false }
                    VStack(alignment: .leading, spacing: 8) {
                        Text(verbatim: copy("near.empty")).font(.headline)
                        if let wider = AtlasDiscoveryQuery.radii.first(where: { $0 > input.radius }) {
                            Button(copy("near.wider") + " · " + radiusLabel(wider)) { input.radius = wider }
                                .buttonStyle(.borderless).frame(minHeight: 44)
                                .accessibilityIdentifier("atlas.near.widen")
                        } else {
                            Text(verbatim: copy("near.tryOther")).foregroundStyle(.secondary)
                        }
                    }.listRowSeparator(.hidden)
                } else {
                    Text(verbatim: total.formatted(.number.locale(locale)) + " · " + copy("near.straight"))
                        .foregroundStyle(.secondary).font(.footnote).listRowSeparator(.hidden)
                        .accessibilityIdentifier("atlas.near.count")
                    ForEach(Array(result.rows.prefix(page).enumerated()), id: \.element.id) { offset, item in
                        Button {
                            guard result.input == input && !waiting else { return }
                            onNearby(result, item.place)
                        } label: { AtlasDiscoveryLabel(row: item, number: offset + 1) }
                            .buttonStyle(.plain).accessibilityIdentifier("atlas.near.result." + item.id)
                    }
                    if total > page {
                        Button(copy("addressBook.more")) { page += 24 }
                            .accessibilityIdentifier("atlas.near.more")
                    }
                }
            } else if failed == input {
                Button(copy("common.retry")) { retry += 1 }.frame(minHeight: 44)
            } else {
                ProgressView().frame(maxWidth: .infinity, minHeight: 64).listRowSeparator(.hidden)
            }
        }
        .listStyle(.plain).scrollDismissesKeyboard(.interactively)
        .safeAreaInset(edge: .bottom, spacing: 0) {
            if let result, isCurrent, !result.rows.isEmpty, !focused {
                Button { onMap(result) } label: {
                    Label(copy("near.map") + " · " + result.markers.count.formatted(.number.locale(locale)),
                          systemImage: "map")
                        .font(.headline).frame(maxWidth: .infinity, minHeight: 44)
                }
                .buttonStyle(.borderedProminent).buttonBorderShape(.capsule)
                .padding(.horizontal).padding(.vertical, 8).background(.regularMaterial)
                .accessibilityIdentifier("atlas.near.show")
            }
        }
    }

    private func load(_ request: AtlasDiscoveryQuery) async {
        failed = nil
        do {
            if !request.text.isEmpty { try await Task.sleep(for: .milliseconds(155)) }
            let next = try await engine.search(request)
            try Task.checkCancellation()
            guard input == request else { return }
            page = 24
            result = next
        } catch {
            guard !Task.isCancelled, input == request else { return }
            failed = request
        }
    }
}

struct AtlasDiscoveryLabel: View {
    let row: AtlasDiscoveryRow
    let number: Int
    @Environment(\.locale) private var locale
    private func copy(_ key: String) -> String { SpectorCopy.text(key, locale: locale) }
    private var distance: String {
        let metres = row.metres
        if metres < 1000 { return metres.formatted(.number.locale(locale)) + " " + copy("atlas.metres") }
        return (Double(metres) / 1000).formatted(.number.precision(.fractionLength(1)).locale(locale)) + " " + copy("booking.km")
    }

    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            Group {
                if number <= AtlasDiscoveryResult.markerLimit {
                    Text(verbatim: String(number)).font(.subheadline.bold()).monospacedDigit()
                } else { Image(systemName: row.place.categoryIcon) }
            }.foregroundStyle(.tint).frame(width: 32, height: 32).background(Color.accentColor.opacity(0.1), in: Circle())
            VStack(alignment: .leading, spacing: 4) {
                Text(verbatim: row.place.title).font(.headline)
                if let address = row.place.address, address != row.place.title {
                    Text(verbatim: address).font(.subheadline).foregroundStyle(.secondary)
                }
                Text(verbatim: copy(row.place.categoryKey) + " · " + row.place.source)
                    .font(.caption).foregroundStyle(.secondary)
            }.frame(maxWidth: .infinity, alignment: .leading)
            Text(verbatim: distance).font(.subheadline.weight(.medium)).monospacedDigit().fixedSize()
        }
        .multilineTextAlignment(.leading).padding(.vertical, 4).frame(minHeight: 44).contentShape(Rectangle())
    }
}
