import Combine
import SwiftUI
import UIKit

/// Map bookmarks are shared by the local map scenes, independent of passenger
/// profiles. Changes become visible only after the protected store commits.
@MainActor
final class AtlasSavedModel: ObservableObject {
    @Published private(set) var items: [AtlasFavorite] = []
    @Published private(set) var lastRemoved: AtlasFavorite?
    @Published private(set) var busy = false
    @Published private(set) var ready = false
    @Published private(set) var attempted = false
    @Published var problem: String?

    private enum Change {
        case add(AtlasFavorite, AtlasIndex)
        case remove(AtlasFavorite)
        case rename(AtlasFavorite, String)
        case restore(AtlasFavorite)
    }

    private let store = AtlasFavorites.shared
    private static let changed = Notification.Name("Spector.AtlasFavorites.changed")
    private var subscriptions = Set<AnyCancellable>()
    private var retryChange: Change?
    private var revision = 0
    private var expiry: Task<Void, Never>?

    init() {
        for name in [Self.changed, UIApplication.willEnterForegroundNotification,
                     UIApplication.protectedDataDidBecomeAvailableNotification] {
            NotificationCenter.default.publisher(for: name)
                .sink { [weak self] note in
                    guard let self, note.object as? AtlasSavedModel !== self else { return }
                    Task { @MainActor [weak self] in await self?.reload() }
                }.store(in: &subscriptions)
        }
    }

    func reload() async {
        revision &+= 1
        let token = revision
        defer { if revision == token { attempted = true } }
        do {
            let latest = try await store.list()
            guard revision == token else { return }
            items = latest
            ready = true
            if let lastRemoved, latest.contains(where: { $0.id == lastRemoved.id }) { forgetRemoval() }
            if problem == "favorites.unavailable" && retryChange == nil { problem = nil }
        } catch {
            guard revision == token else { return }
            items = []
            ready = false
            problem = "favorites.unavailable"
        }
    }

    func toggle(_ item: AtlasFavorite, index: AtlasIndex) async {
        if let existing = items.first(where: { $0.id == item.id }) {
            await remove(existing)
        } else {
            await apply(.add(item, index))
        }
    }

    func remove(_ item: AtlasFavorite) async { await apply(.remove(item)) }
    func rename(_ item: AtlasFavorite, label: String) async { await apply(.rename(item, label)) }
    func undo() async {
        if let lastRemoved { await apply(.restore(lastRemoved)) }
    }

    func retry() async {
        if let retryChange { await apply(retryChange) }
        else { await reload() }
    }

    func dismissNotice() {
        if problem != nil {
            problem = nil
            retryChange = nil
        } else { forgetRemoval() }
    }

    private func forgetRemoval() {
        expiry?.cancel()
        expiry = nil
        lastRemoved = nil
    }

    private func showUndo(_ item: AtlasFavorite) {
        forgetRemoval()
        lastRemoved = item
        let seconds = UIAccessibility.isVoiceOverRunning ? 20 : 6
        expiry = Task { @MainActor [weak self] in
            do { try await Task.sleep(for: .seconds(seconds)) } catch { return }
            self?.forgetRemoval()
        }
    }

    private func apply(_ change: Change) async {
        guard !busy else { return }
        busy = true
        revision &+= 1
        defer { busy = false }
        problem = nil
        retryChange = nil
        do {
            switch change {
            case .add(let item, let index): try await store.save(item, index: index)
            case .rename(let item, let label): try await store.rename(item, label: label)
            case .remove(let item):
                try await store.remove(item)
                showUndo(item)
            case .restore(let item):
                try await store.undo(item)
                forgetRemoval()
            }
            UINotificationFeedbackGenerator().notificationOccurred(.success)
            NotificationCenter.default.post(name: Self.changed, object: self)
            await reload()
        } catch is CancellationError {
            return
        } catch {
            switch error as? AtlasFavoriteError {
            case .invalidLabel: problem = "favorites.invalid"
            case .full: problem = "favorites.full"
            case .stale: problem = "favorites.stale"
            case .conflict:
                if case .restore = change { forgetRemoval() }
                problem = "favorites.conflict"
                await reload()
            default:
                retryChange = change
                problem = "favorites.unavailable"
            }
        }
    }
}

