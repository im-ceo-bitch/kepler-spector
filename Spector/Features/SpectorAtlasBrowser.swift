import SwiftUI
import UIKit
import Combine
import CoreLocation

private enum AtlasArrival {
    case place(AtlasAddressResult)
    case favorite(AtlasFavorite)
    case position(CLLocation)
}

private struct AtlasMarkerGroup: Identifiable {
    let id = UUID()
    let pageID: UUID
    let numbers: [Int]
}

/// Independent explorer. A passenger may inspect a different release without
/// editing the active session, pickup, quote, destination or trip.
@MainActor
struct SpectorAtlasBrowser: View {
    var launch = false
    var preferred: String? = nil
    var ridePicker: AtlasRidePick? = nil
    var initialTool: AtlasSearchTool = .search
    var initialCenter: GeoPoint? = nil
    var taxiReview: NavigatorTaxiReview? = nil
    var onTaxi: ((AtlasTaxiIntent) -> Void)? = nil
    @State private var traffic = AtlasTrafficStore()
    @Environment(\.scenePhase) private var phase
    @StateObject private var saved = AtlasSavedModel()
    @Environment(\.locale) private var locale
    @Environment(\.dismiss) private var dismiss
    @State private var catalog: AtlasCatalog?
    @State private var current = ""
    @State private var arrival: AtlasArrival?
    // The route outlives the map style and the transition between the Saudi
    // overview and the detailed licensed road pack.
    @State private var journey = AtlasJourney()
    @State private var failed = false
    @State private var request = UUID()
    @State private var fallback: MapHandoff?

    private var pendingFixDate: Date? {
        if case .position(let fix) = arrival { return fix.timestamp }
        return nil
    }

    private var trafficRegion: String? {
        guard ridePicker == nil, journey.route?.source != .testMotorcar, let catalog else { return nil }
        return journey.roadRegion(in: catalog)?.id
    }

    private func copy(_ key: String) -> String { SpectorCopy.text(key, locale: locale) }

    var body: some View {
        Group {
            if let catalog, let region = catalog.regions.first(where: { $0.id == current }) {
                AtlasScene(journey: $journey, traffic: traffic, catalog: catalog, region: region, launch: launch,
                           ridePicker: ridePicker, taxiReview: ridePicker == nil ? taxiReview : nil,
                           onTaxi: ridePicker == nil ? onTaxi : nil,
                           arrival: $arrival, initialTool: initialTool, initialCenter: initialCenter,
                           change: { newRegion, result in
                               guard let next = catalog.regions.first(where: { $0.id == newRegion }) else { return }
                               if !journey.empty && !journey.fits(in: next) { journey = AtlasJourney() }
                               arrival = result
                               current = newRegion
                           },
                           done: { dismiss() })
                .id(region.id)
            } else if failed {
                VStack(spacing: 12) {
                    Text(verbatim: copy(ridePicker == nil ? "atlas.unavailable" : "near.scopeUnavailable"))
                    Button(copy("common.retry")) { request = UUID() }
                    MapHandoffButton(target: .browse, pending: $fallback)
                    if !launch { Button(copy("common.close")) { dismiss() } }
                }.padding()
            } else { ProgressView() }
        }
        .mapHandoff($fallback)
        .environmentObject(saved)
        .onChange(of: phase, initial: true) { _, new in
            traffic.setForeground(new == .active)
            if new == .background, case .position = arrival { arrival = nil }
        }
        .task(id: pendingFixDate) {
            guard let stamp = pendingFixDate else { return }
            let remaining = stamp.addingTimeInterval(LocationProvider.maximumFixAge).timeIntervalSinceNow
            do { try await Task.sleep(for: .seconds(max(0, remaining))) } catch { return }
            if !Task.isCancelled && stamp == pendingFixDate { arrival = nil }
        }
        .onChange(of: trafficRegion) { _, current in
            if let subscribed = traffic.regionID, current != subscribed { traffic.stop() }
        }
        .task { await saved.reload() }
        .task(id: request) {
            guard catalog == nil else { return }
            failed = false
            do {
                guard let root = AtlasCatalog.resourceDirectory else { throw AtlasFailure.unavailable }
                let result = try AtlasCatalog(root: root)
                let fallback = "sa-riyadh-ruh"
                if let ridePicker {
                    let release = ridePicker.scope.release
                    let regionID = release.manifest.region_policy?.region_id ?? release.manifest.source.region
                    let matching = result.regions.filter { region in
                        !region.overview && region.contains(release.center) &&
                            (regionID == nil || region.id == regionID)
                    }
                    guard matching.count == 1, let target = matching.first else { throw AtlasFailure.unavailable }
                    current = target.id
                } else {
                    current = result.regions.first { $0.id == preferred }?.id ?? fallback
                }
                AtlasOfflineModel.shared.configure(result)
                catalog = result
            } catch { failed = true }
        }
    }
}

/// Keep geometry local to the sheet. During an interactive drag the OS has
/// not committed its next detent yet, but there is already room for content.
private final class AtlasPanelViewport {
    var height: CGFloat?
}

private struct AtlasPanelContents<Content: View>: View {
    let compact: Bool
    let minimumHeight: CGFloat
    let suspended: Bool
    let content: (Bool) -> Content
    @State private var narrow: Bool?
    @State private var viewport = AtlasPanelViewport()

    var body: some View {
        content(narrow ?? compact)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
            .frame(height: suspended ? viewport.height : nil, alignment: .top)
            .clipped()
            .onGeometryChange(for: CGFloat.self) { proxy in
                proxy.size.height
            } action: { height in
                guard !suspended, height > 0 else { return }
                // Non-observable. Opening search must not enlarge the hidden
                // reader and clamp its scroll position near the last row.
                viewport.height = height
                if narrow != (height < minimumHeight) { narrow = height < minimumHeight }
            }
    }
}

private enum AtlasPanelIdentity: Hashable {
    case search, browse, results, route, position
    case place(String, GeoPoint)
}

@MainActor
private struct AtlasScene: View {
    @Binding var journey: AtlasJourney
    let traffic: AtlasTrafficStore
    @State private var retainedCamera: UUID?
    @State private var priced: AtlasTrafficSnapshot?
    @State private var paint: SpectorTrafficOverlay?
    let catalog: AtlasCatalog
    let region: AtlasCatalog.Region
    let launch: Bool
    let ridePicker: AtlasRidePick?
    let taxiReview: NavigatorTaxiReview?
    let onTaxi: ((AtlasTaxiIntent) -> Void)?
    @Binding var arrival: AtlasArrival?
    let initialTool: AtlasSearchTool
    let initialCenter: GeoPoint?
    let change: (String, AtlasArrival?) -> Void
    @EnvironmentObject private var saved: AtlasSavedModel
    let done: () -> Void
    @Environment(\.locale) private var locale
    @EnvironmentObject private var preferences: AppPreferences
    @State private var labelLanguage: String?
    @State private var resolvedKey: String?
    @State private var renderer = UUID()
    @State private var renderedRevision: Int?
    @State private var renderedDark = false
    @State private var renderedLanguage: String?
    @State private var mapViewport = AtlasDriveViewport()
    @State private var camera: SpectorMapCamera?
    @State private var lastCenter: GeoPoint?
    @State private var zoom = 15.4
    @State private var style: URL?
    @State private var verifiedFallback: URL?
    @State private var index: AtlasIndex?
    @State private var loading = true
    @State private var failed = false
    @State private var retry = UUID()
    @State private var searching = false
    @State private var searchTool = AtlasSearchTool.search
    @State private var discoveryStart: AtlasDiscoveryQuery?
    @State private var discovery: AtlasSearchPage?
    @State private var searchID = UUID()
    @State private var searchCamera: SpectorMapCamera?
    @State private var resumeSearch: AtlasSearchPage?
    @State private var backToSearch: AtlasSearchPage?
    @State private var backToCamera: SpectorMapCamera?
    @State private var refreshID: UUID?
    @State private var pendingCategory: AtlasDiscoveryKind?
    @State private var mapEngine: AtlasDiscoverySearch?
    @State private var group: AtlasMarkerGroup?
    @State private var refreshing = false
    @State private var refreshTask: Task<Void, Never>?
    @State private var discoveryCamera: SpectorMapCamera?
    @State private var searchStart = AtlasAddressQuery()
    @State private var about = false
    @State private var handoff: MapHandoff?
    @Environment(\.scenePhase) private var phase
    @Environment(\.openURL) private var openURL
    @StateObject private var explorer = AtlasExplorerLocation()
    @State private var instruments = AtlasCameraInstruments()
    @State private var bearing = 0.0
    @State private var pitch = 0.0
    @State private var bearingBeforeHeading = 0.0
    @State private var outside: CLLocation?
    @State private var showingPosition = false
    @State private var beforePosition: PresentationDetent = Self.middle

