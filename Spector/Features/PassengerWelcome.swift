import SwiftUI
import CoreLocation
import Combine

/// The guest address book never opens the operator's history or session files.
@MainActor
private final class PassengerHomeBook: PassengerHomeData {
    let isDemo = false
    let isConnected = false
    let supportedFares = PassengerDraft.classes
    let recentPlaces: [RidePlace] = []
    var pickupOnHome: GeoPoint? { nil }
    @Published private(set) var shortcuts = ShortcutBook()
    @Published private(set) var shortcutReadFailed = false
    @Published var issue: String?
    private let archive: ShortcutArchive
    private var write: Task<Void, Never>?

    init() {
        #if DEBUG
        if ProcessInfo.processInfo.arguments.contains("-isolatedUnpairedUITest") {
            archive = ShortcutArchive(file: nil)
            return
        }
        #endif
        let root = URL.applicationSupportDirectory.appending(path: "SpectorGuest", directoryHint: .isDirectory)
        archive = ShortcutArchive(file: root.appending(path: "shortcuts.json"))
    }

    func loadShortcuts() async {
        await write?.value
        do {
            shortcuts = try await archive.load()
            shortcutReadFailed = false
        } catch { shortcutReadFailed = true }
    }

    func updateShortcut(_ slot: HomeShortcut, place: RidePlace?) {
        guard !shortcutReadFailed else { issue = "home.shortcutError"; return }
        var next = shortcuts
        next[slot] = place
        guard next.isValid else { return }
        shortcuts = next
        let prior = write
        let value = next
        write = Task { [weak self, archive] in
            await prior?.value
            do { try await archive.save(value) }
            catch {
                guard let self, self.shortcuts == value else { return }
                self.issue = "home.shortcutError"
                self.shortcutReadFailed = true
            }
        }
    }
}

private enum PassengerHomeSheet: Identifiable {
    case places(AtlasJourney.Side, HomeCategory?)
    case shortcut(HomeShortcut, Bool)
    case settings, explorer
    var opensMap: Bool {
        switch self {
        case .explorer: return true
        default: return false
        }
    }
    var id: String {
        switch self {
        case let .places(side, category): return side.rawValue + (category?.identifier ?? "")
        case let .shortcut(slot, _): return slot.rawValue
        case .settings: return "settings"
        case .explorer: return "explorer"
        }
    }
}

/// Same system sheet, photo atlas, controls and detents as a signed-in ride.
/// The selected basemap is a sibling of the sheet, never its presentation host.
@MainActor
struct PassengerWelcome: View {
    @ObservedObject var bootstrap: PassengerBootstrap
    @ObservedObject var location: LocationProvider
    @EnvironmentObject private var preferences: AppPreferences
    @Environment(\.locale) private var locale
    @Environment(\.dynamicTypeSize) private var type
    @Environment(\.accessibilityReduceMotion) private var reduced
    @StateObject private var book = PassengerHomeBook()
    @StateObject private var artwork = HomeArtwork()
    @Namespace private var cardSpace
    @State private var panel = false
    @State private var detent = RidePanelPosition.expanded.detent
    @State private var height: CGFloat = 0
    @State private var sheet: PassengerHomeSheet?
    @State private var fromNavigatorTile = false

    // Only the atlas covers the screen. Keep the original taxi sheet and its
    // scroll position alive, and route dismissal to the same deferred action.
    private func destinationBinding(map: Bool) -> Binding<PassengerHomeSheet?> {
        Binding(get: { sheet?.opensMap == map ? sheet : nil }, set: { value in
            if value?.opensMap == map || (value == nil && sheet?.opensMap == map) { sheet = value }
        })
    }
    @State private var draft = PassengerDraft()
    @State private var deferred: (() -> Void)?
    @State private var catalog: AtlasCatalog?
    @State private var regionID = "sa-riyadh-ruh"
    @State private var camera = SpectorMapCamera(center: GeoPoint(latitude: 24.69065, longitude: 46.67533),
                                                zoom: 14, revision: UUID())
    @State private var memory = PassengerCameraMemory()
    @State private var visibleSize = CGSize(width: 382, height: 224)
    @State private var router = PassengerLocalRoute()
    @State private var locating = false
    @State private var fix: GeoPoint?
    @State private var failure = false
    @AppStorage(PassengerBasemap.preference) private var provider: PassengerBasemap = .spector
    var appearance = MapAppearance()

    private var region: AtlasCatalog.Region? { catalog?.regions.first { $0.id == regionID } }
    private var journey: AtlasJourney { draft.journey }
    private var visibleCenter: GeoPoint {
        memory.visible.flatMap { $0.revision == camera.revision ? $0.center : nil } ?? camera.center
    }
    private var expanded: PresentationDetent { RidePanelPosition.expanded.detent }
    private var mapBinding: Binding<PassengerBasemap> {
        Binding(get: { provider }, set: { next in
            guard provider != next else { return }
            memory.capture()
            provider = next
        })
    }
    private func copy(_ key: String) -> String { SpectorCopy.text(key, locale: locale) }

