import SwiftUI
import CoreLocation

private enum AtlasArrival {
    case place(AtlasAddressResult)
    case favorite(AtlasFavorite)
    case position(GeoPoint, Date)
}

private struct AtlasMarkerGroup: Identifiable {
    let id = UUID()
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

    private var trafficRegion: String? {
        guard ridePicker == nil, journey.route?.source != .testMotorcar, let catalog else { return nil }
        return journey.roadRegion(in: catalog)?.id
    }

    private func copy(_ key: String) -> String { SpectorCopy.text(key, locale: locale) }

    var body: some View {
        Group {
            if let catalog, let region = catalog.regions.first(where: { $0.id == current }) {
                AtlasScene(journey: $journey, traffic: traffic, catalog: catalog, region: region, launch: launch,
                           ridePicker: ridePicker, onTaxi: ridePicker == nil ? onTaxi : nil,
                           arrival: arrival, initialTool: initialTool, initialCenter: initialCenter,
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
    let onTaxi: ((AtlasTaxiIntent) -> Void)?
    let arrival: AtlasArrival?
    let initialTool: AtlasSearchTool
    let initialCenter: GeoPoint?
    let change: (String, AtlasArrival?) -> Void
    @EnvironmentObject private var saved: AtlasSavedModel
    let done: () -> Void
    @Environment(\.locale) private var locale
    @EnvironmentObject private var preferences: AppPreferences
    @State private var labelLanguage: String?
    @State private var resolvedKey: String?
    @State private var camera: SpectorMapCamera?
    @State private var lastCenter: GeoPoint?
    @State private var zoom = 15.4
    @State private var style: URL?
    @State private var index: AtlasIndex?
    @State private var loading = true
    @State private var failed = false
    @State private var retry = UUID()
    @State private var searching = false
    @State private var searchTool = AtlasSearchTool.search
    @State private var discoveryStart: AtlasDiscoveryQuery?
    @State private var discovery: AtlasDiscoveryResult?
    @State private var group: AtlasMarkerGroup?
    @State private var refreshing = false
    @State private var refreshTask: Task<Void, Never>?
    @State private var discoveryCamera: SpectorMapCamera?
    @State private var searchStart = AtlasAddressQuery()
    @State private var about = false
    @State private var handoff: MapHandoff?
    @State private var centerOnly = false
    @State private var position: GeoPoint?
    @State private var outside: GeoPoint?
    @State private var positionDate: Date?

    private var externalTarget: MapHandoff {
        .target(selected: door?.point ?? selection?.place.point, from: journey.start?.point,
                to: journey.end?.point, center: lastCenter ?? region.anchor, zoom: zoom)
    }
    @State private var selection: AtlasSelection?
    @State private var door: AtlasDoor?
    @State private var history = AtlasCardHistory()
    @State private var expanded = false
    @State private var chooseDoor = false
    @State private var sceneHeight: CGFloat = 660
    @State private var lookup: Task<Void, Never>?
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
    @State private var driveRequest: UUID?
    private var offline: AtlasOfflineModel { .shared }
    private var sourceKey: String {
        if mounted?.installed(region) == true { return "offline.source" }
        return catalog.preview ? "map.source.preview" : "map.source.bundled"
    }
    @State private var drive: AtlasDriveLaunch?
    @State private var confirmDrive = false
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
            markers.append(.init(point: selected.place.point, title: selected.place.title, kind: kind))
        }
        if let position, routeLocation.authorized {
            markers.append(.init(point: position, title: copy("location.title"), kind: .location))
        }
        return markers
    }

    @ViewBuilder private var details: some View {
        if let selection, let index {
            AtlasCardView(selection: selection, door: door, index: index, region: region,
                          discover: { openNearby(around: selection) }, expanded: $expanded,
                          canGoBack: history.canGoBack || discovery != nil, onBack: goBack, onDoor: selectDoor,
                          onPlace: { inspect($0, nested: true) }, onBrowse: { openSearch(from: $0) },
                          overview: region.overview, regionName: copy("atlas." + region.id),
                          onReport: { reporting = true }, onClose: {
                clear()
                if let discoveryCamera, discovery != nil {
                    focus(discoveryCamera.center, zoom: discoveryCamera.zoom)
                } else { fitJourney() }
            })
            .frame(height: min(max(176, sceneHeight * (expanded ? 0.65 : 0.405)), max(176, sceneHeight - 225)))
            if let stop = AtlasStop(selection, door: door, region: region) {
                AtlasStopActions(stop: stop, picker: ridePicker) { side in
                    resetDiscovery()
                    clear()
                    commit(side, stop)
                }.disabled(loading || failed)
            }
        } else if let discovery {
            nearbyBar(discovery)
        } else if ridePicker == nil {
            AtlasJourneyPanel(journey: journey, withdrawn: traffic.withdrawn, blocked: traffic.snapshot?.closures.isEmpty == false, overview: region.overview, locating: locatingFor != nil,
                locate: locate, details: { roadDetails = true }, drive: { confirmDrive = true }, taxi: onTaxi,
                canSearch: index != nil,
                search: { openSearch() },
                nearby: { openSearch(tool: .nearby) }, favorites: { openSearch(tool: .favorites) },
                prefer: { priority in
                    guard journey.priority != priority else { return }
                    clear()
                    section = nil
                    if journey.alternative == nil { journey.retryComparison() }
                    else { journey.prefer(priority) }
                }, swap: { clear(); journey.reverse() },
                clear: { clear(); journey = AtlasJourney() },
                fit: { section = nil; fitJourney() }, retry: { journey.refresh() })
        } else {
            Text(verbatim: copy(ridePicker?.pickup == true ? "journey.pickStart" : "journey.pickEnd"))
                .font(.footnote).foregroundStyle(.secondary).padding(12)
        }
    }

    private func fitJourney() {
        guard selection == nil, discovery == nil, let frame = journey.frame(width: Double(mapSize.width),
            height: Double(mapSize.height), includePinsOnly: journey.problem != nil) else { return }
        let scale = min(region.overview ? 10 : 20, max(Double(region.minzoom), frame.zoom))
        if let lastCenter, lastCenter.represents(frame.center), abs(zoom - scale) < 0.0001 { return }
        focus(frame.center, zoom: scale)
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
        let preserveCamera = id == retainedCamera
        let priority = journey.priority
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
                if !preserveCamera { fitJourney() }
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
            if !preserveCamera, !Task.isCancelled, journey.revision == id, journey.alternative != nil,
               before == lastCenter, abs(beforeZoom - zoom) < 0.01 { fitJourney() }
        } catch {
            if !Task.isCancelled, journey.revision == id {
                traffic.validateClock()
                journey.finish(.failure(error), for: id)
                repaintTraffic()
                if !preserveCamera { fitJourney() }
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

    private func startDrive(_ request: UUID) async {
        // A Saudi overview can still have a route entirely inside Riyadh.
        // Mount the actual road region, independently of the visible atlas.
        guard let graph = journey.roadRegion(in: catalog), drive == nil else { return }
        let selection = journey.revision
        let version = offline.revision(graph.id)
        let chosen: AtlasCatalog
        do {
            chosen = try await offline.open(catalog, region: graph)
            try Task.checkCancellation()
        } catch { return }
        guard request == driveRequest, selection == journey.revision, version == offline.revision(graph.id) else { return }
        traffic.validateClock()
        guard !traffic.withdrawn, !journey.refreshingTimes, ridePicker == nil, graph == journey.roadRegion(in: catalog),
              let bundledPlanner, let start = journey.start, let stop = journey.end, journey.route?.source == .localCar,
              journey.route?.graph == graph.graph_sha256 else { return }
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

    private func centerOnMe() {
        guard !routeLocation.isRequesting, ridePicker == nil else { return }
        centerOnly = true
        outside = nil
        positionDate = nil
        position = nil
        fixError = nil
        locatingFor = journey.revision
        routeLocation.request()
    }

    private func locate() {
        guard !routeLocation.isRequesting, ridePicker == nil, journey.end != nil else { return }
        centerOnly = false
        outside = nil
        locatingFor = journey.revision
        fixError = nil
        routeLocation.request()
    }

    private func receive(_ fix: CLLocation?) {
        guard let fix, locatingFor == journey.revision, ridePicker == nil else { return }
        locatingFor = nil
        let point = GeoPoint(fix.coordinate)
        guard region.contains(point) else {
            if centerOnly, routeLocation.authorized, LocationProvider.isFresh(fix, at: Date()),
               fix.horizontalAccuracy <= 50, point.isValid {
                if journey.empty, selection == nil, discovery == nil,
                   let other = catalog.regions.first(where: { $0.contains(point) && !$0.overview })
                    ?? catalog.regions.first(where: { $0.contains(point) }) {
                    change(other.id, .position(point, fix.timestamp))
                    return
                }
                outside = point
            }
            fixError = "road.outsideFix"
            return
        }
        guard routeLocation.authorized, let stop = AtlasStop(fix: point, accuracy: fix.horizontalAccuracy,
              timestamp: fix.timestamp, now: Date(), region: region, title: copy("near.fix")) else {
            fixError = "road.poorFix"; return
        }
        if centerOnly {
            centerOnly = false
            positionDate = fix.timestamp
            position = point
            focus(point, zoom: region.overview ? 10 : 16)
        } else {
            commit(.start, stop)
        }
    }

    private func showSection(_ item: AtlasRoadSection) {
        guard let route = journey.route, let frame = AtlasJourney.viewport(paths: [item.path(in: route)],
              width: Double(mapSize.width), height: Double(mapSize.height)) else { return }
        section = (item, journey.revision, journey.priority)
        focus(frame.center, zoom: max(Double(region.minzoom), frame.zoom))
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
                Button { section = nil; fitJourney() } label: {
                    Image(systemName: "xmark.circle.fill").frame(width: 44, height: 44)
                }.accessibilityLabel(copy("journey.fit")).accessibilityIdentifier("road.part.close")
            }
            .buttonStyle(.plain).padding(.leading, 14).padding(.vertical, 3)
            .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
            .padding(.horizontal, 12).padding(.top, 6)
        }
    }

    private var roadSheet: some View {
        AtlasRoadDetails(journey: journey, traffic: traffic, planner: bundledPlanner, catalog: catalog, language: language, selectRoad: showSection, country: catalog.regions.first(where: { $0.overview }),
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

    var body: some View {
        VStack(spacing: 0) {
            header
            if catalog.preview {
                Text(verbatim: copy(sourceKey)).font(.caption.bold())
                    .accessibilityIdentifier("atlas.mapSource")
                    .frame(maxWidth: .infinity).padding(.vertical, 4).background(.orange.opacity(0.18))
            }
            mapCanvas
                .overlay(alignment: .top) { searchHere; roadFocusBar }
                .background {
                    GeometryReader { proxy in
                        Color.clear.onChange(of: proxy.size, initial: true) { _, size in
                            let resized = abs(mapSize.width - size.width) > 1
                            mapSize = size
                            guard resized || retainedCamera != journey.revision else { return }
                            if let highlighted { showSection(highlighted) } else { fitJourney() }
                        }
                    }
                }
            details
        }
        .background {
            GeometryReader { geometry in
                Color.clear.onChange(of: geometry.size.height, initial: true) { _, height in sceneHeight = height }
            }
        }
        .onChange(of: language) { _, value in
            section = nil
            selection = selection?.translated(value)
            if let discovery {
                var query = discovery.input
                query.language = value
                updateDiscovery(query, refit: false)
            }
        }
        .overlay(alignment: .top) {
            if !searching { AtlasFavoriteNotice(regionID: ridePicker == nil ? nil : region.id) }
        }
        .mapHandoff($handoff)
        .task(id: positionDate) {
            guard position != nil, let stamp = positionDate else { return }
            let remaining = stamp.addingTimeInterval(LocationProvider.maximumFixAge).timeIntervalSinceNow
            try? await Task.sleep(for: .seconds(max(0, remaining)))
            if !Task.isCancelled { position = nil }
        }
        .task(id: journey.revision) { await calculate() }
        .onChange(of: journey.revision) { _, _ in locatingFor = nil; repaintTraffic() }
        .onChange(of: journey.priority) { _, _ in repaintTraffic() }
        .onChange(of: traffic.revision) { _, _ in reconcileTraffic() }
        .onAppear {
            traffic.validateClock()
            if journey.route?.source == .localCar,
               traffic.withdrawn || traffic.snapshot != nil || journey.route?.trafficExpires != nil {
                reconcileTraffic()
            } else { repaintTraffic() }
        }
        .onReceive(routeLocation.$location, perform: receive)
        .onReceive(routeLocation.$errorKey) { error in
            guard let error, locatingFor == journey.revision else { return }
            locatingFor = nil
            fixError = error
        }
        .alert(copy("near.gps"), isPresented: Binding(get: { fixError != nil }, set: { if !$0 { fixError = nil } })) {
            if let outside {
                Button(copy("handoff.open")) { handoff = .pin(outside) }
            }
            Button(copy("common.ok"), role: .cancel) { fixError = nil }
        } message: {
            if let fixError { Text(verbatim: copy(fixError)) }
        }
        .alert(copy("guide.confirm"), isPresented: $confirmDrive) {
            Button(copy("guide.start")) { driveRequest = UUID() }.accessibilityIdentifier("drive.start")
            Button(copy("common.back"), role: .cancel) {}
        } message: { Text(verbatim: copy("guide.notice")) }
        .task(id: driveRequest) {
            guard let driveRequest else { return }
            await startDrive(driveRequest)
            if self.driveRequest == driveRequest { self.driveRequest = nil }
        }
        .fullScreenCover(item: $drive, onDismiss: {
            if let drivingRegion { offline.endGuidance(drivingRegion) }
            drivingRegion = nil
        }) { input in
            AtlasGuideView(launch: input)
        }
        .sheet(isPresented: $roadDetails) { roadSheet }
        .sheet(isPresented: $managingMaps) {
            AtlasOfflineView(model: offline, selected: region.id)
        }
        .background(Color.spectorSurface)
        .task(id: styleKey) { await load() }
        .onDisappear { locatingFor = nil; lookup?.cancel(); refreshTask?.cancel(); refreshing = false }
        .fullScreenCover(isPresented: $previewing) {
            if let style { NavigationPreview(region: region, style: style) }
        }
        .fullScreenCover(isPresented: $capturing) {
            FieldCaptureView(region: region, style: style)
        }
        .sheet(isPresented: $searching) { searchContent }
        .sheet(item: $group) { item in groupContent(item) }
        .sheet(isPresented: $chooseDoor) {
            if let selection {
                AtlasEntranceList(selection: selection, door: door, onDoor: selectDoor)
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
        .sheet(isPresented: $about) {
            AtlasCoverageView(catalog: mounted ?? catalog, region: region, center: lastCenter ?? region.anchor,
                              zoom: zoom, language: language, driving: driving, dark: dark,
                              sourceKey: sourceKey, failed: failed)
        }
        .alert(copy("address.searchUnavailable"), isPresented: $lookupFailed) {
            Button(copy("common.ok")) {}
        }
    }

    private var header: some View {
        HStack(spacing: 3) {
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
            Spacer(minLength: 0)
            if ridePicker == nil {
                Button(action: centerOnMe) {
                    Group {
                        if routeLocation.isRequesting && centerOnly { ProgressView() }
                        else { Image(systemName: "location") }
                    }.frame(width: 44, height: 44)
                }
                .disabled(routeLocation.isRequesting || failed || loading)
                .accessibilityLabel(copy("location.title")).accessibilityIdentifier("atlas.locate")
            }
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
            Button { openSearch() } label: { Image(systemName: "magnifyingglass").frame(width: 44, height: 44) }
                .disabled(index == nil).accessibilityLabel(copy("atlas.search")).accessibilityIdentifier("atlas.search")
            Menu {
                appearance.choices(overview: region.overview)
                Section { MapHandoffButton(target: externalTarget, pending: $handoff) }
                Menu {
                    ForEach(region.locales, id: \.self) { code in
                        Button { labelLanguage = code } label: {
                            Label(copy("atlas.lang." + code), systemImage: code == language ? "checkmark" : "globe")
                        }
                    }
                } label: { Label(copy("atlas.lang." + language), systemImage: "globe") }
                if launch {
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
            if !launch {
                Button(action: done) {
                    Image(systemName: "xmark.circle.fill").symbolRenderingMode(.hierarchical).frame(width: 44, height: 44)
                }
                    .accessibilityLabel(copy("common.close")).accessibilityIdentifier("atlas.close")
            }
        }
        .buttonStyle(.plain).font(.title3)
        .padding(.horizontal, 12).frame(minHeight: 48)
    }

    @ViewBuilder private var mapCanvas: some View {
        ZStack(alignment: .bottomLeading) {
            Color.spectorSurface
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
            } else if let style, let camera {
                let attempt = retry
                SpectorNativeMap(styleURL: style, packLease: mounted?.pack, camera: camera, markers: marker,
                                 route: journey.route?.path ?? [], traffic: paint, alternative: journey.alternative?.path ?? [],
                                 onAlternative: {
                    guard attempt == retry, self.style == style, !failed, !loading,
                          !journey.refreshingTimes, journey.alternative != nil, selection == nil, discovery == nil else { return }
                    section = nil
                    let other = journey.priority.other
                    journey.prefer(other)
                }, focusSection: highlighted, onViewport: { point, scale in
                    guard attempt == retry, self.style == style, !failed else { return }
                    if region.contains(point) { lastCenter = point; zoom = scale }
                }, atlasRegion: region, atlasLanguage: language, onAtlasTap: { tap in
                    guard attempt == retry, self.style == style, !failed, !loading else { return }
                    handle(tap)
                }, entranceBadges: selection?.badges(selected: door) ?? [], onEntranceTap: { result in
                    guard attempt == retry, self.style == style, !failed, !loading else { return }
                    switch result {
                    case .select(let item): selectDoor(item)
                    case .choose: chooseDoor = true
                    case .miss: break
                    }
                }, discoveryMarkers: selection == nil ? (discovery?.markers ?? []) : [], onDiscoveryTap: { result in
                    guard attempt == retry, self.style == style, !failed, !loading, !refreshing else { return }
                    handleDiscovery(result)
                }, routeDark: dark, onStatus: { ok in
                    guard attempt == retry, self.style == style, !failed else { return }
                    loading = false
                    failed = !ok
                })
                    .id(style.absoluteString + attempt.uuidString)
                    .task {
                        do { try await Task.sleep(for: .seconds(25)) } catch { return }
                        guard !Task.isCancelled, loading, attempt == retry, self.style == style else { return }
                        loading = false
                        failed = true
                    }
                Button { about = true } label: {
                    Text(verbatim: region.overview ? "© OpenStreetMap" : "© OpenStreetMap · Overture")
                        .font(.caption2).padding(.horizontal, 8).padding(.vertical, 5)
                        .background(.regularMaterial, in: Capsule())
                }.buttonStyle(.plain).padding(.leading, 10).padding(.bottom, 8)
                .accessibilityIdentifier("atlas.attribution")
                .accessibilityValue(Text(verbatim: renderedState))
                if loading { ProgressView().padding().frame(maxWidth: .infinity, maxHeight: .infinity).allowsHitTesting(false) }
            } else {
                VStack(spacing: 12) {
                    ProgressView()
                    if region.id == "uz-tashkent", first, !catalog.preview {
                        Text(verbatim: copy("atlas.unpack")).font(.subheadline).foregroundStyle(.secondary)
                    }
                }.frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }.frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private var renderedState: String {
        #if DEBUG
        if ProcessInfo.processInfo.arguments.contains("-isolatedUnpairedUITest"),
           !loading, !failed, resolvedKey == styleKey, let style, let lastCenter {
            let view = String(format: "%.5f,%.5f,%.2f", locale: Locale(identifier: "en_US_POSIX"),
                              lastCenter.longitude, lastCenter.latitude, zoom)
            return [region.id, style.lastPathComponent, view, String(journey.route?.path.count ?? 0)].joined(separator: "|")
        }
        #endif
        return copy(sourceKey)
    }

    private func focus(_ point: GeoPoint, zoom: Double) {
        lastCenter = point
        self.zoom = region.overview ? min(zoom, 10) : min(zoom, 20)
        camera = .init(center: point, zoom: self.zoom, revision: UUID())
    }
    private func load() async {
        let key = styleKey
        guard resolvedKey != key || failed || style == nil else { return }
        failed = false; loading = true; style = nil
        mounted = nil
        installedPlanner = nil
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
            let url = try await selected.renderStyle(region, language: language, dark: dark, driving: driving)
            try Task.checkCancellation()
            guard key == styleKey else { return }
            let requested = initialCenter.flatMap { point -> GeoPoint? in
                guard region.contains(point), !region.overview,
                      ridePicker?.scope.release.contains(point) != false else { return nil }
                return point
            }
            let center = lastCenter ?? requested ?? ridePicker?.scope.release.center ?? region.anchor
            focus(center, zoom: first && lastCenter == nil ? (region.overview ? 5.1 : 15.4) : zoom)
            resolvedKey = key
            if let pack = selected.pack {
                mounted = selected
                if !region.overview {
                    let routing = catalog.root.deletingLastPathComponent().appendingPathComponent("SpectorRouting")
                    installedPlanner = AtlasRouting(directory: routing, pack: pack)
                }
            }
            style = url
            if first {
                switch arrival {
                case .place(let result) where result.regionID == region.id: inspect(result.place)
                case .favorite(let item): restore(item)
                case .position(let point, let date):
                    if region.contains(point), routeLocation.authorized,
                       (0...LocationProvider.maximumFixAge).contains(Date().timeIntervalSince(date)) {
                        positionDate = date
                        position = point
                        focus(point, zoom: region.overview ? 10 : 16)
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
            if !Task.isCancelled && key == styleKey { failed = true; loading = false }
        }
    }
    private func openSearch(from place: AtlasPlace? = nil, tool: AtlasSearchTool = .search,
                            initial: AtlasDiscoveryQuery? = nil) {
        locatingFor = nil
        section = nil
        lookup?.cancel()
        refreshTask?.cancel()
        refreshing = false
        searchTool = tool
        discoveryStart = initial
        if let place, place.isArea {
            searchStart = AtlasAddressQuery(scope: .streets, area: place, language: language)
        } else if let place, place.kind == "road" {
            searchStart = AtlasAddressQuery(scope: .houses, street: place, language: language)
        } else {
            searchStart = AtlasAddressQuery(scope: place == nil ? .all : .areas, language: language)
        }
        searching = true
    }

    private func handle(_ hit: AtlasHit) {
        section = nil
        locatingFor = nil
        rememberDiscoveryCamera()
        let fallback = copy("atlas." + hit.kind)
        inspect(hit.candidate(fallback: fallback), fromMap: true, localizedTitle: hit.title, height: hit.height)
    }

    private func selectDoor(_ selected: AtlasDoor?) {
        guard let selection, let point = selection.target(selected) else { return }
        lookup?.cancel()
        door = selected
        expanded = false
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
        lookup?.cancel()
        guard let previous = history.back() else {
            if let discovery {
                clear()
                if let discoveryCamera { focus(discoveryCamera.center, zoom: discoveryCamera.zoom) }
                openSearch(tool: .nearby, initial: discovery.input)
            }
            return
        }
        selection = previous.selection.translated(language)
        door = previous.door
        expanded = false
        focus(previous.center, zoom: previous.zoom)
    }

    private func clear() {
        lookup?.cancel()
        selection = nil
        door = nil
        expanded = false
        history.reset()
    }

    private func inspect(_ candidate: AtlasPlace, fromMap: Bool = false, localizedTitle: String? = nil,
                         height: Double? = nil, nested: Bool = false) {
        guard let index else { return }
        lookup?.cancel()
        let previous = nested ? selection.map {
            AtlasCardHistory.Frame(selection: $0, door: door, center: lastCenter ?? $0.place.point, zoom: zoom)
        } : nil
        let requestedLanguage = language
        lookup = Task { @MainActor in
            do {
                let result = try await index.inspect(candidate, localizedTitle: localizedTitle,
                                                     language: requestedLanguage, height: height)
                try Task.checkCancellation()
                if let previous { history.remember(previous) } else { history.reset() }
                door = nil
                expanded = false
                selection = requestedLanguage == language ? result : result.translated(language)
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
            AtlasSearchSheet(directory: directory, center: lastCenter ?? region.anchor, start: searchStart,
                tool: searchTool, nearby: discoveryStart, selected: current, onSelect: { result in
                    searching = false
                    resetDiscovery()
                    if result.regionID == region.id { inspect(result.place) }
                    else if directory.allowRegionChange || (directory.includeSaudiTowns && result.regionID == "sa-national") {
                        clear()
                        change(result.regionID, .place(result))
                    }
                }, onFavorite: { item in
                    searching = false
                    guard let target = catalog.regions.first(where: { $0.id == item.regionID }),
                          item.isCurrent(in: target), target == region || directory.allowRegionChange else {
                        saved.problem = "favorites.stale"
                        return
                    }
                    resetDiscovery()
                    if target == region { restore(item) }
                    else { clear(); change(target.id, .favorite(item)) }
                }, onMap: { result in
                    guard region.contains(result.input.center) else { return }
                    searching = false
                    resetDiscovery()
                    clear()
                    showDiscovery(result)
                }, onNearby: { result, place in
                    guard region.contains(result.input.center), region.contains(place.point) else { return }
                    searching = false
                    resetDiscovery()
                    clear()
                    discovery = result
                    discoveryCamera = SpectorMapCamera(center: result.input.center,
                        zoom: result.zoom(width: Double(mapSize.width), height: Double(max(160, sceneHeight - 170))),
                        revision: UUID())
                    inspect(place)
                })
                .environmentObject(saved)
        }
    }

    func restore(_ item: AtlasFavorite) {
        guard let index, item.isCurrent(in: region) else { saved.problem = "favorites.stale"; return }
        lookup?.cancel()
        lookup = Task { @MainActor in
            do {
                let restored = try await index.resolveFavorite(item, language: language, pinTitle: copy("atlas.pin"))
                try Task.checkCancellation()
                history.reset()
                expanded = false
                selection = restored.selection.translated(language)
                door = restored.door
                focus(restored.door?.point ?? restored.selection.place.point,
                      zoom: restored.door == nil ? siteZoom(restored.selection) : 18.8)
            } catch {
                if !Task.isCancelled { saved.problem = "favorites.stale" }
            }
        }
    }

    func openNearby(around place: AtlasSelection) {
        let anchor = door?.point ?? place.place.point
        let query = AtlasDiscoveryQuery(center: anchor, anchor: .place(place.place.title), language: language)
        openSearch(tool: .nearby, initial: query)
    }

    func rememberDiscoveryCamera() {
        guard discovery != nil, selection == nil, let lastCenter else { return }
        discoveryCamera = SpectorMapCamera(center: lastCenter, zoom: zoom, revision: UUID())
    }

    func resetDiscovery() {
        refreshTask?.cancel()
        refreshing = false
        discovery = nil
        discoveryStart = nil
        discoveryCamera = nil
        group = nil
    }

    func showDiscovery(_ response: AtlasDiscoveryResult) {
        discovery = response
        let width = Double(max(200, mapSize.width))
        let height = Double(max(160, sceneHeight - 170))
        let level = response.zoom(width: width, height: height)
        focus(response.input.center, zoom: level)
        discoveryCamera = camera
    }

    func updateDiscovery(_ query: AtlasDiscoveryQuery, refit: Bool) {
        guard let index else { return }
        refreshTask?.cancel()
        refreshing = true
        refreshTask = Task { @MainActor in
            do {
                let result = try await AtlasDiscoverySearch(index: index).search(query)
                try Task.checkCancellation()
                if refit { showDiscovery(result) } else { discovery = result }
            } catch {
                if !Task.isCancelled { lookupFailed = true }
            }
            if !Task.isCancelled { refreshing = false }
        }
    }

    func handleDiscovery(_ tap: AtlasDiscoveryMarker.Tap) {
        guard let discovery, selection == nil else { return }
        switch tap {
        case .open(let number):
            guard let marker = discovery.markers.first(where: { $0.number == number }) else { return }
            rememberDiscoveryCamera()
            inspect(marker.place)
        case .choose(let numbers):
            group = AtlasMarkerGroup(numbers: numbers)
        case .miss: break
        }
    }

    @ViewBuilder func groupContent(_ item: AtlasMarkerGroup) -> some View {
        if let discovery {
            NavigationStack {
                List {
                    ForEach(item.numbers, id: \.self) { number in
                        if discovery.rows.indices.contains(number - 1) {
                            Button {
                                group = nil
                                handleDiscovery(.open(number))
                            } label: {
                                AtlasDiscoveryLabel(row: discovery.rows[number - 1], number: number)
                            }.buttonStyle(.plain)
                        }
                    }
                }
                .navigationTitle(copy("near.choose")).navigationBarTitleDisplayMode(.inline)
                .toolbar { ToolbarItem(placement: .cancellationAction) { Button(copy("common.close")) { group = nil } } }
            }
            .presentationDetents([.medium, .large])
        }
    }

    @ViewBuilder var searchHere: some View {
        if let result = discovery, selection == nil, let point = lastCenter,
           !loading, !failed, point.atlasDistance(to: result.input.center) > result.input.movedThreshold {
            Button {
                updateDiscovery(result.input.recentered(point), refit: true)
            } label: {
                Label(copy("near.here"), systemImage: "scope")
                    .font(.subheadline.weight(.semibold)).padding(.horizontal, 16)
                    .frame(minHeight: 44).background(.regularMaterial, in: Capsule())
            }.disabled(refreshing).accessibilityIdentifier("atlas.near.here").padding(.top, 8)
        }
    }

    func nearbyBar(_ result: AtlasDiscoveryResult) -> some View {
        let query = result.input
        let title = query.text.isEmpty ? copy(query.category.key) : query.text
        let count = result.markers.count.formatted(.number.locale(locale))
        let total = result.rows.count.formatted(.number.locale(locale))
        let label = result.rows.isEmpty ? copy("near.empty") :
            copy("near.onMap") + " " + count + " · " + copy("near.total") + " " + total
        return VStack(spacing: 0) {
            HStack(spacing: 12) {
                Button { openSearch(tool: .nearby, initial: query) } label: {
                    HStack(spacing: 12) {
                        Image(systemName: "list.bullet").foregroundStyle(.tint)
                        VStack(alignment: .leading, spacing: 3) {
                            Text(verbatim: title).font(.headline).lineLimit(1)
                            Text(verbatim: label).font(.footnote).foregroundStyle(.secondary)
                        }
                    }
                    .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading).contentShape(Rectangle())
                }.buttonStyle(.plain).accessibilityIdentifier("atlas.near.list")
                if refreshing { ProgressView() }
                Button { resetDiscovery(); fitJourney() } label: {
                    Image(systemName: "xmark.circle.fill").font(.title2).foregroundStyle(.secondary)
                        .frame(width: 44, height: 44)
                }.accessibilityLabel(copy("common.close")).accessibilityIdentifier("atlas.near.close")
            }
        }
        .padding(.horizontal).padding(.vertical, 8)
        .background(.regularMaterial)
    }
}