    private var externalTarget: MapHandoff {
        .target(selected: door?.point ?? selection?.place.point, from: journey.start?.point,
                to: journey.end?.point, center: lastCenter ?? region.anchor, zoom: zoom)
    }
    @State private var selection: AtlasSelection?
    @State private var selectionSymbol: String?
    @State private var door: AtlasDoor?
    @State private var history = AtlasCardHistory()
    @State private var reading = AtlasCardHistory.Reading()
    // One presentation controller owns all vertical gestures. MapLibre receives
    // the destination inset once per detent, never the height of each drag frame.
    private static let bar = PresentationDetent.height(82)
    private static let middle = PresentationDetent.fraction(0.44)
    @State private var placeHeight: PresentationDetent = Self.middle
    @State private var beforeSearch: PresentationDetent = Self.middle
    @State private var beforePlace: PresentationDetent = Self.middle
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.dynamicTypeSize) private var typeSize
    // Search and Dynamic Type can temporarily remove the compact detent.
    // The camera, controls and binding must agree even before UIKit settles.
    private var activeHeight: PresentationDetent {
        panelStops.contains(placeHeight) ? placeHeight : Self.middle
    }

    private var expanded: Bool {
        get { activeHeight == .large }
        nonmutating set {
            withAnimation(SpectorMotion.panel(reduceMotion: reduceMotion)) {
                placeHeight = newValue || typeSize.isAccessibilitySize ? .large : Self.middle
            }
        }
    }
    private var collapsed: Bool { activeHeight == Self.bar }
    private var browsing: Bool { journey.empty && ridePicker == nil && !region.overview }
    private var planning: Bool { ridePicker == nil && !journey.empty }
    private var panelVisible: Bool {
        browsing || planning || discovery != nil || selection != nil || searching || showingPosition
    }
    private var inset: CGFloat {
        guard panelVisible else { return 0 }
        return min(max(0, mapSize.height - 116), collapsed ? 82 : mapSize.height * 0.44)
    }
    private var panelStops: Set<PresentationDetent> {
        if searching { return [Self.middle, .large] }
        if typeSize.isAccessibilitySize && (selection != nil || showingPosition || planning) { return [Self.middle, .large] }
        return [Self.bar, Self.middle, .large]
    }
    private var sheetHeight: Binding<PresentationDetent> {
        Binding(get: { activeHeight },
                set: { next in if panelStops.contains(next) { placeHeight = next } })
    }

    private func closePlace() {
        clear()
        withAnimation(SpectorMotion.panel(reduceMotion: reduceMotion)) {
            placeHeight = beforePlace == .large ? Self.middle : beforePlace
        }
        if let discoveryCamera, discovery != nil {
            restoreCamera(discoveryCamera)
        } else { fitJourney() }
    }

    private func closeSearch() {
        cancelLookup()
        endSearch()
        withAnimation(SpectorMotion.panel(reduceMotion: reduceMotion)) { placeHeight = beforeSearch }
    }

    private func revealSelection() {
        guard let selection else { return }
        showingPosition = false
        interruptFocus()
        if collapsed { expanded = false }
        RideFeedback.changed()
        focus(door?.point ?? selection.place.point, zoom: zoom)
    }

    private func collapseForMapGesture() {
        guard !searching else { return }
        // Neither an old place nor a pending "search here" may pull the
        // camera back after the user starts a new pan.
        cancelLookup()
        takeCamera()
        if refreshing { cancelRefresh() }
        guard panelVisible, !collapsed, !expanded, !typeSize.isAccessibilitySize else { return }
        withAnimation(SpectorMotion.panel(reduceMotion: reduceMotion)) { placeHeight = Self.bar }
    }

    @State private var chooseDoor = false
    @State private var sceneHeight: CGFloat = 660
    @State private var safeEdges = EdgeInsets()

    // Extend only the rendered tiles underneath the status bar and home
    // indicator. The toolbar, attribution and the center of interest stay safe.
    private var bleedEdges: Edge.Set {
        guard panelVisible else { return [] }
        return catalog.preview ? [.bottom] : [.top, .bottom]
    }

    private var mapInsets: UIEdgeInsets {
        guard panelVisible else { return .zero }
        let top = catalog.preview ? 0 : safeEdges.top
        return UIEdgeInsets(top: top + 62, left: 0, bottom: safeEdges.bottom + inset, right: 0)
    }
    @State private var lookup: Task<Void, Never>?
    @State private var pendingPlace: UUID?

    private func cancelLookup() {
        guard lookup != nil || pendingPlace != nil else { return }
        lookup?.cancel()
        lookup = nil
        pendingPlace = nil
    }

    private func finishLookup(_ request: UUID) {
        // A cancelled task may finish after a newer tap.
        guard pendingPlace == request else { return }
        lookup = nil
        pendingPlace = nil
    }

    @State private var lookupFailed = false
    @State private var first = true
    @State private var reporting = false
    @State private var previewing = false
    @State private var capturing = false
    @StateObject private var routeLocation = LocationProvider()
    @State private var locatingFor: UUID?
    @State private var fixError: String?
    @State private var roadDetails = false
    @State private var managingMaps = false
    @State private var mounted: AtlasCatalog?
    @State private var drivingRegion: String?
    private struct DriveRequest: Equatable {
        let id = UUID()
        let revision: UUID
        let priority: AtlasRoutePriority
    }
    @State private var driveRequest: DriveRequest?
    @State private var launchError: String?
    private var offline: AtlasOfflineModel { .shared }
    private var sourceKey: String {
        if mounted?.installed(region) == true { return "offline.source" }
        return catalog.preview ? "map.source.preview" : "map.source.bundled"
    }
    @State private var drive: AtlasDriveLaunch?
    @State private var confirmDrive = false
    @State private var proposedDrive: DriveRequest?
    @State private var section: (item: AtlasRoadSection, id: UUID, priority: AtlasRoutePriority)?
    private var highlighted: AtlasRoadSection? {
        guard let section, section.id == journey.revision, section.priority == journey.priority,
              selection == nil, discovery == nil else { return nil }
        return section.item
    }
    @State private var mapSize: CGSize = .zero
    @State private var installedPlanner: AtlasRouting?
    private var planner: AtlasRouting? { installedPlanner ?? bundledPlanner }
    @State private var bundledPlanner = Bundle.main.resourceURL.map {
        AtlasRouting(directory: $0.appendingPathComponent("SpectorRouting", isDirectory: true))
    }

    private func copy(_ key: String) -> String { SpectorCopy.text(key, locale: locale) }
    var appearance = MapAppearance()
    private var dark: Bool { appearance.dark }
    private var driving: Bool { !region.overview && appearance.driving }
    private var language: String { labelLanguage ?? region.language(for: locale.language.languageCode?.identifier ?? "en") }
    private var styleKey: String { language + (driving ? "-drive" : "-style") + (dark ? "-night" : "-day") + retry.uuidString + "-" + String(offline.revision(region.id)) }
    private var marker: [SpectorMapMarker] {
        var markers = [SpectorMapMarker]()
        if let a = journey.start { markers.append(.init(point: a.point, title: a.title, kind: .pickup)) }
        if let b = journey.end { markers.append(.init(point: b.point, title: b.title, kind: .destination)) }
        if let selected = selection, door == nil {
            let kind: SpectorMapMarker.Kind = ridePicker.map { $0.pickup ? .pickup : .destination } ?? .selection
            let place = selected.place
            if kind == .selection {
                let symbol = place.selectedSymbol(hint: selectionSymbol)
                let block = selected.footprintBuilding?.id ?? (place.usesSiteOutline ? place.id : nil)
                markers.append(.init(point: place.point, title: place.title, kind: kind, category: symbol,
                                     featureID: place.id.isEmpty ? nil : place.id, buildingID: block))
            } else {
                markers.append(.init(point: place.point, title: place.title, kind: kind))
            }
        }
        if let fix = currentFix {
            markers.append(.init(point: GeoPoint(fix.coordinate), title: copy("location.title"), kind: .location))
        }
        return markers
    }

    private func stopActions(for selection: AtlasSelection) -> AtlasStopActions? {
        guard let stop = AtlasStop(selection, door: door, region: region) else { return nil }
        // Never submit the previous place or door during a lookup or crossfade.
        return AtlasStopActions(stop: stop, picker: ridePicker, isCurrent: {
            guard !loading, !failed, pendingPlace == nil, !searching, !showingPosition, !collapsed,
                  let active = self.selection, active.place.id == selection.place.id,
                  active.place.point == selection.place.point else { return false }
            return AtlasStop(active, door: door, region: region) == stop
        }) { side in
            resetDiscovery()
            clear()
            commit(side, stop)
        }
    }

    private var taxiAction: ((AtlasTaxiIntent) -> Void)? {
        guard let onTaxi, ridePicker == nil else { return nil }
        return { intent in
            // A tap can complete after the user has edited a stop or begun
            // switching surfaces. Only the current pair may leave the map.
            guard phase == .active, panelIdentity == .route,
                  drive == nil, driveRequest == nil, !confirmDrive,
                  AtlasTaxiIntent(journey) == intent else { return }
            locatingFor = nil
            interruptFocus()
            onTaxi(intent)
        }
    }

    private func resizeCard() {
        withAnimation(SpectorMotion.panel(reduceMotion: reduceMotion)) {
            placeHeight = collapsed || expanded ? Self.middle : .large
        }
    }

    @ViewBuilder private func details(compact: Bool) -> some View {
        if showingPosition, let fix = currentFix {
            positionPanel(fix, compact: compact)
        } else if let selection, let index {
            AtlasCardView(selection: selection, door: door, index: index, region: region,
                          discover: { openNearby(around: selection) }, collapsed: compact,
                          expanded: (searching ? beforeSearch : placeHeight) == .large, resizeCard: resizeCard,
                          canGoBack: history.canGoBack || discovery != nil || backToSearch != nil,
                          onBack: goBack, onDoor: selectDoor,
                          onPlace: { inspect($0, returningTo: $1) }, onBrowse: { openSearch(from: $0) },
                          overview: region.overview, regionName: copy("atlas." + region.id),
                          onReport: { reporting = true }, onClose: closePlace,
                          language: language, symbol: selection.place.selectedSymbol(hint: selectionSymbol),
                          reading: reading, actions: stopActions(for: selection),
                          blocked: loading || failed || pendingPlace != nil)
            .id(AtlasPanelIdentity.place(selection.place.id, selection.place.point))
            .transition(.opacity)
        } else if let discovery {
            discoveryPanel(discovery, compact: compact)
        } else if browsing {
            AtlasBrowsePanel(region: region, ready: index != nil, collapsed: compact,
                search: { openSearch() }, nearby: { kind in
                    let query = AtlasDiscoveryQuery(center: lastCenter ?? region.anchor,
                                                    category: kind, language: language)
                    openSearch(tool: .nearby, initial: query)
                }, favorites: { openSearch(tool: .favorites) }, restore: restore)
        } else if ridePicker == nil {
            AtlasJourneyPanel(journey: journey, withdrawn: traffic.withdrawn, blocked: traffic.snapshot?.closures.isEmpty == false, overview: region.overview, locating: locatingFor != nil,
                locate: locate, details: { roadDetails = true }, drive: proposeDrive, taxi: taxiAction,
                canSearch: index != nil,
                search: { openSearch() },
                nearby: { openSearch(tool: .nearby) }, favorites: { openSearch(tool: .favorites) },
                prefer: { priority in
                    guard journey.priority != priority, panelIdentity == .route, !journey.waitingForEstimate,
                          driveRequest == nil, !confirmDrive else { return }
                    // Keep the chosen detent while replacing the road list.
                    interruptFocus()
                    section = nil
                    if journey.alternative == nil { journey.retryComparison() }
                    else { journey.prefer(priority) }
                }, swap: { clear(); journey.reverse() },
                clear: { clear(); journey = AtlasJourney() },
                fit: showEntireRoute, retry: { journey.refresh() },
                compact: compact, expand: {
                    // In compact landscape the middle detent can itself be
                    // shorter than the route reader. Do not trap its open button.
                    expanded = !collapsed || mapSize.height * 0.44 < 146
                }, hosted: panelVisible,
                catalog: catalog, language: language, selectRoad: sectionSelector)
            .disabled(driveRequest != nil)
            .overlay {
                if driveRequest != nil {
                    HStack(spacing: 10) {
                        ProgressView()
                        Text(verbatim: copy("atlas.route.preparing")).font(.subheadline.bold())
                    }
                    .padding(14).background(Color.spectorSurface, in: Capsule())
                    .shadow(color: .black.opacity(0.12), radius: 12, y: 4)
                }
            }
        } else {
            Text(verbatim: copy(ridePicker?.pickup == true ? "journey.pickStart" : "journey.pickEnd"))
                .font(.footnote).foregroundStyle(.secondary).padding(12)
        }
    }

    // A sheet covers part of the map, but does not change the canvas size.
    // Use the same unobstructed rectangle for A/B, both options and sections.
    private var routeArea: CGSize {
        let reserved: CGFloat = panelVisible ? inset + 62 : 0
        return CGSize(width: max(0, mapSize.width - 24),
                      height: max(0, mapSize.height - reserved))
    }

    private func showEntireRoute() {
        interruptFocus()
        section = nil
        if expanded {
            withAnimation(SpectorMotion.panel(reduceMotion: reduceMotion)) { placeHeight = Self.middle }
        }
        fitJourney()
    }

    private func fitJourney() {
        guard selection == nil, discovery == nil, !searching, !showingPosition, explorer.mode == .idle,
              let frame = journey.frame(width: Double(routeArea.width),
            height: Double(routeArea.height), includePinsOnly: journey.problem != nil) else { return }
        let scale = min(region.overview ? 10 : 20, max(Double(region.minzoom), frame.zoom))
        if let lastCenter, lastCenter.represents(frame.center), abs(zoom - scale) < 0.0001,
           abs(AtlasViewportMath.delta(from: bearing, to: 0)) < 0.01, pitch < 0.01 { return }
        focus(frame.center, zoom: scale, direction: 0, tilt: 0)
    }

    private func repaintTraffic() {
        paint = nil
        guard let report = traffic.snapshot, ridePicker == nil, journey.route?.source != .testMotorcar,
              journey.roadRegion(in: catalog)?.id == report.regionID else { return }
        if let plan = journey.route {
            paint = report.overlay(for: plan, from: 0, path: plan.path, at: Date())
        } else if !report.closures.isEmpty {
            paint = .init(path: [], spans: [], expiresAt: report.expiresAt, closures: report.closureLines)
        }
    }

    // Keep a report refresh independent of pin edits, map gestures, and the
    // active driver's own progress and camera. Identical data just renews.
    private func reconcileTraffic() {
        guard ridePicker == nil, journey.route?.source != .testMotorcar,
              let graph = journey.roadRegion(in: catalog) else { paint = nil; return }
        let report = traffic.snapshot
        guard report == nil || report?.regionID == graph.id else { paint = nil; return }
        if traffic.withdrawn {
            journey.retainDetour()
        } else if let old = priced, let report, old.graph == report.graph,
                  old.speeds == report.speeds, old.closures == report.closures,
                  !journey.pending, !journey.refreshingTimes, !journey.comparing, journey.route != nil {
            journey.renewTraffic(until: report.expiresAt)
        } else {
            section = nil
            journey.refreshTimes(using: report)
        }
        retainedCamera = journey.revision
        priced = report
        repaintTraffic()
    }

    private func calculate() async {
        guard !traffic.withdrawn else { return }
        guard ridePicker == nil, let a = journey.start, let b = journey.end,
              journey.pending || journey.refreshingTimes || (journey.route?.source.bundled == true && journey.alternative == nil && !journey.sameRoads)
        else { return }
        let id = journey.revision
        let cameraIntent = instruments.intent
        let priority = journey.priority
        let quiet = id == retainedCamera
        do {
            guard let planner else { throw AtlasRoutingError.unavailable }
            guard let graph = journey.roadRegion(in: catalog) else { throw AtlasRoutingError.outsideCoverage }
            let report = traffic.snapshot.flatMap { $0.graph == graph.graph_sha256 ? $0 : nil }
            priced = report
            let generation = traffic.revision
            if journey.pending || journey.refreshingTimes {
                let plan = try await planner.carPlan(region: graph, from: a.point, to: b.point, priority: priority, traffic: report).plan
                try Task.checkCancellation()
                guard generation == traffic.revision, report?.fresh(at: Date()) != false else {
                    traffic.validateClock()
                    return
                }
                guard journey.finish(.success(plan), for: id) else { return }
                repaintTraffic()
                if !quiet, cameraIntent == instruments.intent { fitJourney() }
            }
            guard journey.beginComparison(for: id) else { return }
            let before = lastCenter
            let beforeZoom = zoom
            // Do not delay the first result or erase it if the second search
            // reaches its budget. A/B edits and reversal invalidate both plans.
            let comparison = try? await planner.carPlan(region: graph, from: a.point, to: b.point, priority: priority.other, traffic: report).plan
            guard generation == traffic.revision, report?.fresh(at: Date()) != false else {
                traffic.validateClock()
                return
            }
            journey.compare(Task.isCancelled ? nil : comparison, for: id)
            if !quiet, cameraIntent == instruments.intent, !Task.isCancelled,
               journey.revision == id, journey.alternative != nil,
               before == lastCenter, abs(beforeZoom - zoom) < 0.01 { fitJourney() }
        } catch {
            if !Task.isCancelled, journey.revision == id {
                traffic.validateClock()
                journey.finish(.failure(error), for: id)
                repaintTraffic()
                if !quiet, cameraIntent == instruments.intent { fitJourney() }
            }
        }
    }

    private func commit(_ side: AtlasJourney.Side, _ stop: AtlasStop) {
        guard ridePicker == nil else { return }
        journey.set(side, stop)
        if region.overview, let graph = journey.roadRegion(in: catalog) {
            change(graph.id, nil)
        } else if journey.start == nil || journey.end == nil {
            focus(stop.point, zoom: 15)
        }
    }

    private func proposeDrive() {
        guard driveRequest == nil, drive == nil, planning, panelIdentity == .route,
              phase == .active, !confirmDrive, !traffic.withdrawn, !journey.waitingForEstimate,
              journey.route?.source == .localCar else { return }
        locatingFor = nil
        interruptFocus()
        proposedDrive = DriveRequest(revision: journey.revision, priority: journey.priority)
        confirmDrive = true
    }

    private func canStart(_ request: DriveRequest) -> Bool {
        request == driveRequest && phase == .active && !Task.isCancelled &&
        request.revision == journey.revision && request.priority == journey.priority &&
        panelIdentity == .route && drive == nil && !traffic.withdrawn && !journey.waitingForEstimate
    }

    private func startDrive(_ request: DriveRequest) async {
        // A Saudi overview can still have a route entirely inside Riyadh.
        // Mount the actual road region, independently of the visible atlas.
        guard canStart(request), let graph = journey.roadRegion(in: catalog) else {
            if !Task.isCancelled && request == driveRequest { launchError = "atlas.route.changed" }
            return
        }
        let version = offline.revision(graph.id)
        let chosen: AtlasCatalog
        do {
            chosen = try await offline.open(catalog, region: graph)
            try Task.checkCancellation()
        } catch {
            guard !Task.isCancelled, request == driveRequest else { return }
            launchError = "atlas.route.openError"
            return
        }
        traffic.validateClock()
        // Selecting the alternate route does not change journey.revision.
        // Require the exact priority, pack and A/B generation that was approved.
        guard canStart(request), version == offline.revision(graph.id), ridePicker == nil,
              graph == journey.roadRegion(in: catalog), let bundledPlanner, let start = journey.start,
              let stop = journey.end, journey.route?.source == .localCar,
              journey.route?.graph == graph.graph_sha256 else {
            if !Task.isCancelled && request == driveRequest { launchError = "atlas.route.changed" }
            return
        }
        guard !(failed && graph == region && chosen.pack == nil && catalog.preview),
              offline.beginGuidance(graph.id) else { managingMaps = true; return }
        let router: AtlasRouting
        if let pack = chosen.pack {
            if mounted?.pack?.directory == pack.directory, let installedPlanner { router = installedPlanner }
            else {
                let directory = catalog.root.deletingLastPathComponent().appendingPathComponent("SpectorRouting")
                router = AtlasRouting(directory: directory, pack: pack)
            }
        } else { router = bundledPlanner }
        drivingRegion = graph.id
        locatingFor = nil
        drive = AtlasDriveLaunch(planner: router, catalog: chosen, region: graph, start: start.point, destination: stop,
            priority: journey.priority, language: graph.language(for: language), locale: locale, traffic: traffic)
    }

    private var currentFix: CLLocation? {
        guard ridePicker == nil, explorer.precise, let fix = explorer.fix, LocationProvider.isFresh(fix, at: Date()),
              region.contains(GeoPoint(fix.coordinate)) else { return nil }
        return fix
    }

    private var mapFix: AtlasMapFix? {
        guard let fix = currentFix else { return nil }
        return AtlasMapFix(accuracy: fix.horizontalAccuracy, heading: explorer.heading, timestamp: fix.timestamp)
    }

    /// Invalidate the old camera's right to reposition the map immediately,
    /// including the period before the gesture publishes its final viewport.
    private func takeCamera() {
        guard ridePicker == nil else { return }
        instruments.intent &+= 1
        explorer.detach()
    }

    private func interruptFocus() {
        takeCamera()
        cancelLookup()
        cancelRefresh()
    }

    private func centerOnMe() {
        guard ridePicker == nil, !searching, !failed, !loading else { return }
        switch explorer.mode {
        case .idle:
            interruptFocus()
            showingPosition = false
            outside = nil
            fixError = nil
            group = nil
            section = nil
            explorer.start()
        case .locating:
            takeCamera()
        case .centered:
            if explorer.canUseHeading, !region.overview {
                bearingBeforeHeading = bearing
                explorer.followHeading()
            } else {
                takeCamera()
            }
        case .heading:
            takeCamera()
            if let lastCenter { focus(lastCenter, zoom: zoom, direction: bearingBeforeHeading) }
        }
        RideFeedback.changed()
    }

    private func updateExplorer(_ previous: AtlasLocationReading, _ next: AtlasLocationReading) {
        guard ridePicker == nil else { return }
        guard let fix = explorer.fix else {
            dismissPosition()
            if let outside {
                if handoff == .pin(GeoPoint(outside.coordinate)) { handoff = nil }
                self.outside = nil
            }
            return
        }
        guard next.mode == .centered || next.mode == .heading, !searching, phase == .active,
              LocationProvider.isFresh(fix, at: Date()) else { return }
        let point = GeoPoint(fix.coordinate)
        let initial = previous.mode == .locating || previous.mode == .idle
        guard region.contains(point) else {
            // Crossing the edge while following never silently changes packs.
            explorer.detach()
            if initial, journey.empty, selection == nil, discovery == nil,
               let other = catalog.regions.first(where: { $0.contains(point) && !$0.overview })
                ?? catalog.regions.first(where: { $0.contains(point) }) {
                change(other.id, .position(fix))
            } else {
                outside = fix
                fixError = "road.outsideFix"
            }
            return
        }
        guard !loading, !failed else { return }
        let level = initial ? (region.overview ? 10.0 : max(16.5, zoom)) : zoom
        let heading = next.mode == .heading ? next.heading : nil
        let turning = next.mode == .heading && previous.mode == .centered
        let target = heading ?? bearing
        if !initial, !turning, let lastCenter, point.atlasDistance(to: lastCenter) < 0.5,
           abs(AtlasViewportMath.delta(from: bearing, to: target)) < 0.6 { return }
        focus(point, zoom: level, direction: target, live: true, short: !initial && !turning)
    }

    private var readingNow: AtlasLocationReading {
        AtlasLocationReading(mode: explorer.mode, stamp: explorer.fix?.timestamp,
                             heading: explorer.mode == .heading ? explorer.heading : nil)
    }

    private func suspendExplorer() {
        guard ridePicker == nil else { return }
        takeCamera()
        explorer.clear()
        if let outside, handoff == .pin(GeoPoint(outside.coordinate)) { handoff = nil }
        outside = nil
        showingPosition = false
        // Only the receiving scene consumes a cross-region fix. The departing
        // scene also disappears, after its parent has set the next arrival.
        instruments.reset()
    }

    private func positionTapped(_ timestamp: Date) {
        guard let fix = currentFix, fix.timestamp == timestamp, !searching, !failed, !loading else { return }
        interruptFocus()
        if !showingPosition { beforePosition = activeHeight }
        showingPosition = true
        expanded = false
        RideFeedback.changed()
    }

    private func dismissPosition() {
        guard showingPosition else { return }
        showingPosition = false
        if searching {
            beforeSearch = beforePosition
            return
        }
        withAnimation(SpectorMotion.panel(reduceMotion: reduceMotion)) { placeHeight = beforePosition }
    }

    private func positionPanel(_ fix: CLLocation, compact: Bool) -> some View {
        let point = GeoPoint(fix.coordinate)
        return AtlasPositionPanel(fix: fix, compact: compact, overview: region.overview, expand: resizeCard,
            close: dismissPosition, mark: {
                guard showingPosition, !searching, currentFix === fix, !region.overview else { return }
                showingPosition = false
                handle(AtlasHit(id: nil, kind: "pin", title: nil, point: point, source: "Spector"))
            }, nearby: {
                guard showingPosition, !searching, currentFix === fix, let input = AtlasDiscoveryQuery(center: point, language: language)
                    .usingFix(point, accuracy: fix.horizontalAccuracy, timestamp: fix.timestamp,
                              now: Date(), region: region) else { return }
                openSearch(tool: .nearby, initial: input)
            }, copyPoint: {
                guard showingPosition, !searching, currentFix === fix else { return false }
                UIPasteboard.general.setItems([["public.utf8-plain-text": AtlasCardText.coordinates(point)]],
                                               options: [.localOnly: true])
                RideFeedback.changed()
                return true
            })
    }

    private func zoomBy(_ amount: Double) {
        guard let lastCenter, !loading, !failed, ridePicker == nil else { return }
        let next = AtlasViewportMath.clampedZoom(zoom + amount, minimum: Double(region.minzoom), overview: region.overview)
        guard abs(next - zoom) > 0.001 else { return }
        interruptFocus()
        focus(lastCenter, zoom: next)
        RideFeedback.changed()
    }

    private func resetNorth() {
        guard let lastCenter, !loading, !failed, ridePicker == nil else { return }
        interruptFocus()
        focus(lastCenter, zoom: zoom, direction: 0, tilt: 0)
        RideFeedback.changed()
    }

    // Route starts continue to use the separate one-shot provider and the
    // original verified AtlasStop gates, never the explorer's display sample.
    private func locate() {
        guard !routeLocation.isRequesting, ridePicker == nil, journey.end != nil else { return }
        takeCamera()
        outside = nil
        locatingFor = journey.revision
        fixError = nil
        routeLocation.request()
    }

    private func receive(_ fix: CLLocation?) {
        guard let fix, locatingFor == journey.revision, ridePicker == nil else { return }
        locatingFor = nil
        let point = GeoPoint(fix.coordinate)
        guard region.contains(point) else { fixError = "road.outsideFix"; return }
        guard routeLocation.authorized, let stop = AtlasStop(fix: point, accuracy: fix.horizontalAccuracy,
              timestamp: fix.timestamp, now: Date(), region: region, title: copy("near.fix")) else {
            fixError = "road.poorFix"; return
        }
        commit(.start, stop)
    }

    private var sectionSelector: (AtlasRoadSection) -> Void {
        let revision = journey.revision
        let priority = journey.priority
        return { item in
            guard journey.revision == revision, journey.priority == priority, !journey.waitingForEstimate,
                  panelIdentity == .route, drive == nil, driveRequest == nil else { return }
            withAnimation(SpectorMotion.panel(reduceMotion: reduceMotion)) { placeHeight = Self.middle }
            showSection(item)
        }
    }

    private func showSection(_ item: AtlasRoadSection) {
        guard let route = journey.route, let frame = AtlasJourney.viewport(paths: [item.path(in: route)],
              width: Double(routeArea.width), height: Double(max(0, routeArea.height - 60))) else { return }
        interruptFocus()
        if expanded || collapsed { expanded = false }
        section = (item, journey.revision, journey.priority)
        focus(frame.center, zoom: max(Double(region.minzoom), frame.zoom), direction: 0, tilt: 0)
    }

    @ViewBuilder private var roadFocusBar: some View {
        if let part = highlighted {
            HStack(spacing: 8) {
                Button { roadDetails = true } label: {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(verbatim: part.name ?? copy("road.unnamed")).font(.subheadline.bold()).lineLimit(2)
                        Text(verbatim: AtlasDriveFormat(locale: locale).distance(part.metres))
                            .font(.caption).foregroundStyle(.secondary)
                    }.frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                }.accessibilityHint(copy("road.details"))
                Button(action: showEntireRoute) {
                    Image(systemName: "xmark.circle.fill").frame(width: 44, height: 44)
                }.accessibilityLabel(copy("journey.fit")).accessibilityIdentifier("road.part.close")
            }
            .buttonStyle(.plain).padding(.leading, 14).padding(.vertical, 3)
            .background(Color.spectorSurface, in: SpectorDesign.card(18))
            .padding(.horizontal, 12).padding(.top, 6)
        }
    }

    private var roadSheet: some View {
        AtlasRoadDetails(journey: journey, traffic: traffic, planner: bundledPlanner, catalog: catalog, language: language, selectRoad: sectionSelector, country: catalog.regions.first(where: { $0.overview }),
            onFocus: { side in
                section = nil
                if let stop = side == .start ? journey.start : journey.end {
                    focus(stop.point, zoom: 18.1)
                }
            }, onRemove: { side in
                journey.remove(side)
                if let stop = journey.start ?? journey.end { focus(stop.point, zoom: 15) }
            }, useLocation: locate, onTest: { plan, request, priority in
                #if DEBUG
                // A motorway may leave the city even with both pins inside.
                if journey.acceptTest(plan, request: request, preference: priority) {
                    if journey.fits(in: region) { fitJourney() }
                    else { change("sa-national", nil) }
                }
                #endif
            }, onRestore: { journey.refresh() })
    }

    // The map stays in the same structural position while browsing, searching
    // and changing the current place, including the transition to route planning.
    private var mapContent: some View {
        VStack(spacing: 0) {
            if !panelVisible { header }
            if catalog.preview {
                Text(verbatim: copy(sourceKey)).font(.caption.bold())
                    .accessibilityIdentifier("atlas.mapSource")
                    .frame(maxWidth: .infinity).padding(.vertical, 4).background(.orange.opacity(0.18))
            }
            mapCanvas
                .overlay(alignment: .top) {
                    ZStack(alignment: .top) {
                        if panelVisible {
                            if ridePicker == nil { floatingTools }
                            else { pickerTools }
                        } else { roadFocusBar }
                        if ridePicker == nil, !searching, !failed, !loading, highlighted == nil {
                            AtlasRuler(instruments: instruments)
                                .padding(.top, panelVisible ? (discovery == nil ? 61 : 112) : 6)
                        }
                    }
                }
                .background {
                    GeometryReader { proxy in
                        Color.clear.onChange(of: proxy.size, initial: true) { _, size in
                            let resized = abs(mapSize.width - size.width) > 1
                            mapSize = size
                            guard planning, panelIdentity == .route, resized, !collapsed else { return }
                            if let highlighted { showSection(highlighted) } else { fitJourney() }
                        }
                    }
                }
            if !panelVisible { details(compact: false) }
        }
        .ignoresSafeArea(.keyboard)
    }

    var body: some View {
        toolHost(mapContent, inPanel: false)
        .sheet(isPresented: Binding(get: { panelVisible }, set: { visible in
            guard !visible, panelVisible else { return }
            if searching { closeSearch() }
            else if showingPosition { dismissPosition() }
            else if selection != nil { closePlace() }
        })) { mapPanel }
        .background {
            GeometryReader { geometry in
                Color.clear
                    .onChange(of: geometry.size.height, initial: true) { _, height in sceneHeight = height }
                    .onChange(of: geometry.safeAreaInsets, initial: true) { _, edges in safeEdges = edges }
            }
        }
        .onChange(of: language) { _, value in
            section = nil
            selection = selection?.translated(value)
            group = nil
            cancelRefresh()
            let restoreSamePage = discovery?.id == backToSearch?.id
            discovery = discovery?.translated(value)
            backToSearch = restoreSamePage ? discovery : backToSearch?.translated(value)
            if searching {
                cancelLookup()
                searchStart.language = value
                discoveryStart?.language = value
                resumeSearch = resumeSearch?.translated(value)
            }
        }
        .overlay(alignment: .top) {
            if !searching && (!panelVisible || !expanded) { AtlasFavoriteNotice(regionID: ridePicker == nil ? nil : region.id) }
        }
        .onChange(of: readingNow) { old, next in
            if next == readingNow { updateExplorer(old, next) }
        }
        .onChange(of: explorer.errorKey) { _, key in
            if let key, explorer.errorKey == key { outside = nil; fixError = key; explorer.errorKey = nil }
        }
        .onChange(of: phase) { _, value in
            if value == .background {
                locatingFor = nil
                driveRequest = nil
                confirmDrive = false
                proposedDrive = nil
                suspendExplorer()
            }
            if value == .active {
                explorer.revalidate()
                if explorer.mode == .centered || explorer.mode == .heading {
                    updateExplorer(AtlasLocationReading(mode: .idle, stamp: nil, heading: nil), readingNow)
                }
            }
        }
        .task(id: journey.revision) { await calculate() }
        .onChange(of: journey.revision) { _, _ in locatingFor = nil; repaintTraffic() }
        .onChange(of: drive != nil || previewing || capturing || roadDetails || managingMaps || about || reporting) { _, covered in
            if covered && explorer.mode != .idle { takeCamera() }
        }
        .onChange(of: journey.priority) { _, _ in repaintTraffic() }
        .onChange(of: traffic.revision) { _, _ in reconcileTraffic() }
        .onAppear {
            traffic.validateClock()
            if journey.route?.source == .localCar,
               traffic.withdrawn || traffic.snapshot != nil || journey.route?.trafficExpires != nil ||
               journey.alternative?.trafficExpires != nil {
                reconcileTraffic()
            } else { repaintTraffic() }
        }
        .onReceive(NotificationCenter.default.publisher(for: UIApplication.didReceiveMemoryWarningNotification)) { _ in
            AtlasPalette.releaseImages()
            Task { await NavigatorCartography.shared.purge() }
        }
        .onReceive(routeLocation.$location, perform: receive)
        .onReceive(routeLocation.$errorKey) { error in
            guard let error, locatingFor == journey.revision else { return }
            locatingFor = nil
            fixError = error
        }
        .task(id: driveRequest) {
            guard let driveRequest else { return }
            await startDrive(driveRequest)
            if self.driveRequest == driveRequest { self.driveRequest = nil }
        }
        .background(Color.spectorSurface)
        .task(id: styleKey) { await load() }
        .onDisappear { suspendExplorer(); locatingFor = nil; cancelLookup(); cancelRefresh() }
    }

    private func modal(_ value: Binding<Bool>, _ panel: Bool) -> Binding<Bool> {
        Binding(get: { panelVisible == panel && value.wrappedValue },
                set: { if panelVisible == panel { value.wrappedValue = $0 } })
    }

    private func toolHost<Content: View>(_ content: Content, inPanel: Bool) -> some View {
        content
        .mapHandoff(Binding(get: { panelVisible == inPanel ? handoff : nil },
                            set: { if panelVisible == inPanel { handoff = $0 } }))
        .sheet(isPresented: modal($managingMaps, inPanel)) {
            AtlasOfflineView(model: offline, selected: region.id)
        }
        .fullScreenCover(isPresented: modal($previewing, inPanel)) {
            if let style { NavigationPreview(region: region, style: style) }
        }
        .fullScreenCover(isPresented: modal($capturing, inPanel)) {
            FieldCaptureView(region: region, style: style)
        }
        .alert(copy("near.gps"), isPresented: Binding(get: { panelVisible == inPanel && fixError != nil }, set: { if !$0 && panelVisible == inPanel { fixError = nil } })) {
            if let outside {
                Button(copy("handoff.open")) {
                    explorer.revalidate()
                    guard explorer.fix === outside, LocationProvider.isFresh(outside, at: Date()) else { return }
                    handoff = .pin(GeoPoint(outside.coordinate))
                }
            }
            if fixError == "location.denied", let settings = URL(string: UIApplication.openSettingsURLString) {
                Button(copy("settings.openSystem")) { openURL(settings) }
            }
            Button(copy("common.ok"), role: .cancel) { fixError = nil }
        } message: {
            if let fixError { Text(verbatim: copy(fixError)) }
        }
        .sheet(isPresented: modal($about, inPanel)) { coverageSheet }
        .alert(copy("address.searchUnavailable"), isPresented: modal($lookupFailed, inPanel)) {
            Button(copy("common.ok")) {}
        }
    }

    private var panelIdentity: AtlasPanelIdentity {
        if searching { return .search }
        if showingPosition { return .position }
        if let place = selection?.place { return .place(place.id, place.point) }
        if discovery != nil { return .results }
        return browsing ? .browse : .route
    }

    private var panelBody: some View {
        ZStack(alignment: .top) {
            // Keep the current reader mounted while the directory owns focus.
            // Search results must be the only accessible, tappable content.
            if selection != nil || discovery != nil || (panelVisible && !searching) {
                AtlasPanelContents(compact: collapsed,
                    minimumHeight: selection == nil ? 146 : min(184, max(112, mapSize.height * 0.34)),
                    suspended: searching) { compact in
                    VStack(spacing: 0) { details(compact: compact) }
                        .padding(.top, 14)
                }
                .opacity(searching ? 0 : 1)
                .allowsHitTesting(!searching)
                .accessibilityHidden(searching)
                .transition(.opacity)
            }
            if searching { searchContent.id(searchID).transition(.opacity) }
        }
        .animation(SpectorMotion.reveal(reduceMotion: reduceMotion), value: panelIdentity)
        .safeAreaInset(edge: .bottom, spacing: 0) {
            if expanded && !searching {
                AtlasFavoriteNotice(regionID: ridePicker == nil ? nil : region.id)
            }
        }
    }

    private var mapPanel: some View {
        toolHost(panelBody, inPanel: true)
        // The route shares the existing sheet. All of its presentations
        // belong to the foreground host, never to a covered presenter.
        .alert(copy("guide.confirm"), isPresented: $confirmDrive) {
            Button(copy("guide.start")) {
                driveRequest = proposedDrive
                proposedDrive = nil
            }.accessibilityIdentifier("drive.start")
            Button(copy("common.back"), role: .cancel) { proposedDrive = nil }
        } message: { Text(verbatim: copy("guide.notice")) }
        .alert(copy("atlas.title"), isPresented: Binding(get: { launchError != nil },
                                                        set: { if !$0 { launchError = nil } })) {
            Button(copy("common.ok"), role: .cancel) { launchError = nil }
        } message: {
            if let launchError { Text(verbatim: copy(launchError)) }
        }
        .fullScreenCover(item: $drive, onDismiss: {
            if let drivingRegion { offline.endGuidance(drivingRegion) }
            drivingRegion = nil
        }) { input in
            AtlasGuideView(launch: input)
        }
        .sheet(isPresented: $roadDetails) { roadSheet }
        .presentingTaxiReview(taxiReview)
        .presentationDetents(panelStops, selection: sheetHeight)
        .presentationCompactAdaptation(horizontal: .automatic, vertical: .none)
        .onChange(of: typeSize) { _, value in
            if value.isAccessibilitySize && (selection != nil || planning || showingPosition) {
                placeHeight = .large
                if searching { beforeSearch = .large }
            }
        }
        .presentationCornerRadius(SpectorDesign.Radius.sheet)
        .presentationDragIndicator(.visible)
        .presentationBackground(Color.spectorSurface)
        .presentationBackgroundInteraction(searching ? .disabled : .enabled(upThrough: Self.middle))
        .presentationContentInteraction(.resizes)
        .accessibilityAction(.escape) {
            if searching { closeSearch() }
            else if showingPosition { dismissPosition() }
            else if selection != nil { closePlace() }
            else if discovery != nil { resetDiscovery(); fitJourney() }
            else if planning && expanded { placeHeight = Self.middle }
            else if !launch { done() }
        }
        .interactiveDismissDisabled(browsing || planning || discovery != nil || (searching && selection != nil))
        .sheet(item: $group) { item in groupContent(item) }
        .sheet(isPresented: $chooseDoor) {
            if let selection {
                AtlasEntranceList(selection: selection, door: door, onDoor: selectDoor, language: language)
                    .presentationDetents([.medium, .large])
            }
        }
        .sheet(isPresented: $reporting) {
            if let place = selection?.place {
                let point = door?.point ?? place.point
                AtlasObservationSheet(region: region.id, zoom: zoom, dark: dark,
                    id: door?.id ?? (place.id.isEmpty ? nil : place.id), name: place.title,
                    lon: point.longitude, lat: point.latitude, mapSHA256: region.archive_sha256)
            }
        }
    }

    private var coverageSheet: some View {
        AtlasCoverageView(catalog: mounted ?? catalog, region: region, center: lastCenter ?? region.anchor,
                          zoom: zoom, language: language, driving: driving, dark: dark,
                          sourceKey: sourceKey, failed: failed)
    }

    private var regionMenu: some View {
        Menu {
            ForEach(catalog.regions) { item in
                Button {
                    if item != region { clear(); change(item.id, nil) }
                } label: {
                    Label(copy("atlas." + item.id), systemImage: item == region ? "checkmark" : "map")
                }
                .disabled(item != region && (ridePicker != nil ||
                    (region.overview && !journey.empty && item.id == "sa-riyadh-ruh" && !journey.fits(in: item))))
            }
            Section {
                Button { managingMaps = true } label: {
                    Label(copy("offline.title"), systemImage: "arrow.down.circle")
                }.accessibilityIdentifier("atlas.offline")
            }
            #if DEBUG
            Section {
                ForEach(catalog.display.scenes.filter { $0.region == region.id }, id: \.id) { scene in
                    Button {
                        labelLanguage = scene.lang
                        focus(GeoPoint(latitude: scene.center[1], longitude: scene.center[0]), zoom: scene.zoom)
                    } label: {
                        Text(verbatim: "Labs · " + scene.id)
                    }.accessibilityIdentifier("scene." + scene.id)
                }
            }
            #endif
        } label: {
            HStack(spacing: 5) {
                Text(verbatim: copy("atlas." + region.id)).font(.subheadline.bold()).lineLimit(1)
                Image(systemName: "chevron.down").font(.caption2)
            }
        }.accessibilityIdentifier("atlas.region")
    }

    private var locationAction: String {
        switch explorer.mode {
        case .idle: return "location.title"
        case .locating: return "atlas.camera.cancel"
        case .centered: return !region.overview && explorer.canUseHeading ? "atlas.camera.turn" : "atlas.camera.stop"
        case .heading: return "atlas.camera.stop"
        }
    }
    private var locationState: String {
        switch explorer.mode {
        case .idle: return ""
        case .locating: return copy("near.locating")
        case .centered: return copy("atlas.camera.centered")
        case .heading: return copy("atlas.camera.heading")
        }
    }
    @ViewBuilder private var locationControl: some View {
        if ridePicker == nil {
            Button(action: centerOnMe) {
                Group {
                    switch explorer.mode {
                    case .locating: ProgressView().controlSize(.small)
                    case .idle: Image(systemName: "location")
                    case .centered: Image(systemName: "location.fill").foregroundStyle(.blue)
                    case .heading: Image(systemName: "location.north.line.fill").foregroundStyle(.blue)
                    }
                }
                .transition(reduceMotion ? .opacity : .scale(scale: 0.78).combined(with: .opacity))
                .animation(SpectorMotion.selection(reduceMotion: reduceMotion), value: explorer.mode)
                .frame(width: 44, height: 44).contentShape(Rectangle())
            }
            .disabled(failed || loading || locatingFor != nil)
            .accessibilityLabel(copy(locationAction)).accessibilityValue(Text(verbatim: locationState))
            .accessibilityIdentifier("atlas.locate")
            .accessibilityAction(named: Text(verbatim: copy("atlas.camera.zoomIn"))) { zoomBy(1) }
            .accessibilityAction(named: Text(verbatim: copy("atlas.camera.zoomOut"))) { zoomBy(-1) }
        }
    }

    @ViewBuilder private var cameraActions: some View {
        if ridePicker == nil {
            Section {
                Button { zoomBy(1) } label: { Label(copy("atlas.camera.zoomIn"), systemImage: "plus.magnifyingglass") }
                    .disabled(loading || failed || zoom >= (region.overview ? 10 : 20))
                    .accessibilityIdentifier("atlas.zoom.in")
                Button { zoomBy(-1) } label: { Label(copy("atlas.camera.zoomOut"), systemImage: "minus.magnifyingglass") }
                    .disabled(loading || failed || zoom <= Double(region.minzoom))
                    .accessibilityIdentifier("atlas.zoom.out")
                Button(action: resetNorth) { Label(copy("atlas.camera.north"), systemImage: "location.north") }
                    .disabled(loading || failed).accessibilityIdentifier("atlas.north")
            }
        }
    }

    @ViewBuilder private var developerControl: some View {
        #if DEBUG
        if !region.overview {
            Menu {
                Button { previewing = true } label: {
                    Label(copy("nav.title"), systemImage: "play.circle")
                }.disabled(style == nil).accessibilityIdentifier("nav.launch")
                Button { capturing = true } label: {
                    Label(copy("field.title"), systemImage: "record.circle")
                }.accessibilityIdentifier("field.launch")
            } label: { Image(systemName: "arrow.triangle.turn.up.right.diamond").frame(width: 44, height: 44) }
            .accessibilityLabel(copy("nav.tools")).accessibilityIdentifier("nav.tools")
        }
        #endif
    }

    private var searchControl: some View {
        Button { openSearch() } label: { Image(systemName: "magnifyingglass").frame(width: 44, height: 44) }
            .disabled(index == nil).accessibilityLabel(copy("atlas.search")).accessibilityIdentifier("atlas.search")
    }

    private var layerMenu: some View {
        Menu {
            appearance.choices(overview: region.overview)
            cameraActions
            Section { MapHandoffButton(target: externalTarget, pending: $handoff) }
            Menu {
                ForEach(region.locales, id: \.self) { code in
                    Button { labelLanguage = code } label: {
                        Label(copy("atlas.lang." + code), systemImage: code == language ? "checkmark" : "globe")
                    }
                }
            } label: { Label(copy("atlas.lang." + language), systemImage: "globe") }
            if launch || onTaxi != nil {
                Menu {
                    ForEach(AppLanguage.allCases) { item in
                        Button {
                            labelLanguage = nil
                            preferences.language = item
                        } label: {
                            Label(item.title, systemImage: preferences.language == item ? "checkmark" : "character.bubble")
                        }.accessibilityIdentifier("interface." + item.rawValue)
                    }
                } label: { Label(copy("language.title"), systemImage: "character.bubble") }
                .accessibilityIdentifier("interface.language")
            }
            Button { about = true } label: { Label(copy("coverage.title"), systemImage: "info.circle") }
                .accessibilityIdentifier("atlas.coverage")
        } label: { Image(systemName: driving ? "car.fill" : "square.3.layers.3d").frame(width: 44, height: 44) }
        .accessibilityLabel(copy("map.appearance")).accessibilityIdentifier("atlas.layers")
    }

    @ViewBuilder private var closeControl: some View {
        if !launch {
            Button(action: done) {
                Image(systemName: "xmark.circle.fill").symbolRenderingMode(.hierarchical).frame(width: 44, height: 44)
            }
                .accessibilityLabel(copy("common.close")).accessibilityIdentifier("atlas.close")
        }
    }

    private var header: some View {
        HStack(spacing: 3) {
            regionMenu
            Spacer(minLength: 0)
            locationControl
            developerControl
            searchControl
            layerMenu
            closeControl
        }
        .buttonStyle(SpectorPressStyle()).font(.title3)
        .padding(.horizontal, 12).frame(minHeight: 48)
    }

    private var floatingTools: some View {
        let tight = min(sceneHeight, mapSize.height) - inset < 260
        return VStack(spacing: 0) {
            HStack(spacing: 8) {
                regionMenu
                    .padding(.horizontal, 15).frame(minHeight: 44)
                    .background(Color.spectorSurface, in: Capsule())
                Spacer(minLength: 0)
                HStack(spacing: 0) {
                    developerControl
                    if planning || selection != nil || discovery != nil || showingPosition { searchControl }
                    if tight {
                        layerMenu
                        locationControl
                    }
                    closeControl
                }
                .background(Color.spectorSurface, in: Capsule())
            }
            if highlighted != nil && !searching && !showingPosition { roadFocusBar }
            else { searchHere }
            Spacer(minLength: 0)
            if !tight {
                HStack(alignment: .bottom, spacing: 6) {
                    if ridePicker == nil {
                        AtlasCompassControl(instruments: instruments, reset: resetNorth)
                            .padding(.bottom, 31)
                    }
                    Spacer(minLength: 0)
                    VStack(spacing: 0) {
                        layerMenu
                        if ridePicker == nil {
                            Divider().frame(width: 26)
                            locationControl
                        }
                    }
                    .frame(width: 48)
                    .padding(.vertical, 3.5)
                    .background(Color.spectorSurface, in: Capsule())
                }
            }
        }
        .font(.system(size: 19, weight: .medium))
        .buttonStyle(SpectorPressStyle())
        .padding(.horizontal, 16).padding(.top, 8).padding(.bottom, inset + 16)
        .animation(SpectorMotion.panel(reduceMotion: reduceMotion), value: inset)
        .shadow(color: .black.opacity(0.10), radius: 5, y: 2)
        .allowsHitTesting(!searching)
        .accessibilityHidden(searching)
    }

    private var pickerTools: some View {
        VStack(spacing: 6) {
            HStack(spacing: 8) {
                regionMenu
                    .padding(.horizontal, 15).frame(minHeight: 44)
                    .background(Color.spectorSurface, in: Capsule())
                Spacer(minLength: 0)
                HStack(spacing: 0) {
                    developerControl
                    if selection != nil || discovery != nil { searchControl }
                    closeControl
                }
                .background(Color.spectorSurface, in: Capsule())
            }
            HStack(alignment: .top, spacing: 6) {
                Spacer(minLength: 0)
                searchHere
                Spacer(minLength: 0)
                VStack(spacing: 0) {
                    layerMenu
                    if ridePicker == nil {
                        Divider().frame(width: 26)
                        locationControl
                    }
                }
                .frame(width: 46)
                .padding(.vertical, 2)
                .background(Color.spectorSurface, in: Capsule())
            }
        }
        .font(.system(size: 19, weight: .medium))
        .buttonStyle(SpectorPressStyle())
        .padding(.horizontal, 14).padding(.top, 8)
        .shadow(color: .black.opacity(0.10), radius: 5, y: 2)
        .allowsHitTesting(!searching)
        .accessibilityHidden(searching)
    }

    @ViewBuilder private var mapCanvas: some View {
        ZStack(alignment: .bottomLeading) {
            if loading && !failed && ridePicker == nil {
                Color(uiColor: AtlasPalette.canvasColor(dark: dark))
            } else {
                Color.spectorSurface
            }
            if failed {
                VStack(spacing: 10) {
                    Text(verbatim: copy("atlas.unavailable"))
                    Button(copy("common.retry")) { retry = UUID() }.buttonStyle(.bordered)
                    MapHandoffButton(target: externalTarget, pending: $handoff).buttonStyle(.bordered)
                    if catalog.preview {
                        Button { managingMaps = true } label: {
                            Label(copy("offline.title"), systemImage: "arrow.down.circle")
                        }.buttonStyle(.borderedProminent).accessibilityIdentifier("atlas.manageMissing")
                    }
                }.padding().frame(maxWidth: .infinity, maxHeight: .infinity)
                    .padding(.bottom, inset)
            } else if let style, let camera {
                let attempt = renderer
                let markerPage = discovery?.id
                SpectorNativeMap(styleURL: style, packLease: mounted?.pack, camera: camera, markers: marker,
                                 route: journey.route?.path ?? [], traffic: paint, alternative: journey.alternative?.path ?? [],
                                 onAlternative: {
                    guard attempt == renderer, self.style == style, !failed, !loading,
                          !journey.waitingForEstimate, journey.alternative != nil, panelIdentity == .route,
                          driveRequest == nil, !confirmDrive, drive == nil else { return }
                    interruptFocus()
                    section = nil
                    let other = journey.priority.other
                    journey.prefer(other)
                    if collapsed { expanded = false }
                }, focusSection: highlighted,
                    viewportInsets: mapInsets, onViewport: { point, scale in
                    guard attempt == renderer, self.style == style, !failed else { return }
                    if ridePicker != nil, region.contains(point) { lastCenter = point; zoom = scale }
                }, reduceMotion: reduceMotion, atlasRegion: region, atlasLanguage: renderedLanguage ?? language, onAtlasTap: { tap in
                    guard attempt == renderer, self.style == style, !failed, !loading else { return }
                    handle(tap)
                }, onSelectedMarkerTap: {
                    guard attempt == renderer, self.style == style, !failed, !loading else { return }
                    revealSelection()
                }, onAtlasPan: {
                    guard attempt == renderer, self.style == style, !failed, !loading else { return }
                    collapseForMapGesture()
                }, entranceBadges: selection?.badges(selected: door) ?? [], onEntranceTap: { result in
                    guard attempt == renderer, self.style == style, !failed, !loading else { return }
                    switch result {
                    case .select(let item): selectDoor(item)
                    case .choose:
                        cancelLookup()
                        chooseDoor = true
                    case .miss: break
                    }
                }, discoveryMarkers: selection == nil ? (discovery?.markers ?? []) : [], onDiscoveryTap: { result in
                    guard attempt == renderer, self.style == style, !failed, !loading, !refreshing,
                          markerPage == discovery?.id else { return }
                    handleDiscovery(result)
                }, routeDark: renderedDark, navigatorCartography: verifiedFallback != nil,
                    instruments: ridePicker == nil ? instruments : nil, explorerFix: mapFix,
                    onExplorerPosition: { timestamp in
                        guard attempt == renderer, self.style == style else { return }
                        positionTapped(timestamp)
                    }, onExplorerPose: { point, level, yaw, tilt in
                        guard ridePicker == nil, self.camera?.revision == camera.revision,
                              attempt == renderer, self.style == style, !failed, region.contains(point) else { return }
                        lastCenter = point
                        zoom = level
                        bearing = yaw
                        pitch = tilt
                    }, driveViewport: ridePicker == nil ? mapViewport : nil, onStatus: { ok in
                    guard attempt == renderer, self.style == style, !failed else { return }
                    finishMapLoad(ok)
                })
                    .id(style.absoluteString + attempt.uuidString)
                    .ignoresSafeArea(.container, edges: bleedEdges)
                    .task(id: style) {
                        do { try await Task.sleep(for: .seconds(25)) } catch { return }
                        guard !Task.isCancelled, loading, attempt == renderer, self.style == style else { return }
                        finishMapLoad(false)
                    }
                Button { about = true } label: {
                    Text(verbatim: region.overview ? "© OpenStreetMap" : "© OpenStreetMap · Overture")
                        .font(.caption2).padding(.horizontal, 8).padding(.vertical, 5)
                        .background(Color.spectorSurface, in: Capsule())
                }.buttonStyle(.plain).padding(.leading, 10).padding(.bottom, inset + 8)
                .animation(SpectorMotion.panel(reduceMotion: reduceMotion), value: inset)
                .accessibilityIdentifier("atlas.attribution")
                .accessibilityValue(Text(verbatim: renderedState))
                if loading {
                    ProgressView().padding().frame(maxWidth: .infinity, maxHeight: .infinity)
                        .padding(.bottom, inset).allowsHitTesting(false)
                }
            } else {
                VStack(spacing: 12) {
                    ProgressView()
                    if region.id == "uz-tashkent", first, !catalog.preview {
                        Text(verbatim: copy("atlas.unpack")).font(.subheadline).foregroundStyle(.secondary)
                    }
                }.frame(maxWidth: .infinity, maxHeight: .infinity).padding(.bottom, inset)
            }
        }.frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private var renderedState: String {
        #if DEBUG
        if ProcessInfo.processInfo.arguments.contains("-isolatedUnpairedUITest"),
           !loading, !failed, resolvedKey == styleKey, let style, let lastCenter {
            let view = String(format: "%.5f,%.5f,%.2f", locale: Locale(identifier: "en_US_POSIX"),
                              lastCenter.longitude, lastCenter.latitude, zoom)
            let verify = ProcessInfo.processInfo.arguments.contains("-verifyNavigatorCartography")
            let name = verify ? style.deletingLastPathComponent().lastPathComponent + "/" + style.lastPathComponent
                              : style.lastPathComponent
            return [region.id, name, view, String(journey.route?.path.count ?? 0)].joined(separator: "|")
        }
        #endif
        return copy(sourceKey)
    }

    private func snapshot() -> SpectorMapCamera {
        SpectorMapCamera(center: lastCenter ?? region.anchor, zoom: zoom, revision: UUID(),
                         bearing: bearing, pitch: pitch)
    }

    private func restoreCamera(_ frame: SpectorMapCamera) {
        focus(frame.center, zoom: frame.zoom, direction: frame.bearing, tilt: frame.pitch)
    }

    private func focus(_ point: GeoPoint, zoom: Double, direction: Double? = nil, tilt: Double? = nil,
                       live: Bool = false, short: Bool = false) {
        guard point.isValid, zoom.isFinite else { return }
        if !live, explorer.mode != .idle { takeCamera() }
        lastCenter = point
        self.zoom = AtlasViewportMath.clampedZoom(zoom, minimum: Double(region.minzoom), overview: region.overview)
        bearing = AtlasViewportMath.normalized(direction ?? bearing)
        pitch = region.overview ? 0 : min(60, max(0, tilt ?? pitch))
        camera = .init(center: point, zoom: self.zoom, revision: UUID(), bearing: bearing, pitch: pitch,
                       intent: instruments.intent, tracking: short)
    }

    private func finishMapLoad(_ ok: Bool) {
        if !ok, let original = verifiedFallback {
            cancelLookup()
            // Retry the verified style once. Keep the opened pack, panel, camera
            // and selection. Late events from the discarded map fail the URL guard.
            verifiedFallback = nil
            loading = true
            if let lastCenter { focus(lastCenter, zoom: zoom, live: true) }
            style = original
            return
        }
        loading = false
        failed = !ok
        if !ok { suspendExplorer() }
        else if explorer.mode == .centered || explorer.mode == .heading {
            updateExplorer(AtlasLocationReading(mode: .idle, stamp: nil, heading: nil), readingNow)
        }
    }

    private var cartography: Data? { ridePicker == nil ? AtlasStyleRecipe.data : nil }

    private func load() async {
        let key = styleKey
        guard resolvedKey != key || failed || style == nil else { return }
        let revision = offline.revision(region.id)
        let preserve = ridePicker == nil && renderedRevision == revision && style != nil && !failed && !loading
        if ridePicker == nil { cancelLookup() }
        // Keep an already loaded map and its lease during an appearance
        // change. A removed pack or a failed renderer must never be reused.
        if !preserve {
            renderer = UUID()
            if ridePicker == nil { instruments.reset() }
            failed = false
            loading = true
            style = nil
            verifiedFallback = nil
            mounted = nil
            installedPlanner = nil
        }
        do {
            // The compact address index has the same releases and outlives
            // optional maps. A deletion cannot invalidate a pending search.
            if index == nil {
                let next = try await catalog.openIndex(region)
                try Task.checkCancellation()
                index = next
            }
            try Task.checkCancellation()
            let selected = try await offline.open(catalog, region: region)
            try Task.checkCancellation()
            let source = try await selected.renderStyle(region, language: language, dark: dark, driving: driving)
            try Task.checkCancellation()
            guard key == styleKey else { return }
            var url = source
            if let recipe = cartography {
                url = (try? await NavigatorCartography.shared.prepare(source, recipe: recipe, dark: dark,
                                                                      driving: driving, overview: region.overview)) ?? source
            }
            try Task.checkCancellation()
            guard key == styleKey else { return }
            // Sample only an interrupted manual pan. A programmatic camera
            // command still owns its end point even midway through a flight.
            let manualPose = preserve && camera?.intent != instruments.intent
                ? mapViewport.capture(in: region) : nil
            if ridePicker == nil {
                cancelLookup()
                instruments.reset()
            }
            renderer = UUID()
            renderedRevision = revision
            renderedDark = dark
            renderedLanguage = language
            loading = true
            failed = false
            verifiedFallback = url == source ? nil : source
            let requested = initialCenter.flatMap { point -> GeoPoint? in
                guard region.contains(point), !region.overview,
                      ridePicker?.scope.release.contains(point) != false else { return nil }
                return point
            }
            let center = manualPose?.center ?? lastCenter ?? requested ?? ridePicker?.scope.release.center ?? region.anchor
            let level = first && lastCenter == nil ? (region.overview ? 5.1 : 15.4) : zoom
            focus(center, zoom: manualPose?.zoom ?? level, direction: manualPose?.bearing, tilt: manualPose?.pitch, live: true)
            resolvedKey = key
            if let pack = selected.pack, !region.overview {
                if installedPlanner == nil || mounted?.pack?.directory != pack.directory {
                    let routing = catalog.root.deletingLastPathComponent().appendingPathComponent("SpectorRouting")
                    installedPlanner = AtlasRouting(directory: routing, pack: pack)
                }
            } else { installedPlanner = nil }
            mounted = selected.pack == nil ? nil : selected
            style = url
            if first {
                switch arrival {
                case .place(let result) where result.regionID == region.id: inspect(result.place)
                case .favorite(let item): restore(item)
                case .position(let fix):
                    arrival = nil
                    explorer.restore(fix)
                    if let fix = currentFix {
                        focus(GeoPoint(fix.coordinate), zoom: region.overview ? 10 : 16.5)
                    }
                case nil where !journey.empty:
                    if journey.start != nil && journey.end != nil { fitJourney() }
                    else if let stop = journey.start ?? journey.end { focus(stop.point, zoom: 15) }
                case nil where initialTool != .search && !region.overview: openSearch(tool: initialTool)
                default: break
                }
            }
            first = false
        } catch {
            guard !Task.isCancelled, key == styleKey else { return }
            renderer = UUID()
            style = nil
            verifiedFallback = nil
            mounted = nil
            installedPlanner = nil
            failed = true
            loading = false
            suspendExplorer()
        }
    }
    private func endSearch() {
        searching = false
        resumeSearch = nil
        searchCamera = nil
        discoveryStart = nil
        searchStart = AtlasAddressQuery()
    }

    private func openSearch(from place: AtlasPlace? = nil, tool: AtlasSearchTool = .search,
                            initial: AtlasDiscoveryQuery? = nil, resume: AtlasSearchPage? = nil,
                            restoring target: SpectorMapCamera? = nil) {
        guard !searching else { return }
        takeCamera()
        locatingFor = nil
        section = nil
        cancelLookup()
        cancelRefresh()
        searchID = UUID()
        // Freeze one reference for ranking, displayed distances and a return
        // from the card. A finishing camera animation must not move the origin.
        if let target { restoreCamera(target) }
        searchCamera = snapshot()
        resumeSearch = resume
        searchTool = resume?.nearby != nil ? .nearby : tool
        discoveryStart = resume?.nearby?.input ?? initial
        if let address = resume?.address {
            searchStart = address.query
        } else if let place, place.isArea {
            searchStart = AtlasAddressQuery(scope: .streets, area: place, language: language)
        } else if let place, place.kind == "road" {
            searchStart = AtlasAddressQuery(scope: .houses, street: place, language: language)
        } else {
            searchStart = AtlasAddressQuery(scope: place == nil ? .all : .areas, language: language)
        }
        beforeSearch = activeHeight
        withAnimation(SpectorMotion.panel(reduceMotion: reduceMotion)) {
            placeHeight = .large
            searching = true
        }
    }

    private func handle(_ hit: AtlasHit) {
        section = nil
        showingPosition = false
        locatingFor = nil
        if ridePicker == nil, let place = selection?.place {
            let sameID = !place.id.isEmpty && hit.id == place.id
            let samePoint = place.id.isEmpty && hit.kind == place.kind && hit.point == place.point
            if sameID || samePoint { revealSelection(); return }
        }
        rememberDiscoveryCamera()
        let fallback = copy("atlas." + hit.kind)
        inspect(hit.candidate(fallback: fallback), fromMap: true, localizedTitle: hit.title, height: hit.height,
                symbolHint: hit.symbolHint)
    }

    private func selectDoor(_ selected: AtlasDoor?) {
        guard let selection, let point = selection.target(selected) else { return }
        showingPosition = false
        interruptFocus()
        if door != selected { RideFeedback.changed() }
        door = selected
        if collapsed { expanded = false }
        focus(point, zoom: selected == nil ? siteZoom(selection) : 18.8)
    }

    private func siteZoom(_ selection: AtlasSelection) -> Double {
        if region.overview { return 9 }
        if selection.place.isCity { return 12 }
        if selection.place.isArea { return 14 }
        if selection.place.kind == "road" { return 16 }
        guard !selection.doors.isEmpty else { return 18 }
        // Fit every doorway around the site's own point without recentering
        // onto the centroid of an airport or a mall's entrances.
        let center = selection.place.point
        let radius = selection.doors.reduce(1.0) { r, d in
            max(r, 111195 * hypot(d.point.latitude - center.latitude,
                                 (d.point.longitude - center.longitude) * cos(center.latitude * .pi / 180)))
        }
        let usable = max(54, min(Double(mapSize.width) * 0.40, Double(sceneHeight) * 0.13))
        let metresPerPixel = 78271.51696 * cos(center.latitude * .pi / 180)
        return max(13, min(18.8, log2(metresPerPixel * usable / radius)))
    }

    private func goBack() {
        cancelLookup()
        guard let previous = history.back() else {
            // Back returns to the surface that opened the card. Close always
            // leaves the reader. A map result does not implicitly reopen typing.
            if let page = backToSearch {
                let target = backToCamera
                clear()
                openSearch(resume: page, restoring: target)
            } else if discovery != nil {
                let height = beforePlace
                closePlace()
                if height == .large { expanded = true }
            }
            return
        }
        selectionSymbol = previous.symbolHint
        selection = previous.selection.translated(language)
        door = previous.door
        reading = previous.reading
        expanded = reading.expanded
        focus(previous.center, zoom: previous.zoom, direction: previous.bearing, tilt: previous.pitch)
    }

    private func clear() {
        takeCamera()
        showingPosition = false
        cancelLookup()
        selection = nil
        selectionSymbol = nil
        door = nil
        expanded = false
        history.reset()
        reading = .init()
        backToSearch = nil
        backToCamera = nil
    }

    private func inspect(_ candidate: AtlasPlace, fromMap: Bool = false, localizedTitle: String? = nil,
                         height: Double? = nil, returningTo origin: AtlasCardHistory.Reading? = nil,
                         results: AtlasSearchPage? = nil, sourcePage: UUID? = nil, symbolHint: String? = nil) {
        guard let index else { return }
        takeCamera()
        locatingFor = nil
        cancelLookup()
        if fromMap && ridePicker == nil {
            // One selection pulse on the accepted tap, never again on database completion.
            RideFeedback.changed()
            cancelRefresh()
        }
        let previous = origin.flatMap { bookmark in
            selection.map {
                AtlasCardHistory.Frame(selection: $0, door: door, center: lastCenter ?? $0.place.point,
                                       zoom: zoom, symbolHint: selectionSymbol, reading: bookmark,
                                       bearing: bearing, pitch: pitch)
            }
        }
        let requestedLanguage = language
        let request = UUID()
        pendingPlace = request
        lookup = Task { @MainActor in
            defer { finishLookup(request) }
            do {
                let result = try await index.inspect(candidate, localizedTitle: localizedTitle,
                                                     language: requestedLanguage, height: height)
                try Task.checkCancellation()
                guard pendingPlace == request else { return }
                if let sourcePage, discovery?.id != sourcePage { return }
                if let results {
                    guard searching else { return }
                    backToSearch = results
                    backToCamera = searchCamera
                    let samePage = results.id == discovery?.id ||
                        (results.nearby != nil && results.nearby?.input == discovery?.nearby?.input)
                    if samePage {
                        discovery = results
                        discoveryCamera = searchCamera ?? discoveryCamera
                    } else {
                        resetDiscovery()
                        if results.nearby != nil {
                            discovery = results
                            discoveryCamera = resultCamera(results)
                        }
                    }
                    beforePlace = Self.middle
                } else if previous == nil {
                    backToSearch = nil
                    backToCamera = nil
                    if searching { resetDiscovery() }
                    if selection == nil { beforePlace = searching ? beforeSearch : placeHeight }
                    if let sourcePage, let set = discovery, set.id == sourcePage {
                        discovery = set.selecting(candidate.id)
                    }
                }
                showingPosition = false
                if searching { endSearch() }
                if let previous { history.remember(previous) } else { history.reset() }
                door = nil
                reading = .init()
                expanded = previous?.reading.expanded ?? false
                selectionSymbol = symbolHint
                selection = requestedLanguage == language ? result : result.translated(language)
                if fromMap && ridePicker != nil { RideFeedback.changed() }
                let level = siteZoom(result)
                let tapLevel = result.doors.isEmpty ? zoom : max(zoom, level)
                focus(result.place.point, zoom: fromMap ? tapLevel : level)
            } catch { if !Task.isCancelled { lookupFailed = true } }
        }
    }
}