    var body: some View {
        GeometryReader { proxy in
            let covered = min(height > 0 ? height : proxy.size.height * 0.61, max(0, proxy.size.height - 150))
            let insets = UIEdgeInsets(top: proxy.safeAreaInsets.top + 106, left: 0,
                                      bottom: covered + proxy.safeAreaInsets.bottom, right: 0)
            ZStack(alignment: .top) {
                canvas(insets).ignoresSafeArea()
                ProgressiveMapBlur()
                    .frame(height: proxy.safeAreaInsets.top + 112)
                    .offset(y: -proxy.safeAreaInsets.top)
                header.padding(.horizontal, 16).padding(.top, 6)
            }
            .overlay(alignment: .bottom) {
                if detent != .large {
                    tools.padding(.horizontal, 12)
                        .padding(.bottom, covered + (provider == .apple ? 48 : 12))
                }
            }
            .onChange(of: CGSize(width: proxy.size.width, height: proxy.size.height - covered - 106),
                      initial: true) { _, size in
                if detent != .large { visibleSize = size }
            }
        }
        .background(Color.spectorSurface)
        .onAppear {
            if !panel {
                loadCatalog()
                panel = true
                detent = expanded
            }
        }
        .task { await artwork.load() }
        .task { await book.loadShortcuts() }
        .task(id: journey.revision) { await route() }
        .onChange(of: type) { _, size in if size.isAccessibilitySize && detent != .large { detent = expanded } }
        .onChange(of: location.isRequesting) { _, pending in
            if !pending && locating { acceptLocation() }
        }
        .task(id: location.location?.timestamp) {
            guard let time = location.location?.timestamp else { return }
            let remaining = max(0, time.addingTimeInterval(LocationProvider.maximumFixAge).timeIntervalSinceNow)
            do { try await Task.sleep(for: .seconds(remaining)) } catch { return }
            if time == location.location?.timestamp { fix = nil }
        }
        .sheet(isPresented: $panel) {
            NativeRidePresentation(selection: $detent, measuredHeight: $height, home: !draft.editing) {
                ZStack {
                    if draft.editing {
                        PassengerBookingPanel(draft: $draft, detent: $detent, bootstrap: bootstrap,
                            address: { sheet = .places($0, nil) }, home: {
                                draft.back()
                                detent = expanded
                                focus()
                            })
                    } else {
                        homePanel
                    }
                }
                .animation(SpectorMotion.panel(reduceMotion: reduced), value: draft.editing)
                .fullScreenCover(item: destinationBinding(map: true), onDismiss: {
                    fromNavigatorTile = false
                    applySelection()
                }) { route in
                    destination(route)
                        .navigatorZoom(in: cardSpace, enabled: fromNavigatorTile && !reduced)
                }
                .sheet(item: destinationBinding(map: false), onDismiss: applySelection) { route in
                    destination(route).presentationDetents([.large])
                }
                .alert(copy("common.error"), isPresented: Binding(get: { book.issue != nil },
                        set: { if !$0 { book.issue = nil } })) {
                    Button(copy("common.ok"), role: .cancel) {}
                } message: { Text(verbatim: copy(book.issue ?? "common.error")) }
            }
        }
    }

    private var homePanel: some View {
        VStack(spacing: 0) {
            HomePanel(store: book, artwork: artwork, namespace: cardSpace,
                destination: { sheet = .places(.end, $0) }, navigator: {
                    guard sheet == nil else { return }
                    fromNavigatorTile = true
                    sheet = .explorer
                }, plan: { sheet = .explorer },
                shortcut: { sheet = .shortcut($0, $1) }, quickRide: useShortcut)
            if detent != RidePanelPosition.homeCompact {
                SpectorPrimaryButton(title: "taxi.request") {
                    draft.edit()
                    detent = expanded
                }
                .accessibilityIdentifier("home.call")
                .padding(.horizontal, SpectorDesign.Space.page).padding(.vertical, 8)
            }
        }
    }

    private var header: some View {
        VStack(spacing: 2) {
            HStack(spacing: 10) {
                SpectorBrand()
                Spacer(minLength: 4)
                Menu {
                    Section(copy("atlas.city")) {
                        ForEach(catalog?.regions.filter { !$0.overview } ?? []) { city in
                            Button {
                                if regionID != city.id { move(to: city, center: city.anchor, zoom: 13) }
                            } label: {
                                Label(copy("atlas." + city.id), systemImage: city.id == regionID ? "checkmark" : "map")
                            }.disabled(draft.editing && !journey.empty && city.id != regionID)
                        }
                    }
                    appearance.choices()
                } label: {
                    Image(systemName: "square.3.layers.3d").font(.headline)
                        .frame(width: 44, height: 44).background(.regularMaterial, in: Circle())
                }
                .accessibilityLabel(copy("map.appearance")).accessibilityIdentifier("passenger.layers")
                MapRoundButton(icon: "person.crop.circle.fill", label: "profile.settings", initials: preferences.initials,
                               avatar: preferences.avatar) { sheet = .settings }
                    .accessibilityIdentifier("settings.open")
            }
            PassengerMapSwitch(provider: mapBinding)
        }
    }

