import SwiftUI

struct AtlasHit {
    let id: String?
    let kind: String
    let title: String?
    let point: GeoPoint
}

/// Independent explorer. A passenger may inspect a different release without
/// editing the active session, pickup, quote, destination or trip.
@MainActor
struct SpectorAtlasBrowser: View {
    var compact = false
    var preferred: String? = nil
    var initialHit: AtlasHit? = nil
    var ridePicker: AtlasRidePick? = nil
    @Environment(\.locale) private var locale
    @Environment(\.dismiss) private var dismiss
    @State private var catalog: AtlasCatalog?
    @State private var current = ""
    @State private var open = false
    @State private var launchHit: AtlasHit?
    @State private var failed = false
    @State private var request = UUID()
    @State private var starting = true

    private func copy(_ key: String) -> String { SpectorCopy.text(key, locale: locale) }

    var body: some View {
        Group {
            if let catalog, let region = catalog.regions.first(where: { $0.id == current }) {
                AtlasScene(catalog: catalog, region: region, compact: compact, hit: starting ? initialHit : nil,
                           ridePicker: ridePicker,
                           change: { id in starting = false; current = id },
                           present: { hit in launchHit = hit; open = true },
                           done: { dismiss() })
                .id(region.id)
            } else if failed {
                VStack(spacing: 12) {
                    Text(verbatim: copy("atlas.unavailable"))
                    Button(copy("common.retry")) { request = UUID() }
                    if !compact { Button(copy("common.close")) { dismiss() } }
                }.padding()
            } else { ProgressView() }
        }
        .fullScreenCover(isPresented: $open) {
            SpectorAtlasBrowser(preferred: current, initialHit: launchHit)
        }
        .task(id: request) {
            failed = false
            do {
                guard let root = AtlasCatalog.resourceDirectory else { throw AtlasFailure.unavailable }
                let result = try AtlasCatalog(root: root)
                let fallback = locale.language.languageCode?.identifier == "ar" ? "sa-riyadh-ruh" : "uz-tashkent"
                let home = ridePicker.flatMap { pick in
                    result.regions.first { !$0.overview && $0.contains(pick.scope.release.center) }?.id
                }
                current = result.regions.first { $0.id == preferred }?.id ?? home ?? fallback
                catalog = result
            } catch { failed = true }
        }
    }
}

@MainActor
private struct AtlasScene: View {
    let catalog: AtlasCatalog
    let region: AtlasCatalog.Region
    let compact: Bool
    let hit: AtlasHit?
    let ridePicker: AtlasRidePick?
    let change: (String) -> Void
    let present: (AtlasHit?) -> Void
    let done: () -> Void
    @Environment(\.locale) private var locale
    @Environment(\.colorScheme) private var scheme
    @State private var labelLanguage: String?
    @State private var night: Bool?
    @State private var camera: SpectorMapCamera?
    @State private var lastCenter: GeoPoint?
    @State private var zoom = 15.4
    @State private var style: URL?
    @State private var index: AtlasIndex?
    @State private var loading = true
    @State private var failed = false
    @State private var retry = UUID()
    @State private var searching = false
    @State private var about = false
    @State private var selection: AtlasSelection?
    @State private var door: AtlasDoor?
    @State private var lookup: Task<Void, Never>?
    @State private var lookupFailed = false
    @State private var first = true
    @State private var reporting = false
    @State private var previewing = false
    @State private var capturing = false
    @State private var journey = AtlasJourney()
    @State private var mapSize: CGSize = .zero
    @State private var planner = Bundle.main.resourceURL.map {
        AtlasRouting(directory: $0.appendingPathComponent("SpectorRouting", isDirectory: true))
    }

    private func copy(_ key: String) -> String { SpectorCopy.text(key, locale: locale) }
    private var dark: Bool { night ?? (scheme == .dark) }
    private var language: String { labelLanguage ?? region.language(for: locale.language.languageCode?.identifier ?? "en") }
    private var styleKey: String { language + (dark ? "-night" : "-day") + retry.uuidString }
    private var marker: [SpectorMapMarker] {
        if let selected = selection {
            return [.init(point: door?.point ?? selected.place.point, title: selected.place.title,
                          kind: ridePicker?.pickup == true ? .pickup : .destination)]
        }
        var markers = [SpectorMapMarker]()
        if let a = journey.start { markers.append(.init(point: a.point, title: a.title, kind: .pickup)) }
        if let b = journey.end { markers.append(.init(point: b.point, title: b.title, kind: .destination)) }
        return markers
    }