@MainActor
private extension AtlasScene {
    @ViewBuilder var searchContent: some View {
        if let index {
            let directory = AtlasDirectory(catalog: catalog, region: region, index: index,
                allowRegionChange: ridePicker == nil && journey.empty,
                includeSaudiTowns: ridePicker == nil && region.id.hasPrefix("sa-") && !journey.empty)
            let current = selection.map { (door?.point ?? $0.place.point, $0.place.title) }
            let session = searchID
            let center = resumeSearch?.address == nil ? searchCamera?.center : resumeSearch?.origin
            AtlasSearchSheet(directory: directory, center: center ?? region.anchor, start: searchStart,
                tool: searchTool, nearby: discoveryStart, selected: current, resume: resumeSearch, onEdit: {
                    if searching && session == searchID { cancelLookup() }
                }, onSelect: { result, page in
                    guard searching, session == searchID else { return }
                    if result.regionID == region.id {
                        inspect(result.place, results: page)
                    } else if directory.allowRegionChange || (directory.includeSaudiTowns && result.regionID == "sa-national") {
                        clear()
                        change(result.regionID, .place(result))
                    }
                }, onFavorite: { item in
                    guard searching, session == searchID else { return }
                    guard let target = catalog.regions.first(where: { $0.id == item.regionID }),
                          item.isCurrent(in: target), target == region || directory.allowRegionChange else {
                        closeSearch()
                        saved.problem = "favorites.stale"
                        return
                    }
                    if target == region { restore(item) }
                    else { clear(); change(target.id, .favorite(item)) }
                }, onMap: { page in
                    guard searching, session == searchID, page.canMap(in: region) else { return }
                    endSearch()
                    resetDiscovery()
                    clear()
                    showDiscovery(page)
                }, onNearby: { result, place in
                    guard searching, session == searchID, region.contains(result.input.center),
                          region.contains(place.point), result.rows.contains(where: { $0.id == place.id }) else { return }
                    inspect(place, results: AtlasSearchPage(nearby: result).selecting(place.id))
                }, onClose: {
                    if searching && session == searchID { closeSearch() }
                })
                .environmentObject(saved)
        }
    }