    private var tools: some View {
        HStack(alignment: .bottom, spacing: 8) {
            if provider == .spector, let region {
                Text(verbatim: region.attribution)
                    .font(.caption2).lineLimit(3).fixedSize(horizontal: false, vertical: true)
                    .padding(.horizontal, 8).padding(.vertical, 5)
                    .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 10))
                    .allowsHitTesting(false)
            }
            Spacer(minLength: 0)
            MapGlassControls {
                HStack(spacing: 8) {
                    MapRoundButton(icon: "map", label: "atlas.title") { sheet = .explorer }
                        .accessibilityIdentifier("home.atlas")
                    if !journey.empty {
                        MapRoundButton(icon: "arrow.up.left.and.arrow.down.right", label: "map.route", action: focus)
                    }
                    MapRoundButton(icon: "location.fill", label: "map.locate") {
                        guard !location.isRequesting else { return }
                        locating = true
                        location.request()
                        if !location.isRequesting { acceptLocation() }
                    }
                    .accessibilityIdentifier("home.locate")
                    .overlay(alignment: .topTrailing) {
                        if locating { ProgressView().controlSize(.mini) }
                    }
                }
            }
        }
    }

    private var markers: [SpectorMapMarker] {
        var pins: [SpectorMapMarker] = []
        if let start = journey.start { pins.append(.init(point: start.point, title: start.title, kind: .pickup)) }
        if let end = journey.end { pins.append(.init(point: end.point, title: end.title, kind: .destination)) }
        if let fix, location.authorized { pins.append(.init(point: fix, title: copy("location.title"), kind: .location)) }
        return pins
    }

    @ViewBuilder private func canvas(_ insets: UIEdgeInsets) -> some View {
        let requested = memory.camera(for: camera)
        let selected = provider
        let observe: (GeoPoint, Double) -> Void = { point, zoom in
            guard selected == provider, requested.revision == camera.revision, point.isValid, zoom.isFinite else { return }
            memory.visible = .init(center: point, zoom: zoom, revision: requested.revision)
        }
        if provider == .apple {
            AppleRideMap(camera: requested, markers: markers, route: journey.route?.path ?? [],
                         viewportInsets: insets, onVisibleRegion: observe)
        } else if let catalog, let region {
            PassengerLocalMap(catalog: catalog, region: region, camera: requested, markers: markers,
                              route: journey.route?.path ?? [], insets: insets, viewport: observe,
                              alternative: { mapBinding.wrappedValue = .apple })
                .id(region.id)
        } else if failure {
            VStack {
                Text(verbatim: copy("atlas.unavailable"))
                Button(copy("common.retry"), action: loadCatalog)
            }.frame(maxWidth: .infinity, maxHeight: .infinity).padding(.top, insets.top).padding(.bottom, insets.bottom)
        } else {
            Color.spectorSurface
        }
    }

    @ViewBuilder private func destination(_ item: PassengerHomeSheet) -> some View {
        switch item {
        case .settings:
            PassengerGuestSettings(bootstrap: bootstrap, taxi: draft.intent)
        case .explorer:
            SpectorAtlasBrowser(preferred: regionID, initialCenter: visibleCenter) { intent in
                guard case .explorer? = sheet, deferred == nil else { return }
                deferred = {
                    if regionID != intent.destination.regionID { fix = nil }
                    regionID = intent.destination.regionID
                    draft.importStops(intent)
                    detent = expanded
                    focus()
                }
                sheet = nil
            }
        case let .places(side, category):
            if let catalog, let region {
                PassengerAddressPicker(catalog: catalog, region: region, pickup: side == .start,
                                       center: visibleCenter, airport: category == .airport) { stop in
                    deferred = {
                        if let fare = category?.fare { draft.choose(fare) }
                        set(side, stop)
                    }
                }.homeZoom(category, in: cardSpace, reduced: reduced)
            } else { missingCatalog }
        case let .shortcut(slot, use):
            if let catalog, let region {
                PassengerAddressPicker(catalog: catalog, region: region, pickup: false, center: visibleCenter) { stop in
                    deferred = {
                        book.updateShortcut(slot, place: RidePlace(name: stop.title, point: stop.point))
                        if use { set(.end, stop) }
                    }
                }
            } else { missingCatalog }
        }
    }

    private var missingCatalog: some View {
        VStack(spacing: 16) {
            Text(verbatim: copy("atlas.unavailable"))
            Button(copy("common.retry"), action: loadCatalog)
            Button(copy("common.close")) { sheet = nil }
        }
    }

    private func loadCatalog() {
        do {
            guard let root = AtlasCatalog.resourceDirectory else { throw AtlasFailure.unavailable }
            let base = try AtlasCatalog(root: root)
            AtlasOfflineModel.shared.configure(base)
            catalog = base
            failure = false
        } catch { failure = true }
    }

    private func applySelection() {
        let apply = deferred
        deferred = nil
        apply?()
    }

    private func set(_ side: AtlasJourney.Side, _ stop: AtlasStop) {
        draft.set(side, stop: stop)
        detent = expanded
        focus()
    }

    private func useShortcut(_ place: RidePlace) {
        guard let city = catalog?.regions.first(where: { !$0.overview && $0.contains(place.point) }),
              !draft.editing || journey.empty || city.id == regionID else { book.issue = "map.outsideCoverage"; return }
        let pin = AtlasPlace(id: "", kind: "pin", title: place.name, point: place.point, source: "Spector")
        guard let stop = AtlasStop(AtlasSelection(place: pin, doors: [], nearby: [], indexed: false),
                                   door: nil, region: city) else { book.issue = "booking.invalidPoint"; return }
        if regionID != city.id { move(to: city, center: stop.point, zoom: 16) }
        set(.end, stop)
    }

    private func move(to city: AtlasCatalog.Region, center: GeoPoint, zoom: Double) {
        if regionID != city.id {
            guard !draft.editing || journey.empty else { return }
            if !journey.empty { draft = PassengerDraft() }
            fix = nil
            regionID = city.id
        }
        camera = .init(center: center, zoom: zoom, revision: UUID())
    }

    private func acceptLocation() {
        locating = false
        guard let sample = location.freshLocation() else {
            book.issue = location.errorKey ?? "location.unavailable"
            return
        }
        let point = GeoPoint(sample.coordinate)
        guard let city = catalog?.regions.first(where: { !$0.overview && $0.contains(point) }),
              !draft.editing || journey.empty || city.id == regionID else { book.issue = "map.outsideCoverage"; return }
        move(to: city, center: point, zoom: 16)
        fix = point
    }

    private func focus() {
        if let fit = journey.frame(width: Double(visibleSize.width), height: max(176, Double(visibleSize.height)),
                                   includePinsOnly: true) {
            camera = .init(center: fit.center, zoom: fit.zoom, revision: UUID())
        } else if let stop = journey.end ?? journey.start {
            camera = .init(center: stop.point, zoom: 16, revision: UUID())
        }
    }

    private func route() async {
        guard journey.pending, let catalog, let region, let start = journey.start, let end = journey.end else { return }
        let token = journey.revision
        let position = camera.revision
        do {
            let selected = try await AtlasOfflineModel.shared.open(catalog, region: region)
            let plan = try await router.plan(catalog: selected, region: region, from: start, to: end)
            guard !Task.isCancelled else { return }
            if draft.finish(.success(plan), revision: token), position == camera.revision { focus() }
        } catch {
            if !Task.isCancelled { draft.finish(.failure(error), revision: token) }
        }
    }
}