@MainActor
struct AtlasFavoriteButton: View {
    let selection: AtlasSelection
    let door: AtlasDoor?
    let index: AtlasIndex
    let region: AtlasCatalog.Region
    @EnvironmentObject private var saved: AtlasSavedModel
    @Environment(\.locale) private var locale
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    private func copy(_ key: String) -> String { SpectorCopy.text(key, locale: locale) }

    var body: some View {
        let item = AtlasFavorite(selection: selection, door: door, region: region, pinTitle: copy("atlas.pin"))
        let id = item?.id
        let marked = saved.items.contains { $0.id == id }
        let label = marked ? "favorites.remove" : (item?.kind == "pin" ? "favorites.addPin" :
            (door == nil ? "favorites.add" : "favorites.addDoor"))
        Button {
            guard let item else { return }
            if saved.ready {
                Task { await saved.toggle(item, index: index) }
            } else {
                Task { await saved.reload() }
            }
        } label: {
            Image(systemName: marked ? "star.fill" : "star")
                .font(.title3.weight(.medium))
                .foregroundStyle(marked ? Color.accentColor : Color.primary)
                .frame(width: 44, height: 44).contentShape(Rectangle())
                .contentTransition(reduceMotion ? .identity : .symbolEffect(.replace))
                .animation(reduceMotion ? nil : .snappy(duration: 0.2), value: marked)
        }
        .buttonStyle(.plain)
        .disabled(!saved.attempted || saved.busy || item == nil)
        .accessibilityLabel(copy(saved.ready ? label : "common.retry"))
        .accessibilityAddTraits(marked ? .isSelected : [])
        .accessibilityIdentifier("atlas.favorite.toggle")
    }
}

@MainActor
struct AtlasFavoriteNotice: View {
    var regionID: String? = nil
    @EnvironmentObject private var saved: AtlasSavedModel
    @Environment(\.locale) private var locale
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    private func copy(_ key: String) -> String { SpectorCopy.text(key, locale: locale) }

    @AccessibilityFocusState(for: .voiceOver) private var undoFocused: Bool

    private var message: String? {
        if let problem = saved.problem { return problem }
        guard let item = saved.lastRemoved, regionID == nil || item.regionID == regionID else { return nil }
        return "favorites.removed"
    }

    var body: some View {
        VStack(spacing: 0) {
            if let message {
                HStack(spacing: 8) {
                    Text(verbatim: copy(message)).font(.subheadline)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .fixedSize(horizontal: false, vertical: true)
                    if message == "favorites.removed" {
                        Button(copy("favorites.undo")) { Task { await saved.undo() } }
                            .frame(minHeight: 44).foregroundStyle(Color.accentColor)
                            .accessibilityIdentifier("atlas.favorite.undo")
                            .accessibilityHint(copy("favorites.removed"))
                            .accessibilityFocused($undoFocused)
                            .onAppear { undoFocused = true }
                    } else if message == "favorites.unavailable" {
                        Button(copy("common.retry")) { Task { await saved.retry() } }
                            .frame(minHeight: 44).foregroundStyle(Color.accentColor)
                            .accessibilityIdentifier("atlas.favorite.retry")
                    }
                    Button { saved.dismissNotice() } label: {
                        Image(systemName: "xmark.circle.fill").foregroundStyle(.secondary)
                            .frame(width: 44, height: 44).contentShape(Rectangle())
                    }.accessibilityLabel(copy("common.close"))
                }
                .disabled(saved.busy).buttonStyle(.plain).font(.subheadline.weight(.semibold))
                .padding(.leading, 16).padding(.trailing, 2).padding(.vertical, 4)
                .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
                .shadow(color: .black.opacity(0.12), radius: 9, y: 2)
                .padding(.horizontal).padding(.vertical, 6)
                .accessibilityElement(children: .contain)
                .accessibilitySortPriority(2)
                .transition(.opacity)
            }
        }
        .animation(reduceMotion ? nil : .easeOut(duration: 0.18), value: message)
    }
}