    func restore(_ item: AtlasFavorite) {
        guard let index, item.isCurrent(in: region) else { saved.problem = "favorites.stale"; return }
        takeCamera()
        showingPosition = false
        cancelLookup()
        let request = UUID()
        pendingPlace = request
        lookup = Task { @MainActor in
            defer { finishLookup(request) }
            do {
                let restored = try await index.resolveFavorite(item, language: language, pinTitle: copy("atlas.pin"))
                try Task.checkCancellation()
                if searching { resetDiscovery() }
                if selection == nil { beforePlace = searching ? beforeSearch : placeHeight }
                if searching { endSearch() }
                backToSearch = nil
                backToCamera = nil
                history.reset()
                reading = .init()
                expanded = false
                selectionSymbol = nil
                selection = restored.selection.translated(language)
                door = restored.door
                focus(restored.door?.point ?? restored.selection.place.point,
                      zoom: restored.door == nil ? siteZoom(restored.selection) : 18.8)
            } catch {
                if !Task.isCancelled {
                    if searching { closeSearch() }
                    saved.problem = "favorites.stale"
                }
            }
        }
    }

    func openNearby(around place: AtlasSelection) {
        let anchor = door?.point ?? place.place.point
        let query = AtlasDiscoveryQuery(center: anchor, anchor: .place(place.place.title), language: language)
        openSearch(tool: .nearby, initial: query)
    }