@MainActor
private struct PassengerGuestSettings: View {
    @ObservedObject var bootstrap: PassengerBootstrap
    let taxi: AtlasTaxiIntent?
    @State private var signingIn = false
    @Environment(\.dismiss) private var dismiss
    @Environment(\.locale) private var locale
    private func copy(_ key: String) -> String { SpectorCopy.text(key, locale: locale) }

    var body: some View {
        NavigationStack {
            List {
                NavigationLink { LanguageSettingsView() } label: {
                    Label(copy("language.title"), systemImage: "globe")
                }
                NavigationLink { AppearanceSettingsView() } label: {
                    Label(copy("appearance.title"), systemImage: "circle.lefthalf.filled")
                }
                Button { signingIn = true } label: {
                    Label(copy("backend.connect"), systemImage: "person.crop.circle")
                }.accessibilityIdentifier("launch.connect")
            }
            .navigationTitle(copy("profile.settings"))
            .navigationBarTitleDisplayMode(.inline)
            .navigationDestination(isPresented: $signingIn) {
                ScrollView {
                    PassengerAccessForm(bootstrap: bootstrap, taxi: taxi, cancel: { signingIn = false })
                        .padding(SpectorDesign.Space.page)
                }
                .navigationTitle(copy("backend.connect")).navigationBarTitleDisplayMode(.inline)
            }
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(copy("common.close")) { dismiss() }.accessibilityIdentifier("guest.settings.close")
                }
            }
        }
    }
}