    @ViewBuilder private var details: some View {
        if let selection {
            AtlasCardView(selection: selection, door: door, onDoor: { selected in
                door = selected
                focus(selected?.point ?? selection.place.point, zoom: 18.8)
            }, onPlace: { inspect($0) }, onReport: { reporting = true }, onClose: {
                clear()
                fitJourney()
            })
            .frame(maxHeight: 290)
            if let stop = AtlasStop(selection, door: door, region: region) {
                AtlasStopActions(stop: stop, picker: ridePicker) { side in
                    clear()
                    journey.set(side, stop)
                    if journey.start == nil || journey.end == nil { focus(stop.point, zoom: 15) }
                }.disabled(loading || failed)
            }
        } else if !region.overview && ridePicker == nil {
            AtlasJourneyPanel(journey: journey, canSearch: index != nil,
                search: { lookup?.cancel(); searching = true },
                prefer: { clear(); journey.prefer($0) }, swap: { clear(); journey.reverse() },
                clear: { clear(); journey = AtlasJourney() },
                fit: fitJourney, retry: { journey.refresh() })
        } else {
            Text(verbatim: copy(region.overview ? "journey.overview" :
                (ridePicker?.pickup == true ? "journey.pickStart" : "journey.pickEnd")))
                .font(.footnote).foregroundStyle(.secondary).padding(12)
        }
    }

    private func fitJourney() {
        guard selection == nil, let frame = journey.frame(width: Double(mapSize.width),
            height: Double(mapSize.height)) else { return }
        focus(frame.center, zoom: max(Double(region.minzoom), frame.zoom))
    }

    private func calculate() async {
        guard journey.pending, let a = journey.start, let b = journey.end else { return }
        let id = journey.revision
        do {
            guard let planner else { throw AtlasRoutingError.unavailable }
            let plan = try await planner.plan(region: region, from: a.point, to: b.point, priority: journey.priority)
            try Task.checkCancellation()
            if journey.finish(.success(plan), for: id) { fitJourney() }
        } catch {
            if !Task.isCancelled { journey.finish(.failure(error), for: id) }
        }
    }