    func rememberDiscoveryCamera() {
        guard discovery != nil, selection == nil, lastCenter != nil else { return }
        discoveryCamera = snapshot()
    }

    func cancelRefresh() {
        guard refreshing || refreshTask != nil else { return }
        refreshTask?.cancel()
        refreshTask = nil
        refreshID = nil
        pendingCategory = nil
        refreshing = false
    }

    func resetDiscovery() {
        cancelRefresh()
        discovery = nil
        discoveryStart = nil
        discoveryCamera = nil
        mapEngine = nil
        group = nil
    }

    func resultCamera(_ page: AtlasSearchPage) -> SpectorMapCamera? {
        let width = Double(max(200, mapSize.width))
        let height = Double(max(96, mapSize.height * 0.56 - 62))
        guard let frame = page.viewport(width: width, height: height) else { return nil }
        let level = min(region.overview ? 10.0 : 20.0, max(Double(region.minzoom), frame.zoom))
        return SpectorMapCamera(center: frame.center, zoom: level, revision: UUID(), bearing: 0, pitch: 0)
    }

    func showDiscovery(_ page: AtlasSearchPage) {
        group = nil
        discovery = page
        if let frame = resultCamera(page) {
            discoveryCamera = frame
            restoreCamera(frame)
        }
    }