@MainActor
struct AtlasFavoritesView: View {
    let directory: AtlasDirectory
    let onSelect: (AtlasFavorite) -> Void
    let onEdit: () -> Void
    @Environment(\.dynamicTypeSize) private var typeSize
    @EnvironmentObject private var saved: AtlasSavedModel
    @Environment(\.locale) private var locale
    @State private var query = ""
    @State private var editing: AtlasFavorite?
    @State private var draft = ""

    private func copy(_ key: String) -> String { SpectorCopy.text(key, locale: locale) }
    private var scope: String? { directory.allowRegionChange ? nil : directory.region.id }
    private func name(_ item: AtlasFavorite) -> String { item.kind == "pin" ? copy("atlas.pin") : item.name }
    private var visible: [AtlasFavorite] {
        let scope = self.scope
        if query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            guard let scope else { return saved.items }
            return saved.items.filter { $0.regionID == scope }
        }
        let pin = copy("atlas.pin")
        return saved.items.filter { item in
            guard scope == nil || item.regionID == scope else { return false }
            return item.matches(query) || (item.kind == "pin" && pin.localizedCaseInsensitiveContains(query))
        }
    }

    private struct Heading: Hashable {
        let region: String
        let title: String
        init(_ item: AtlasFavorite) { region = item.regionID; title = item.title }
    }

    // The store guarantees distinct bookmark IDs. Only names repeated within
    // the currently filtered region need coordinates for disambiguation.
    private func repeatedHeadings(_ entries: [AtlasFavorite]) -> Set<Heading> {
        var seen = Set<Heading>()
        var repeated = Set<Heading>()
        for entry in entries {
            let heading = Heading(entry)
            if !seen.insert(heading).inserted { repeated.insert(heading) }
        }
        return repeated
    }

    var body: some View {
        let entries = visible
        List {
            if saved.ready && !entries.isEmpty {
                let repeated = repeatedHeadings(entries)
                ForEach(AtlasIndexedRows(entries)) { ranked in
                    row(ranked.item, ordinal: ranked.offset, total: entries.count,
                        sameTitle: repeated.contains(Heading(ranked.item)))
                }
                Text(verbatim: copy(scope == nil ? "favorites.device" : "favorites.scope"))
                    .font(.footnote).foregroundStyle(.secondary).listRowSeparator(.hidden)
            }
        }
        .listStyle(.plain).scrollDismissesKeyboard(.interactively)
        .overlay {
            if !saved.ready {
                if !saved.attempted { ProgressView() }
                else if saved.problem == nil {
                    Button(copy("common.retry")) { Task { await saved.reload() } }
                }
            } else if entries.isEmpty {
                let searching = !query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                ContentUnavailableView {
                    Label(copy(searching ? "favorites.none" : "favorites.empty"),
                          systemImage: searching ? "magnifyingglass" : "star")
                } description: {
                    Text(verbatim: copy(searching ? "favorites.searchHint" :
                        (scope == nil ? "favorites.hint" : "favorites.scope")))
                }
            }
        }
        .safeAreaInset(edge: .bottom, spacing: 0) { AtlasFavoriteNotice(regionID: scope) }
        .navigationTitle(copy("favorites.title")).navigationBarTitleDisplayMode(.inline)
        .searchable(text: $query, placement: .navigationBarDrawer(displayMode: .always), prompt: Text(verbatim: copy("favorites.search")))
        .onChange(of: query) { _, _ in onEdit() }
        .task { await saved.reload() }
        .refreshable { await saved.reload() }
        .sheet(item: $editing) { item in editor(item) }
    }

    private func row(_ item: AtlasFavorite, ordinal: Int, total: Int, sameTitle: Bool) -> some View {
        let region = directory.catalog.regions.first { $0.id == item.regionID }
        let current = region.map { item.isCurrent(in: $0) } ?? false
        let original = name(item)
        let title = item.label ?? original
        let number = item.doorNumber.map { copy("atlas.entrance") + " " + String($0) }
        let subtitle = [region.map { copy("atlas." + $0.id) }, number].compactMap { $0 }.joined(separator: " · ")
        let layout = typeSize.isAccessibilitySize
            ? AnyLayout(VStackLayout(alignment: .leading, spacing: 0)) : AnyLayout(HStackLayout(spacing: 8))
        return layout {
            Button {
                guard current else { return }
                onSelect(item)
            } label: {
                HStack(spacing: 12) {
                    AtlasCategoryBadge(symbol: AtlasPlace.mapSymbol(item.kind))
                        .frame(width: 34, height: 34)
                        .grayscale(current ? 0 : 1)
                        .opacity(current ? 1 : 0.55)
                    VStack(alignment: .leading, spacing: 3) {
                        Text(verbatim: title).font(.body.weight(.medium))
                        if title != original {
                            Text(verbatim: original).font(.subheadline).foregroundStyle(.secondary)
                        }
                        HStack(alignment: .firstTextBaseline, spacing: 5) {
                            if item.doorID != nil {
                                Image(systemName: "door.left.hand.open").accessibilityHidden(true)
                            }
                            Text(verbatim: current ? subtitle : copy("favorites.stale"))
                        }
                        .font(.subheadline).foregroundStyle(.secondary)
                        if item.kind == "pin" || sameTitle {
                            Text(verbatim: String(format: "%.6f, %.6f", locale: Locale(identifier: "en_US_POSIX"),
                                                  item.point.latitude, item.point.longitude))
                                .font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                                .environment(\.layoutDirection, .leftToRight)
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
                .multilineTextAlignment(.leading).fixedSize(horizontal: false, vertical: true)
                .padding(.vertical, 10).frame(minHeight: 64).contentShape(Rectangle())
            }
            .buttonStyle(SpectorPressStyle()).disabled(!current || saved.busy)
            .accessibilityIdentifier("atlas.favorite.row." + String(ordinal))
            Menu { actions(item) } label: {
                Image(systemName: "ellipsis").font(.headline)
                    .frame(width: 44, height: 44).contentShape(Rectangle())
            }
            .padding(.leading, typeSize.isAccessibilitySize ? 46 : 0)
            .accessibilityLabel(copy("favorites.actions") + " · " + title)
            .accessibilityIdentifier("atlas.favorite.menu." + String(ordinal))
            .disabled(saved.busy)
        }
        .overlay(alignment: .bottom) {
            if ordinal + 1 < total {
                Divider().padding(.leading, 46).allowsHitTesting(false)
            }
        }
        .listRowInsets(EdgeInsets(top: 0, leading: 16, bottom: 0, trailing: 16))
        .listRowSeparator(.hidden)
        .swipeActions(edge: .trailing, allowsFullSwipe: false) { actions(item) }
    }

    @ViewBuilder private func actions(_ item: AtlasFavorite) -> some View {
        Button(role: .destructive) {
            Task { await saved.remove(item) }
        } label: {
            Label(copy("favorites.remove"), systemImage: "trash")
        }
        .disabled(saved.busy).accessibilityIdentifier("atlas.favorite.remove")
        Button {
            onEdit()
            draft = item.label ?? ""
            editing = item
        } label: {
            Label(copy("favorites.rename"), systemImage: "pencil")
        }
        .disabled(saved.busy).accessibilityIdentifier("atlas.favorite.rename")
    }

    private func editor(_ item: AtlasFavorite) -> some View {
        let valid: Bool
        do { _ = try AtlasFavorite.cleaned(draft); valid = true } catch { valid = false }
        return NavigationStack {
            Form {
                Section {
                    TextField(name(item), text: $draft)
                        .accessibilityIdentifier("atlas.favorite.name")
                } footer: {
                    Text(verbatim: copy(valid ? "favorites.reset" : "favorites.invalid"))
                        .foregroundStyle(valid ? Color.secondary : Color.red)
                }
            }
            .navigationTitle(copy("favorites.rename")).navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(copy("common.close")) { editing = nil }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button(copy("settings.save")) {
                        let proposed = draft
                        editing = nil
                        Task { await saved.rename(item, label: proposed) }
                    }.disabled(!valid || saved.busy)
                        .accessibilityIdentifier("atlas.favorite.save")
                }
            }
        }.presentationDetents([.medium, .large])
    }
}