    var body: some View {
        VStack(spacing: 0) {
            header
            mapCanvas
                .background {
                    GeometryReader { proxy in
                        Color.clear.onChange(of: proxy.size, initial: true) { _, size in
                            mapSize = size
                            if !compact { fitJourney() }
                        }
                    }
                }
            if !compact { details }
        }
        .task(id: journey.revision) { await calculate() }
        .background(Color.spectorSurface)
        .task(id: styleKey) { await load() }
        .onDisappear { lookup?.cancel() }
        .fullScreenCover(isPresented: $previewing) {
            if let style { NavigationPreview(region: region, style: style) }
        }
        .fullScreenCover(isPresented: $capturing) {
            FieldCaptureView(region: region, style: style)
        }
        .sheet(isPresented: $searching) {
            if let index {
                AtlasSearchView(index: index, region: region) { place in searching = false; inspect(place) }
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
        .alert(copy("atlas.title"), isPresented: $about) {
            Button(copy("common.close")) {}
        } message: { Text(verbatim: region.attribution) }
        .alert(copy("address.searchUnavailable"), isPresented: $lookupFailed) {
            Button(copy("common.ok")) {}
        }
    }

    private var header: some View {
        HStack(spacing: 12) {
            Menu {
                ForEach(catalog.regions) { item in
                    Button {
                        if item != region { clear(); change(item.id) }
                    } label: {
                        Label(copy("atlas." + item.id), systemImage: item == region ? "checkmark" : "map")
                    }
                }
            } label: {
                HStack(spacing: 5) {
                    Text(verbatim: copy("atlas." + region.id)).font(.subheadline.bold()).lineLimit(1)
                    Image(systemName: "chevron.down").font(.caption2)
                }
            }.accessibilityIdentifier("atlas.region")
            Spacer(minLength: 0)
            if compact {
                Button { present(nil) } label: {
                    Label(copy("atlas.open"), systemImage: "arrow.up.left.and.arrow.down.right")
                        .font(.subheadline.weight(.semibold)).lineLimit(1)
                }.accessibilityIdentifier("atlas.open")
            } else {
                if !region.overview {
                    Menu {
                        Button { previewing = true } label: {
                            Label(copy("nav.title"), systemImage: "play.circle")
                        }.disabled(style == nil).accessibilityIdentifier("nav.launch")
                        Button { capturing = true } label: {
                            Label(copy("field.title"), systemImage: "record.circle")
                        }.accessibilityIdentifier("field.launch")
                    } label: { Image(systemName: "arrow.triangle.turn.up.right.diamond") }
                    .accessibilityLabel(copy("nav.tools")).accessibilityIdentifier("nav.tools")
                }
                Button { lookup?.cancel(); searching = true } label: { Image(systemName: "magnifyingglass") }
                    .disabled(index == nil).accessibilityLabel(copy("atlas.search")).accessibilityIdentifier("atlas.search")
                Menu {
                    ForEach(region.locales, id: \.self) { code in
                        Button { labelLanguage = code } label: {
                            Label(copy("atlas.lang." + code), systemImage: code == language ? "checkmark" : "globe")
                        }
                    }
                    Button { night = !dark } label: {
                        Label(copy(dark ? "atlas.day" : "atlas.night"), systemImage: dark ? "sun.max" : "moon")
                    }
                    Button { about = true } label: { Label(copy("atlas.sources"), systemImage: "info.circle") }
                } label: { Image(systemName: "square.3.layers.3d") }
                .accessibilityLabel(copy("atlas.layers")).accessibilityIdentifier("atlas.layers")
                Button(action: done) { Image(systemName: "xmark.circle.fill").symbolRenderingMode(.hierarchical) }
                    .accessibilityLabel(copy("common.close")).accessibilityIdentifier("atlas.close")
            }
        }
        .buttonStyle(.plain).font(.title3)
        .padding(.horizontal, 16).frame(minHeight: 48)
    }

    @ViewBuilder private var mapCanvas: some View {
        ZStack(alignment: .bottomLeading) {
            Color.spectorSurface
            if failed {
                VStack(spacing: 10) {
                    Text(verbatim: copy("atlas.unavailable"))
                    Button(copy("common.retry")) { retry = UUID() }
                }.padding().frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if let style, let camera {
                let attempt = retry
                SpectorNativeMap(styleURL: style, camera: camera, markers: marker,
                                 route: selection == nil ? (journey.route?.path ?? []) : [], onViewport: { point, scale in
                    guard attempt == retry, self.style == style, !failed else { return }
                    if region.contains(point) { lastCenter = point; zoom = scale }
                }, atlasRegion: region, onAtlasTap: { tap in
                    guard attempt == retry, self.style == style, !failed, !loading else { return }
                    if compact { present(tap) } else { handle(tap) }
                }, onStatus: { ok in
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
                if loading { ProgressView().padding().frame(maxWidth: .infinity, maxHeight: .infinity).allowsHitTesting(false) }
            } else {
                ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }.frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private func focus(_ point: GeoPoint, zoom: Double) {
        lastCenter = point
        self.zoom = region.overview ? min(zoom, 10) : min(zoom, 20)
        camera = .init(center: point, zoom: self.zoom, revision: UUID())
    }
    private func load() async {
        failed = false; loading = true; style = nil
        do {
            let next = try AtlasIndex(catalog: catalog, region: region)
            try await next.validate()
            try Task.checkCancellation()
            let url = try catalog.styleURL(for: region, language: language, dark: dark, cache: FileManager.default.temporaryDirectory)
            let center = lastCenter ?? region.anchor
            focus(center, zoom: first ? (region.overview ? 4.4 : 15.4) : zoom)
            index = next; style = url
            if first, let hit { handle(hit) }
            first = false
        } catch { if !Task.isCancelled { failed = true } }
    }
    private func handle(_ hit: AtlasHit) {
        let title = hit.title ?? copy("atlas." + hit.kind)
        let estimated = hit.kind == "estimate"
        inspect(AtlasPlace(id: hit.id ?? "", kind: hit.kind, title: title, point: hit.point,
                          source: estimated ? "Microsoft · Overture" : (hit.kind == "pin" ? "Spector" : "OpenStreetMap")),
                fromMap: true)
    }
    private func clear() {
        lookup?.cancel(); selection = nil; door = nil
    }
    private func inspect(_ candidate: AtlasPlace, fromMap: Bool = false) {
        guard let index else { return }
        clear()
        lookup = Task { @MainActor in
            do {
                let result = try await index.inspect(candidate)
                try Task.checkCancellation()
                selection = result
                focus(result.place.point, zoom: fromMap ? zoom : (region.overview ? 9 : 18))
            } catch { if !Task.isCancelled { lookupFailed = true } }
        }
    }
}