    func updateDiscovery(_ query: AtlasDiscoveryQuery, pageID: UUID) {
        guard let index, !searching, selection == nil, discovery?.id == pageID else { return }
        cancelLookup()
        cancelRefresh()
        takeCamera()
        group = nil
        let engine = mapEngine ?? AtlasDiscoverySearch(index: index)
        mapEngine = engine
        let request = UUID()
        refreshID = request
        pendingCategory = query.category
        refreshing = true
        refreshTask = Task { @MainActor in
            defer {
                if refreshID == request {
                    refreshing = false
                    pendingCategory = nil
                    refreshTask = nil
                    refreshID = nil
                }
            }
            do {
                let result = try await engine.search(query)
                try Task.checkCancellation()
                guard request == refreshID, discovery?.id == pageID, !searching, selection == nil else { return }
                showDiscovery(AtlasSearchPage(nearby: result))
                if collapsed { expanded = false }
            } catch {
                if !Task.isCancelled && request == refreshID { lookupFailed = true }
            }
        }
    }

    func handleDiscovery(_ tap: AtlasDiscoveryMarker.Tap) {
        guard let discovery, selection == nil, !searching, !refreshing else { return }
        switch tap {
        case .open(let number):
            guard let row = discovery.markerRow(number) else { return }
            rememberDiscoveryCamera()
            inspect(row.place, fromMap: true, sourcePage: discovery.id)
        case .choose(let numbers):
            cancelLookup()
            group = AtlasMarkerGroup(pageID: discovery.id, numbers: numbers)
        case .miss: break
        }
    }

    @ViewBuilder func groupContent(_ item: AtlasMarkerGroup) -> some View {
        if let page = discovery, page.id == item.pageID {
            NavigationStack {
                List {
                    ForEach(item.numbers, id: \.self) { number in
                        if let row = page.markerRow(number) {
                            Button {
                                guard discovery?.id == item.pageID, group?.id == item.id else { return }
                                group = nil
                                handleDiscovery(.open(number))
                            } label: {
                                AtlasDiscoveryLabel(row: row, number: number, language: language)
                            }.buttonStyle(SpectorPressStyle())
                                .accessibilityIdentifier("atlas.group." + row.id)
                        }
                    }
                }
                .listStyle(.plain)
                .navigationTitle(copy("near.choose")).navigationBarTitleDisplayMode(.inline)
                .toolbar { ToolbarItem(placement: .cancellationAction) { Button(copy("common.close")) { group = nil } } }
            }
            .presentationDetents([.medium, .large])
            .presentationCornerRadius(SpectorDesign.Radius.sheet)
            .presentationBackground(Color.spectorSurface)
        }
    }

    @ViewBuilder var searchHere: some View {
        if let page = discovery, let query = page.nearby?.input, selection == nil, !showingPosition, let point = lastCenter,
           !loading, !failed, point.atlasDistance(to: query.center) > query.movedThreshold {
            Button {
                updateDiscovery(query.recentered(point), pageID: page.id)
            } label: {
                HStack(spacing: 7) {
                    if refreshing { ProgressView().controlSize(.small) }
                    else { Image(systemName: "scope") }
                    Text(verbatim: copy("near.here")).multilineTextAlignment(.center)
                }
                .font(.subheadline.weight(.semibold)).padding(.horizontal, 16).padding(.vertical, 8)
                .frame(minHeight: 44).background(Color.spectorSurface, in: Capsule())
            }.disabled(refreshing).accessibilityIdentifier("atlas.near.here").padding(.top, 8)
        }
    }

    private func discoveryPanel(_ result: AtlasSearchPage, compact: Bool) -> some View {
        VStack(spacing: 0) {
            nearbyBar(result).layoutPriority(1)
            VStack(spacing: 0) {
                if let query = result.nearby?.input {
                    AtlasKindStrip(category: pendingCategory ?? query.category, prefix: "atlas.map.category.") { kind in
                        guard result.id == discovery?.id else { return }
                        if kind == query.category { cancelRefresh(); return }
                        var next = query
                        next.category = kind
                        updateDiscovery(next, pageID: result.id)
                    }
                }
                mapRows(result).id(result.id)
            }
            .frame(maxHeight: compact ? 0 : .infinity)
            .clipped()
            .allowsHitTesting(!compact)
            .accessibilityHidden(compact)
        }
    }

    private func mapRows(_ result: AtlasSearchPage) -> some View {
        ScrollViewReader { reader in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 0) {
                    if let nearby = result.nearby, nearby.clipped {
                        Label(copy("near.edge"), systemImage: "info.circle")
                            .font(.footnote).foregroundStyle(.secondary).padding(.vertical, 6)
                    }
                    if result.rows.isEmpty, let input = result.nearby?.input {
                        if let next = AtlasDiscoveryQuery.radii.first(where: { $0 > input.radius }) {
                            Button {
                                var wider = input
                                wider.radius = next
                                updateDiscovery(wider, pageID: result.id)
                            } label: {
                                Text(verbatim: copy("near.wider") + " · " +
                                     (next / 1000).formatted(.number.locale(locale)) + " " + copy("booking.km"))
                                    .font(.subheadline.weight(.semibold))
                                    .frame(maxWidth: .infinity, minHeight: 48)
                                    .background(Color.spectorField, in: Capsule())
                            }.buttonStyle(SpectorPressStyle()).accessibilityIdentifier("atlas.map.widen")
                        } else {
                            Text(verbatim: copy("near.tryOther")).font(.subheadline).foregroundStyle(.secondary)
                        }
                    }
                    // Avoid rebuilding an enumerated array of several thousand
                    // rows on every camera update. A page never reorders in place.
                    ForEach(result.rows.indices, id: \.self) { index in
                        let row = result.rows[index]
                        VStack(spacing: 0) {
                            Button {
                                guard discovery?.id == result.id, !refreshing, !searching, selection == nil else { return }
                                rememberDiscoveryCamera()
                                inspect(row.place, sourcePage: result.id)
                            } label: {
                                AtlasDiscoveryLabel(row: row, number: index + 1, language: language)
                            }
                            .buttonStyle(SpectorPressStyle())
                            .accessibilityIdentifier("atlas.map.result." + row.id)
                            if index + 1 < result.rows.count { Divider().padding(.leading, 46) }
                        }.id(index)
                    }
                }
                .padding(.horizontal, 16).padding(.bottom, 16)
                .disabled(refreshing)
                .opacity(refreshing ? 0.46 : 1)
                .accessibilityHidden(refreshing)
            }
            .scrollBounceBehavior(.basedOnSize)
            .accessibilityIdentifier("atlas.map.results")
            .onAppear {
                if let target = result.selectedID, let index = result.rows.firstIndex(where: { $0.id == target }) {
                    reader.scrollTo(index, anchor: .center)
                }
            }
        }
    }

    private func nearbyBar(_ result: AtlasSearchPage) -> some View {
        let query = result.address?.query
        let nearby = result.nearby?.input
        let text = [query?.lockedStreet, query?.text, query?.number, nearby?.text]
            .compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: " ")
        let category = nearby.map { copy($0.category.key) } ?? copy("addressBook." + (query?.scope.rawValue ?? "all"))
        let count = min(result.rows.count, AtlasDiscoveryResult.markerLimit).formatted(.number.locale(locale))
        let total = result.rows.count.formatted(.number.locale(locale))
        let label = result.rows.isEmpty ? copy("near.empty") :
            copy("near.onMap") + " " + count + " · " + copy("near.total") + " " + total
        return HStack(spacing: 10) {
            Button {
                guard discovery?.id == result.id else { return }
                openSearch(resume: result)
            } label: {
                HStack(spacing: 8) {
                    Group {
                        if refreshing { ProgressView().controlSize(.small) }
                        else { Image(systemName: "magnifyingglass").foregroundStyle(.secondary) }
                    }.frame(width: 20)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(verbatim: text.isEmpty ? category : text).font(.headline).lineLimit(1)
                        Text(verbatim: label).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                    }.frame(maxWidth: .infinity, alignment: .leading)
                }
                .padding(.horizontal, 14).frame(minHeight: 48)
                .background(Color.spectorField, in: Capsule()).contentShape(Capsule())
            }.accessibilityIdentifier("atlas.near.list")
            Button {
                guard discovery?.id == result.id else { return }
                cancelLookup()
                resetDiscovery()
                fitJourney()
            } label: {
                Image(systemName: "xmark").font(.system(size: 17, weight: .semibold))
                    .frame(width: 48, height: 48).background(Color.spectorField, in: Circle())
            }.accessibilityLabel(copy("common.close")).accessibilityIdentifier("atlas.near.close")
        }
        .dynamicTypeSize(...DynamicTypeSize.xLarge)
        .buttonStyle(SpectorPressStyle())
        .padding(.horizontal, 16).padding(.vertical, 7)
        .background(Color.spectorSurface)
    }
}


@MainActor
private struct AtlasCompassControl: View {
    @ObservedObject var instruments: AtlasCameraInstruments
    let reset: () -> Void
    @Environment(\.locale) private var locale
    @Environment(\.accessibilityReduceMotion) private var reduced
    private func copy(_ key: String) -> String { SpectorCopy.text(key, locale: locale) }

    var body: some View {
        let angle = instruments.angle
        let visible = abs(AtlasViewportMath.delta(from: 0, to: angle)) > 1.5
        let names = copy("atlas.camera.directions").components(separatedBy: "|")
        let index = Int((angle / 45).rounded()) % 8
        Button(action: reset) {
            ZStack {
                Circle().fill(Color.spectorSurface)
                ZStack {
                    ForEach(0..<16, id: \.self) { tick in
                        Capsule().fill(Color.primary.opacity(tick.isMultiple(of: 4) ? 0.62 : 0.23))
                            .frame(width: 1.5, height: tick.isMultiple(of: 4) ? 5 : 3)
                            .offset(y: -18.5).rotationEffect(.degrees(Double(tick) * 22.5))
                    }
                    Image(systemName: "triangle.fill")
                        .font(.system(size: 8)).foregroundStyle(.red).offset(y: -18.5)
                }
                .rotationEffect(.degrees(-angle))
                // The renderer supplies an angle for each frame. Inherit only
                // the outer opacity animation, never interpolate 359° to 0°.
                .transaction { $0.animation = nil }
                Text(verbatim: names.indices.contains(index) ? names[index] : "N")
                    .font(.system(size: 15, weight: .bold)).lineLimit(1).minimumScaleFactor(0.65)
                    .frame(width: 26)
            }
            .frame(width: 48, height: 48)
            .contentShape(Circle())
            .environment(\.layoutDirection, .leftToRight)
        }
        .accessibilityLabel(copy("atlas.camera.north"))
        .accessibilityValue(Text(verbatim: String(Int(angle.rounded()) % 360) + "°"))
        .accessibilityIdentifier("atlas.compass")
        .opacity(visible ? 1 : 0).allowsHitTesting(visible).accessibilityHidden(!visible)
        .animation(reduced ? nil : .easeOut(duration: 0.17), value: visible)
    }
}

@MainActor
private struct AtlasRuler: View {
    @ObservedObject var instruments: AtlasCameraInstruments
    @Environment(\.locale) private var locale
    @Environment(\.accessibilityReduceMotion) private var reduced

    private func label(_ scale: AtlasViewportMath.Scale, _ index: Int) -> String {
        let km = scale.step >= 1000
        let value = (index * scale.step / (km ? 1000 : 1)).formatted(.number.locale(locale))
        let unit = SpectorCopy.text(km ? "booking.km" : "atlas.metres", locale: locale)
        return index == scale.segments ? value + " " + unit : value
    }

    var body: some View {
        ZStack {
            if let scale = instruments.ruler {
                let width = CGFloat(scale.width)
                let step = width / CGFloat(scale.segments)
                VStack(spacing: 3) {
                    ZStack(alignment: .leading) {
                        ForEach(0...scale.segments, id: \.self) { i in
                            if scale.segments == i || i == 0 || step > 35 {
                                Text(verbatim: label(scale, i))
                                    .font(.system(size: 10, weight: .semibold)).monospacedDigit()
                                    .lineLimit(1).fixedSize()
                                    .position(x: CGFloat(i) * step, y: 6)
                            }
                        }
                    }.frame(width: width, height: 12)
                    HStack(spacing: 0) {
                        ForEach(0..<scale.segments, id: \.self) { i in
                            Rectangle().fill(i.isMultiple(of: 2) ? Color.primary : Color.spectorSurface)
                        }
                    }
                    .frame(width: width, height: 5).clipShape(Capsule())
                    .overlay(Capsule().strokeBorder(Color.primary, lineWidth: 0.8))
                }
                .padding(.horizontal, 25).padding(.vertical, 5)
                .background(Color.spectorSurface.opacity(0.94), in: Capsule())
                .environment(\.layoutDirection, .leftToRight)
                .transition(.opacity)
            }
        }
        .animation(reduced ? nil : .easeOut(duration: instruments.ruler == nil ? 0.28 : 0.1),
                   value: instruments.ruler != nil)
        .allowsHitTesting(false).accessibilityHidden(true)
    }
}

@MainActor
private struct AtlasPositionPanel: View {
    let fix: CLLocation
    let compact: Bool
    let overview: Bool
    let expand: () -> Void
    let close: () -> Void
    let mark: () -> Void
    let nearby: () -> Void
    let copyPoint: () -> Bool
    @Environment(\.locale) private var locale
    @State private var copied = false
    private func copy(_ key: String) -> String { SpectorCopy.text(key, locale: locale) }

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 8) {
                Button(action: expand) {
                    HStack(spacing: 10) {
                        Image(systemName: "location.circle.fill").foregroundStyle(Color.blue).font(.title)
                        Text(verbatim: copy("atlas.camera.position")).font(compact ? .body.bold() : .title3.bold())
                            .lineLimit(compact ? 1 : 2).multilineTextAlignment(.leading)
                    }.frame(maxWidth: .infinity, minHeight: 48, alignment: .leading).contentShape(Rectangle())
                }
                .accessibilityIdentifier("atlas.position.expand")
                Button(action: close) {
                    Image(systemName: "xmark").font(.body.weight(.semibold))
                        .frame(width: 44, height: 44).background(Color.spectorField, in: Circle())
                }
                .accessibilityLabel(copy("common.close")).accessibilityIdentifier("atlas.position.close")
            }
            if !compact {
                ScrollView {
                    VStack(alignment: .leading, spacing: 14) {
                        let time = fix.timestamp.formatted(.dateTime.hour().minute().second().locale(locale))
                        Text(verbatim: time + " · ±" + Int(fix.horizontalAccuracy.rounded(.up)).formatted(.number.locale(locale))
                             + " " + copy("atlas.metres")).font(.subheadline).foregroundStyle(.secondary)
                        Button {
                            if copyPoint() { copied = true }
                        } label: {
                            HStack(spacing: 10) {
                                VStack(alignment: .leading, spacing: 6) {
                                    Text(verbatim: copy("atlas.camera.coordinates")).font(.footnote).foregroundStyle(.secondary)
                                    Text(verbatim: AtlasCardText.coordinates(GeoPoint(fix.coordinate)))
                                        .font(.body.monospacedDigit()).environment(\.layoutDirection, .leftToRight)
                                }
                                Spacer(minLength: 0)
                                Image(systemName: copied ? "checkmark" : "doc.on.doc")
                            }.padding(16).background(Color.spectorField, in: SpectorDesign.card(22))
                        }
                        .accessibilityHint(copy("atlas.contact.copy")).accessibilityIdentifier("atlas.position.copy")
                        if !overview {
                            Button(action: nearby) {
                                Label(copy("near.aroundPlace"), systemImage: "magnifyingglass")
                                    .frame(maxWidth: .infinity, minHeight: 48).contentShape(Rectangle())
                            }.accessibilityIdentifier("atlas.position.nearby")
                            Button(action: mark) {
                                Label(copy("atlas.camera.mark"), systemImage: "mappin")
                                    .frame(maxWidth: .infinity, minHeight: 50)
                                    .foregroundStyle(Color.spectorSurface).background(Color.primary, in: Capsule())
                            }.accessibilityIdentifier("atlas.position.mark")
                        }
                    }.padding(.top, 6).padding(.bottom, 18)
                }.scrollBounceBehavior(.basedOnSize)
            }
        }
        .padding(.horizontal, 16).buttonStyle(SpectorPressStyle())
        .task(id: copied) {
            guard copied else { return }
            do { try await Task.sleep(for: .seconds(1.5)) } catch { return }
            copied = false
        }
    }
}

/// Owned by the map browser. Only start() begins a new session. The caller
/// detaches on manual exploration, clears on background/disappearance and
/// revalidates on activation (including after the system permission sheet).
/// A detached or transferred dot is a timestamped observation, never a stop.
@MainActor
private final class AtlasExplorerLocation: NSObject, ObservableObject, CLLocationManagerDelegate {
    enum Mode: Equatable { case idle, locating, centered, heading }

    @Published private(set) var mode: Mode = .idle
    @Published private(set) var fix: CLLocation?
    @Published private(set) var heading: Double?
    @Published var errorKey: String?

    private var manager = CLLocationManager()
    private var updating = false
    private var sawPoorFix = false
    private var timeout: Task<Void, Never>?
    private var expiry: Task<Void, Never>?
    private var compassExpiry: Task<Void, Never>?
    private var compassStamp: Date?
    private var lastTurn: Date?

    override init() {
        super.init()
        manager.delegate = self
    }

    private var authorized: Bool {
        manager.authorizationStatus == .authorizedWhenInUse || manager.authorizationStatus == .authorizedAlways
    }

    var precise: Bool { authorized && manager.accuracyAuthorization == .fullAccuracy }

    private static func valid(_ value: CLLocation, now: Date) -> Bool {
        LocationProvider.isFresh(value, at: now) && value.horizontalAccuracy <= 50
    }

    var canUseHeading: Bool {
        guard updating, precise, let fix, heading != nil, let compassStamp else { return false }
        let now = Date()
        return Self.valid(fix, now: now) && (0...4).contains(now.timeIntervalSince(compassStamp))
    }

    func start() {
        guard UIApplication.shared.applicationState == .active, mode != .locating else { return }
        detach()
        // Core Location callbacks queued for an earlier session are identified
        // by the sender, even after a very quick pan and a second button press.
        manager.delegate = nil
        manager = CLLocationManager()
        manager.desiredAccuracy = kCLLocationAccuracyNearestTenMeters
        manager.distanceFilter = kCLDistanceFilterNone
        mode = .locating
        manager.delegate = self
        if manager.authorizationStatus == .notDetermined {
            manager.requestWhenInUseAuthorization()
        } else {
            revalidate()
        }
    }

    func followHeading() {
        guard mode == .centered, UIApplication.shared.applicationState == .active, canUseHeading else { return }
        mode = .heading
    }

    func detach() {
        timeout?.cancel()
        timeout = nil
        if updating {
            updating = false
            manager.stopUpdatingHeading()
            manager.stopUpdatingLocation()
        }
        sawPoorFix = false
        if mode != .idle { mode = .idle }
        loseCompass()
        if errorKey != nil { errorKey = nil }
        if let fix, !precise || !Self.valid(fix, now: Date()) { removeFix() }
    }

    func clear() {
        detach()
        removeFix()
    }

    func restore(_ value: CLLocation) {
        clear()
        guard UIApplication.shared.applicationState != .background, precise, Self.valid(value, now: Date()) else { return }
        display(value)
    }

    func revalidate() {
        let state = UIApplication.shared.applicationState
        if state == .background { clear(); return }
        if manager.authorizationStatus == .notDetermined, mode == .locating, !updating { return }
        guard precise else {
            if mode != .idle { fail(authorized ? "road.poorFix" : "location.denied") }
            else { removeFix() }
            return
        }
        if let fix, !Self.valid(fix, now: Date()) { expireFix() }
        // Granting permission after a revocation never restarts a cancelled
        // request. Only an explicit, still outstanding intent can move the map.
        guard state == .active, mode == .locating, !updating else { return }
        updating = true
        manager.startUpdatingLocation()
        if let fix, Date().timeIntervalSince(fix.timestamp) <= 8 {
            center()
            return
        }
        timeout = Task { [weak self] in
            do { try await Task.sleep(for: .seconds(25)) } catch { return }
            guard let self, !Task.isCancelled, self.mode == .locating else { return }
            self.fail(self.sawPoorFix ? "road.poorFix" : "location.unavailable")
        }
    }

    private func center() {
        guard mode == .locating else { return }
        timeout?.cancel()
        timeout = nil
        mode = .centered
        if CLLocationManager.headingAvailable() {
            updateOrientation()
            manager.headingFilter = kCLHeadingFilterNone
            manager.startUpdatingHeading()
        }
    }

    private func fail(_ key: String) {
        clear()
        errorKey = key
    }

    private func removeFix() {
        expiry?.cancel()
        expiry = nil
        if fix != nil { fix = nil }
    }

    private func expireFix() {
        if mode == .centered || mode == .heading { fail("location.unavailable") }
        else { removeFix() }
    }

    private func display(_ value: CLLocation) {
        expiry?.cancel()
        fix = value
        let remaining = value.timestamp.addingTimeInterval(LocationProvider.maximumFixAge).timeIntervalSinceNow
        expiry = Task { [weak self, weak value] in
            do { try await Task.sleep(for: .seconds(max(0, remaining))) } catch { return }
            guard let self, !Task.isCancelled, let value, self.fix === value else { return }
            self.expireFix()
        }
    }

    func locationManagerDidChangeAuthorization(_ manager: CLLocationManager) {
        guard self.manager === manager else { return }
        revalidate()
    }

    func locationManager(_ manager: CLLocationManager, didUpdateLocations values: [CLLocation]) {
        guard self.manager === manager, updating, UIApplication.shared.applicationState == .active else { return }
        guard precise else { revalidate(); return }
        let now = Date()
        guard let next = values.last(where: { Self.valid($0, now: now) }) else {
            if values.contains(where: { LocationProvider.isFresh($0, at: now) }) { sawPoorFix = true }
            return
        }
        if let fix {
            let interval = next.timestamp.timeIntervalSince(fix.timestamp)
            guard interval >= 0 else { return }
            if mode != .locating && !AtlasViewportMath.acceptsMovement(seconds: interval,
                distance: next.distance(from: fix), previous: fix.horizontalAccuracy, next: next.horizontalAccuracy) {
                return
            }
        }
        display(next)
        center()
    }

    func locationManager(_ manager: CLLocationManager, didFailWithError error: Error) {
        guard self.manager === manager, updating else { return }
        switch (error as? CLError)?.code {
        case .locationUnknown: return // The pending deadline or last fix still applies.
        case .headingFailure: loseCompass()
        case .denied: fail("location.denied")
        default: fail("location.unavailable")
        }
    }

    @discardableResult private func updateOrientation() -> Bool {
        let window = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first {
            $0.activationState == .foregroundActive && $0.windows.contains(where: { $0.isKeyWindow })
        }
        let orientation: CLDeviceOrientation
        switch window?.interfaceOrientation {
        case .landscapeLeft: orientation = .landscapeRight
        case .landscapeRight: orientation = .landscapeLeft
        case .portraitUpsideDown: orientation = .portraitUpsideDown
        default: orientation = .portrait
        }
        guard manager.headingOrientation != orientation else { return false }
        manager.headingOrientation = orientation
        return true
    }

    private func loseCompass() {
        compassExpiry?.cancel()
        compassExpiry = nil
        compassStamp = nil
        lastTurn = nil
        if heading != nil { heading = nil }
        if mode == .heading { mode = .centered }
    }

    private func checkCompassLifetime() {
        guard compassExpiry == nil else { return }
        compassExpiry = Task { [weak self] in
            while !Task.isCancelled, let stamp = self?.compassStamp {
                let wait = stamp.addingTimeInterval(4).timeIntervalSinceNow
                guard wait > 0, wait <= 4 else { self?.loseCompass(); return }
                do { try await Task.sleep(for: .seconds(wait)) } catch { return }
            }
        }
    }

    func locationManager(_ manager: CLLocationManager, didUpdateHeading value: CLHeading) {
        guard self.manager === manager, updating, mode == .centered || mode == .heading,
              UIApplication.shared.applicationState == .active else { return }
        guard precise else { revalidate(); return }
        let now = Date()
        guard let fix, Self.valid(fix, now: now) else { expireFix(); return }
        guard (0...3).contains(now.timeIntervalSince(value.timestamp)),
              compassStamp.map({ value.timestamp > $0 }) ?? true else { return }
        // A magnetic bearing is not interchangeable with map north.
        guard let angle = AtlasViewportMath.smoothedHeading(previous: heading, measured: value.trueHeading,
                                                             accuracy: value.headingAccuracy) else {
            loseCompass()
            return
        }
        compassStamp = value.timestamp
        checkCompassLifetime()
        let interval = mode == .heading ? 0.12 : 0.3
        if let lastTurn, now.timeIntervalSince(lastTurn) < interval { return }
        lastTurn = now
        if updateOrientation() {
            // The current sample was measured against the previous screen edge.
            if heading != nil { heading = nil }
            return
        }
        if heading != angle { heading = angle }
    }
}

private struct AtlasLocationReading: Equatable {
    let mode: AtlasExplorerLocation.Mode
    let stamp: Date?
    let heading: Double?
}

// MARK: - Navigator cartography
@MainActor
enum AtlasStyleRecipe {
    static let data: Data? = {
        #if DEBUG
        let args = ProcessInfo.processInfo.arguments
        guard !args.contains("-spectorBaseMap"), !args.contains("-spectorOriginalCartography") else { return nil }
        #endif
        return NSDataAsset(name: "SpectorNavigatorMap", bundle: .main)?.data
    }()

    static func drivingStyle(_ source: URL, dark: Bool) async -> URL {
        guard let recipe = data else { return source }
        return (try? await NavigatorCartography.shared.prepare(source, recipe: recipe, dark: dark,
                                                               driving: true, overview: false)) ?? source
    }
}

// This worker reads only an already resolved local style. Its inputs may come
// from a bundled, installed, or staged pack. No template or pack is modified.
private actor NavigatorCartography {
    static let shared = NavigatorCartography()
    private typealias Object = [String: Any]

    // A URL alone cannot identify a signed pack after removal/reinstall.
    // Match the resolved bytes and all presentation inputs. Never retain a
    // parsed JSON tree or a memory mapping to a mutable template.
    private struct Key: Equatable {
        let source: URL
        let dark, driving, overview: Bool
        let recipe, input: Data
    }
    private struct Entry {
        let key: Key
        let output: Data
        var cost: Int { key.input.count + key.recipe.count + output.count }
    }
    private var recent: [Entry] = []
    private let budget = 4 * 1_024 * 1_024

    func purge() { recent.removeAll() }

    private func remember(_ entry: Entry) {
        guard entry.cost <= budget else { return }
        while recent.count >= 4 || recent.reduce(entry.cost, { $0 + $1.cost }) > budget {
            recent.removeFirst()
        }
        recent.append(entry)
    }

    private func install(_ output: Data, beside source: URL) throws -> URL {
        let folder = source.deletingLastPathComponent().appendingPathComponent("navigator-03", isDirectory: true)
        let url = folder.appendingPathComponent(source.lastPathComponent)
        try Task.checkCancellation()
        if (try? Data(contentsOf: url, options: .mappedIfSafe)) != output {
            try Task.checkCancellation()
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            try output.write(to: url, options: .atomic)
        }
        return url
    }

    // The same color and size declarations cover all label languages.
    // Resolve each declaration once, then reuse it on every matching deck.
    private struct Rule {
        let kind: String
        let paint: Object
        let layout: Object
    }

    private func rules(from sheet: Object, dark: Bool, driving: Bool, overview: Bool) throws -> [String: [Rule]] {
        guard sheet["version"] as? Int == 1,
              let palette = sheet["palette"] as? [String: [String]],
              let entries = sheet["rules"] as? [Object] else { throw AtlasFailure.style }

        func resolve(_ value: Any) throws -> Any {
            if let key = value as? String, key.hasPrefix("$") {
                guard let pair = palette[String(key.dropFirst())], pair.count == 2 else { throw AtlasFailure.style }
                return pair[dark ? 1 : 0]
            }
            if let array = value as? [Any] { return try array.map(resolve) }
            return value
        }

        var table: [String: [Rule]] = [:]
        for entry in entries {
            guard let ids = entry["ids"] as? [String], let kind = entry["type"] as? String else {
                throw AtlasFailure.style
            }
            if let mode = entry["mode"] as? String {
                switch mode {
                case "drive": if !driving { continue }
                case "city": if overview { continue }
                default: throw AtlasFailure.style
                }
            }
            let paint = try (entry["paint"] as? Object ?? [:]).mapValues(resolve)
            let layout = try (entry["layout"] as? Object ?? [:]).mapValues(resolve)
            let rule = Rule(kind: kind, paint: paint, layout: layout)
            for id in ids { table[id, default: []].append(rule) }
        }
        return table
    }

    // Bridges and tunnels are interleaved by signed level, e.g. road-major-z-2.
    // Do not merge the layers themselves or change their filters / tap order.
    private func family(_ id: String) -> String {
        guard let suffix = id.range(of: "-z", options: .backwards),
              Int(id[suffix.upperBound...]) != nil else { return id }
        return String(id[..<suffix.lowerBound])
    }

    func prepare(_ source: URL, recipe: Data, dark: Bool, driving: Bool, overview: Bool) throws -> URL {
        try Task.checkCancellation()
        guard source.isFileURL, source.pathExtension == "json" else { throw AtlasFailure.style }
        let attributes = try source.resourceValues(forKeys: [.fileSizeKey])
        guard let size = attributes.fileSize, size < 4_194_304 else { throw AtlasFailure.style }
        let input = try Data(contentsOf: source)
        guard input.count < 4_194_304 else { throw AtlasFailure.style }
        try Task.checkCancellation()
        let key = Key(source: source, dark: dark, driving: driving, overview: overview, recipe: recipe, input: input)
        if let index = recent.firstIndex(where: { $0.key == key }) {
            let hit = recent.remove(at: index)
            recent.append(hit)
            return try install(hit.output, beside: source)
        }
        guard var style = try JSONSerialization.jsonObject(with: input) as? Object,
              style["version"] as? Int == 8, style["sources"] is Object,
              var layers = style["layers"] as? [Object], !layers.isEmpty else { throw AtlasFailure.style }
        guard let sheet = try JSONSerialization.jsonObject(with: recipe) as? Object,
              let pairedLabel = sheet["pairedLabel"] as? [Any] else { throw AtlasFailure.style }
        let table = try rules(from: sheet, dark: dark, driving: driving, overview: overview)
        var matched = Set<String>()
        var seen = Set<String>()
        for index in layers.indices {
            guard let id = layers[index]["id"] as? String, seen.insert(id).inserted else { throw AtlasFailure.style }
            let name = family(id)
            guard let patches = table[name] else { continue }
            var layer = layers[index]
            for rule in patches {
                guard layer["type"] as? String == rule.kind else { throw AtlasFailure.style }
                if !rule.paint.isEmpty {
                    let original = layer["paint"] as? Object ?? [:]
                    layer["paint"] = original.merging(rule.paint) { _, new in new }
                }
                if !rule.layout.isEmpty {
                    let original = layer["layout"] as? Object ?? [:]
                    layer["layout"] = original.merging(rule.layout) { _, new in new }
                }
            }
            // Keep the original field priority and full feature attributes. Only
            // compact an unambiguous Latin / Arabic pair on the map itself.
            if layer["source-layer"] as? String == "overture_places",
               var layout = layer["layout"] as? Object, let field = layout["text-field"] as? [Any],
               field.first as? String == "coalesce", field.count > 1,
               let preferred = field[1] as? [String],
               preferred == ["get", "name_en"] || preferred == ["get", "name_ar"] {
                let title: [Any] = ["to-string", field]
                let expression: [Any] = ["let", "title", title, "arabic", preferred.last == "name_ar", pairedLabel]
                layout["text-field"] = expression
                layer["layout"] = layout
            }
            layers[index] = layer
            matched.insert(name)
        }
        let required = overview ? ["background", "major", "highway-labels"]
                                : ["background", "buildings", "road-major", "road-minor", "road-labels"]
        guard required.allSatisfy({ matched.contains($0) }) else { throw AtlasFailure.style }
        style["layers"] = layers
        try Task.checkCancellation()
        let output = try JSONSerialization.data(withJSONObject: style, options: [.sortedKeys])
        let url = try install(output, beside: source)
        remember(Entry(key: key, output: output))
        return url
    }
}
