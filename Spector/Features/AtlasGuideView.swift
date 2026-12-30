import SwiftUI
import UIKit

/// A single, foreground driving session. Map gestures only change the camera.
/// Directions, the highlighted line and ETA always come from the same match.
@MainActor
struct AtlasGuideView: View {
    @StateObject private var controller: AtlasGuideController
    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var phase
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.dynamicTypeSize) private var typeSize
    @Environment(\.openURL) private var openURL
    @EnvironmentObject private var preferences: AppPreferences
    @State private var camera: SpectorMapCamera
    private enum Mode { case following, overview, manual }
    @State private var mode: Mode = .following
    @State private var manualAhead = false
    @State private var followedPath: UUID?
    @State private var viewport = AtlasDriveViewport()
    // A non-observable owner for this guide only. Memoizing a projection
    // during rendering must never schedule another SwiftUI update.
    @MainActor private final class ProjectionOwner {
        var value = AtlasDriveProjection()
    }
    @State private var projection = ProjectionOwner()
    @State private var lastViewport: SpectorMapCamera?
    @State private var confirmEnd = false
    @State private var style: URL?
    @State private var fallback: URL?
    @State private var retry = UUID()
    @State private var renderer = UUID()
    @State private var installedStyleKey: String?
    @State private var installedDark = false
    @State private var loaded = false
    @State private var visible = false
    @State private var failed = false
    @State private var handoff: MapHandoff?
    @State private var showCredits = false
    @State private var bannerHeight: CGFloat = 118
    @State private var panelHeight: CGFloat = 166
    @State private var clearSize: CGSize = .zero
    private var appearance = MapAppearance()
    private var blue: Color { Color(red: 0.075, green: 0.49, blue: 1) }

    init(launch: AtlasDriveLaunch) {
        _controller = StateObject(wrappedValue: AtlasGuideController(launch: launch))
        _camera = State(initialValue: SpectorMapCamera(center: launch.start, zoom: 15.5,
                                                      revision: UUID(), bearing: 0))
    }

    private var input: AtlasDriveLaunch { controller.launch }
    private var trip: AtlasDriveSession { controller.trip }
    private var format: AtlasDriveFormat { AtlasDriveFormat(locale: input.locale) }
    private func copy(_ key: String) -> String { controller.words.copy(key) }
    private var arrived: Bool { trip.state == .arrived }
    private var styleKey: String { retry.uuidString + (appearance.dark ? "-night" : "-day") }
    private var ready: Bool { loaded && visible && phase == .active && !failed }
    // Keep the GPS watchdog alive during a style reload. Paused and hidden
    // sessions have no live ETA, voice timeout or speed to refresh.
    private var needsClock: Bool {
        visible && phase == .active && !failed && !arrived && !controller.manualPause && trip.state != .denied
    }

    private func stopPresentation() {
        projection.value.reset()
        controller.deactivate()
    }

    // Ignore unrelated objectWillChange broadcasts and the once-a-second
    // speed expiry. Coalesce simultaneous location, path and match changes.
    private struct CameraEvent: Equatable {
        let path: UUID?
        let point: GeoPoint?
        let stamp: Date?
        let state: AtlasDriveSession.State
        let ready: Bool
    }

    private var event: CameraEvent {
        CameraEvent(path: trip.path?.id, point: trip.frame?.matched, stamp: trip.current?.timestamp,
                    state: trip.state, ready: ready)
    }

    var body: some View {
        let now = Date()
        let store = input.traffic
        let display = trip.display(at: now, mapReady: ready, report: store?.snapshot,
                                   revision: store?.revision, cache: &projection.value)
        let target = mode == .following
            ? followTarget(display.matched, distance: display.distance, at: now) : camera
        return screen(display, now: now, target: target)
            .environment(\.colorScheme, appearance.dark ? .dark : .light)
            .mapHandoff($handoff)
            .onAppear {
                visible = true
                if phase == .active && loaded { controller.activate() }
            }
            .task(id: styleKey) { await load() }
            .task(id: needsClock) {
                guard needsClock else { return }
                while !Task.isCancelled {
                    do { try await Task.sleep(for: .seconds(1)) } catch { return }
                    guard !Task.isCancelled, needsClock else { return }
                    controller.tick(now: Date())
                }
            }
            .onChange(of: input.traffic?.revision) { _, _ in controller.trafficChanged() }
            .onChange(of: phase) { _, next in
                if visible && next == .active && loaded { controller.activate() }
                else { stopPresentation() }
            }
            .onChange(of: event) { old, current in
                guard current.ready, current == event else { return }
                switch mode {
                case .following:
                    if display.active {
                        camera = target
                        followedPath = current.path
                    } else if current.state != .tracking { followedPath = nil }
                case .overview:
                    if old.path != current.path || !old.ready || old.state != current.state { fit() }
                case .manual: break
                }
            }
            .onDisappear { visible = false; stopPresentation() }
            .alert(copy("guide.endQuestion"), isPresented: $confirmEnd) {
                Button(copy("guide.finish"), role: .destructive) { finish() }
                Button(copy("guide.keep"), role: .cancel) {}
            }
            .alert(copy("atlas.title"), isPresented: $showCredits) {
                Button(copy("common.ok")) {}
            } message: {
                Text(verbatim: input.region.attribution)
            }
            .interactiveDismissDisabled()
            .sensoryFeedback(.success, trigger: arrived) { _, value in value && preferences.hapticsEnabled }
    }

    private func finish() {
        visible = false
        stopPresentation()
        dismiss()
    }

    private func screen(_ display: AtlasDriveDisplay, now: Date, target: SpectorMapCamera) -> some View {
        GeometryReader { proxy in
            let wide = proxy.size.width > proxy.size.height && proxy.size.height < 530
            let side = wide ? min(380, proxy.size.width * 0.46) : CGFloat.zero
            let top = wide ? 0 : min(bannerHeight, max(0, proxy.size.height * 0.35))
            let bottom = wide ? 0 : min(panelHeight, max(0, proxy.size.height * 0.42))
            let area = CGSize(width: max(0, proxy.size.width - side),
                              height: max(0, proxy.size.height - top - bottom))
            let ahead = mode == .following || (mode == .manual && manualAhead)
            let lookAhead = ahead && !arrived && area.height > 240 ? area.height * 0.18 : 0
            let padding = UIEdgeInsets(top: top + proxy.safeAreaInsets.top + lookAhead,
                left: 0, bottom: bottom + proxy.safeAreaInsets.bottom, right: 0)

            ZStack(alignment: .leading) {
                canvas(display, padding: padding, target: target)
                    .ignoresSafeArea(.container, edges: .vertical)
                    .overlay {
                        if failed {
                            recovery
                                .padding(.top, top).padding(.bottom, bottom)
                        } else if loaded {
                            overlays(display, height: area.height, width: area.width)
                                .padding(.top, top).padding(.bottom, bottom)
                        }
                    }
                    .padding(.leading, side)
                    .onChange(of: area, initial: true) { _, size in
                        if clearSize != size {
                            clearSize = size
                            if mode == .overview { fit() }
                        }
                    }
                if wide {
                    VStack(spacing: 0) {
                        ScrollView {
                            VStack(spacing: 12) {
                                instruction(display).padding(.horizontal, 8).padding(.top, 8)
                                summary(display, now: now, narrow: true, includeActions: false)
                            }
                        }
                        .scrollBounceBehavior(.basedOnSize)
                        .id(bannerID(display))
                        commandBar
                    }
                    .frame(width: side)
                    .background(Color.spectorSurface.ignoresSafeArea())
                } else {
                    VStack(spacing: 0) {
                        let bannerLimit = proxy.size.height * 0.35
                        let summaryLimit = proxy.size.height * 0.42
                        let narrow = proxy.size.width < 355
                        fitted(height: bannerLimit) {
                            instruction(display).padding(.horizontal, 12).padding(.top, 5)
                        } overflow: {
                            ScrollView {
                                instruction(display).padding(.horizontal, 12).padding(.top, 5)
                            }
                            .scrollBounceBehavior(.basedOnSize)
                            .id(bannerID(display))
                        }
                        .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { height in
                            if height > 0, abs(height - bannerHeight) > 0.5 { bannerHeight = height }
                        }
                        Spacer(minLength: 0)
                        fitted(height: summaryLimit) {
                            summary(display, now: now, narrow: narrow)
                        } overflow: {
                            // With large text or a short viewport, let the trip
                            // details scroll independently of pause and finish.
                            VStack(spacing: 0) {
                                ScrollView {
                                    summary(display, now: now, narrow: narrow, includeActions: false)
                                }
                                .scrollBounceBehavior(.basedOnSize)
                                commandBar
                            }
                            .clipShape(UnevenRoundedRectangle(topLeadingRadius: 32, topTrailingRadius: 32,
                                                              style: .continuous))
                        }
                        .background {
                            UnevenRoundedRectangle(topLeadingRadius: 32, topTrailingRadius: 32,
                                                   style: .continuous)
                                .fill(Color.spectorSurface)
                                .ignoresSafeArea(.container, edges: .bottom)
                                .shadow(color: .black.opacity(0.10), radius: 10, y: -2)
                        }
                        .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { height in
                            if height > 0, abs(height - panelHeight) > 0.5 { panelHeight = height }
                        }
                    }
                }
            }
        }
        .background(Color.spectorSurface.ignoresSafeArea())
    }

    // A new instruction starts at the top even if the previous long road
    // name was scrolled. GPS distance, speed and ETA never restart the scroll.
    private struct BannerID: Hashable {
        let path: UUID?
        let step: Int?
        let status: String
    }

    private func bannerID(_ display: AtlasDriveDisplay) -> BannerID {
        BannerID(path: trip.path?.id, step: display.next?.id,
                 status: failed ? "error" : (loaded ? display.state.rawValue : "loading"))
    }

    // Cap only the proposal. A flexible frame around ViewThatFits also
    // expands short panels and steals the unused height from the map.
    private struct PanelLimit: Layout {
        let limit: CGFloat

        func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
            guard let panel = subviews.first else { return .zero }
            // VStack probes zero and unlimited heights before placing. The
            // cap is already relative to the viewport, so use it for both.
            return panel.sizeThatFits(ProposedViewSize(width: proposal.width, height: limit))
        }

        func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
            subviews.first?.place(at: bounds.origin, anchor: .topLeading, proposal: ProposedViewSize(bounds.size))
        }
    }

    private func fitted<Content: View, Overflow: View>(height: CGFloat,
        @ViewBuilder content: () -> Content, @ViewBuilder overflow: () -> Overflow) -> some View {
        PanelLimit(limit: height) {
            ViewThatFits(in: .vertical) {
                content().fixedSize(horizontal: false, vertical: true)
                overflow().frame(height: height)
            }
        }
        .layoutPriority(1)
    }

    @ViewBuilder
    private func repeatButton(_ distance: Double) -> some View {
        if !controller.muted && controller.voice != nil {
            Button(action: controller.repeatInstruction) {
                Image(systemName: "gobackward").font(.system(size: 18, weight: .semibold))
                    .frame(width: 44, height: 44)
                    .background(Color.spectorField, in: Circle())
            }
            .accessibilityLabel(copy("guide.repeat"))
            .accessibilityIdentifier("drive.repeat")
            .disabled(distance < 10)
        }
    }

    private func manoeuvre(_ step: AtlasManeuvers.Step, distance: Double) -> some View {
        let stacked = typeSize >= .xxLarge
        let gap = format.distance(distance)
        let action = controller.words.action(step)
        let number = Text(verbatim: gap)
            .font(.title.bold().monospacedDigit())
            .lineLimit(typeSize.isAccessibilitySize ? nil : 1).minimumScaleFactor(0.75)
            .fixedSize(horizontal: false, vertical: true)
        let cue = VStack(alignment: .leading, spacing: 2) {
            Text(verbatim: action)
                .font(.headline).fixedSize(horizontal: false, vertical: true)
            if step.kind != .arrive, let road = step.road {
                Text(verbatim: road).font(.subheadline).foregroundStyle(.secondary)
                    .lineLimit(typeSize.isAccessibilitySize ? nil : 2)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        let spoken = [gap, action, step.kind != .arrive ? step.road : nil]
            .compactMap { $0 }.joined(separator: ", ")
        return VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 10) {
                icon(symbol(step), color: blue)
                VStack(alignment: .leading, spacing: 2) {
                    number
                    if !stacked { cue }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(Text(verbatim: spoken))
                .accessibilityIdentifier("drive.instruction")
                repeatButton(distance)
            }
            if stacked { cue.accessibilityHidden(true) }
        }
    }

    private func instruction(_ display: AtlasDriveDisplay) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            if let step = display.next, let distance = display.distance, display.active {
                manoeuvre(step, distance: distance)
                if let second = display.then {
                    Divider()
                    HStack(spacing: 9) {
                        Image(systemName: symbol(second)).foregroundStyle(blue)
                            .environment(\.layoutDirection, .leftToRight)
                            .accessibilityHidden(true)
                        Text(verbatim: copy("guide.then").replacingOccurrences(of: "{action}",
                            with: controller.words.action(second)))
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    .font(.subheadline.weight(.semibold))
                    .accessibilityIdentifier("drive.then")
                }
            } else {
                status(display)
            }
        }
        .buttonStyle(SpectorPressStyle())
        .padding(.horizontal, 16).padding(.vertical, 13)
        .frame(maxWidth: .infinity, minHeight: display.active ? 110 : 86, alignment: .leading)
        .background(Color.spectorSurface, in: SpectorDesign.card(29))
        .shadow(color: .black.opacity(0.12), radius: 8, y: 3)
    }

    private func icon(_ name: String, color: Color) -> some View {
        let size: CGFloat = typeSize.isAccessibilitySize ? 44 : 56
        return Image(systemName: name)
            .environment(\.layoutDirection, .leftToRight)
            .font(.system(size: size * 0.54, weight: .bold))
            .foregroundStyle(.white)
            .frame(width: size, height: size)
            .background(color, in: SpectorDesign.card(size * 0.32))
            .accessibilityHidden(true)
    }

    private func status(_ display: AtlasDriveDisplay) -> some View {
        let state = display.state
        let blocked = state == .noRoute && input.traffic?.snapshot?.closures.isEmpty == false
        let key = failed ? "guide.mapError" : !loaded ? "atlas.route.loading" :
            (blocked ? "traffic.blocked" : "guide.state." + state.rawValue)
        let warning = failed || state.failure || state == .uncertain || state == .deviating
        return HStack(spacing: 12) {
            if failed || state.failure {
                icon("exclamationmark.triangle.fill", color: .orange)
            } else if !loaded || state == .calculating || state == .recalculating {
                ProgressView().frame(width: 48, height: 48)
            } else {
                icon(arrived ? "flag.checkered" : (state == .paused ? "pause.fill" : "scope"),
                     color: warning ? .orange : blue)
            }
            VStack(alignment: .leading, spacing: 3) {
                Text(verbatim: copy(key)).font(.headline).accessibilityIdentifier("drive.status")
                if loaded && controller.signalTimeout && !state.failure && !arrived && !controller.manualPause {
                    Text(verbatim: copy("guide.noSignal")).font(.footnote).foregroundStyle(.secondary)
                } else if arrived {
                    Text(verbatim: copy("guide.roadEnd")).font(.subheadline).foregroundStyle(.secondary)
                }
            }.fixedSize(horizontal: false, vertical: true)
        }
    }

    private func symbol(_ step: AtlasManeuvers.Step) -> String {
        if step.isUTurn { return "arrow.uturn.down" }
        switch step.kind {
        case .arrive: return "flag.checkered"
        case .roundabout: return "arrow.triangle.2.circlepath"
        case .exit_roundabout: return "arrow.up.right"
        case .slight_left: return "arrow.up.left"
        case .slight_right: return "arrow.up.right"
        case .left, .sharp_left: return "arrow.turn.up.left"
        case .right, .sharp_right: return "arrow.turn.up.right"
        case .depart, .straight: return step.isExit ? "arrow.triangle.branch" : "arrow.up"
        }
    }

    private func markers(_ display: AtlasDriveDisplay) -> [SpectorMapMarker] {
        var marks = [SpectorMapMarker(point: input.destination.point, title: input.destination.title,
                                     kind: .destination)]
        if let point = display.matched {
            let arrow = mode == .following && trip.frame?.bearing != nil
            marks.append(.init(point: point, title: copy("location.title"), kind: arrow ? .navigator : .matchedFix))
        } else if ready, !arrived, !display.state.failure, display.state != .uncertain,
                  let fix = trip.current, input.region.contains(fix.point),
                  (0...8).contains(Date().timeIntervalSince(fix.timestamp)) {
            // Hollow orange is deliberately distinct from a snapped location.
            marks.append(.init(point: fix.point, title: copy("nav.raw"), kind: .rawFix))
        }
        return marks
    }

    // Keep recovery controls in the unobscured portion of the map. Very
    // large type can scroll, with the end button still independently reachable.
    private var recovery: some View {
        let controls = VStack(spacing: 12) {
            Button(copy("common.retry")) { retry = UUID() }
                .buttonStyle(.borderedProminent).accessibilityIdentifier("drive.retryMap")
            MapHandoffButton(target: .directions(nil, input.destination.point), pending: $handoff)
                .buttonStyle(.bordered)
        }
        .controlSize(.large)
        .multilineTextAlignment(.center)
        .padding(.horizontal, 12).padding(.vertical, 6)
        .frame(maxWidth: .infinity)
        return ViewThatFits(in: .vertical) {
            controls.fixedSize(horizontal: false, vertical: true)
            ScrollView { controls }.scrollBounceBehavior(.basedOnSize)
        }
    }

    private func canvas(_ display: AtlasDriveDisplay, padding: UIEdgeInsets, target: SpectorMapCamera) -> some View {
        ZStack {
            Color(uiColor: AtlasPalette.canvasColor(dark: style == nil ? appearance.dark : installedDark))
            if !failed, let style {
                let attempt = renderer
                SpectorNativeMap(styleURL: style, packLease: input.catalog.pack, camera: target,
                    markers: markers(display), route: display.remaining, traffic: display.traffic,
                    alternative: display.context, viewportInsets: padding, reduceMotion: reduceMotion,
                    atlasRegion: input.region, atlasLanguage: input.language, routeDark: installedDark,
                    navigatorCartography: fallback != nil,
                    onExplorerPose: { point, zoom, bearing, pitch in
                        guard attempt == renderer, self.style == style, mode == .manual,
                              input.region.contains(point), zoom.isFinite, bearing.isFinite, pitch.isFinite else { return }
                        lastViewport = SpectorMapCamera(center: point, zoom: zoom, revision: UUID(),
                                                        bearing: bearing, pitch: pitch)
                    },
                    driveViewport: viewport, onGuideGesture: {
                        guard attempt == renderer, self.style == style, ready else { return }
                        if mode != .manual {
                            manualAhead = mode == .following
                            lastViewport = viewport.capture(in: input.region)
                            mode = .manual
                        }
                    },
                    onStatus: { ok in finishLoading(ok, url: style, attempt: attempt) })
                    .id(attempt)
                    .task {
                        do { try await Task.sleep(for: .seconds(25)) } catch { return }
                        if !loaded && !Task.isCancelled { finishLoading(false, url: style, attempt: attempt) }
                    }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private func finishLoading(_ ok: Bool, url: URL, attempt: UUID) {
        guard visible, style == url, attempt == renderer, !failed else { return }
        if !ok { projection.value.reset() }
        if !ok, let original = fallback {
            fallback = nil
            loaded = false
            renderer = UUID()
            style = original
            return
        }
        loaded = ok
        failed = !ok
        if ok && phase == .active {
            controller.activate()
        } else {
            stopPresentation()
        }
    }

    private func load() async {
        let key = styleKey
        if installedStyleKey == key, style != nil, loaded, !failed { return }
        let night = appearance.dark
        do {
            // Keep the working renderer visible while preparing the local
            // style. A change of theme must never restart a GPS session.
            let source = try await input.catalog.renderStyle(input.region, language: input.language,
                                                            dark: night, driving: true)
            try Task.checkCancellation()
            let url = await AtlasStyleRecipe.drivingStyle(source, dark: night)
            try Task.checkCancellation()
            guard styleKey == key else { return }
            if mode == .manual, let pose = viewport.capture(in: input.region) ?? lastViewport {
                camera = pose
                lastViewport = pose
            }
            renderer = UUID()
            installedStyleKey = key
            installedDark = night
            fallback = url == source ? nil : source
            failed = false
            loaded = false
            style = url
        } catch {
            guard !Task.isCancelled, key == styleKey else { return }
            style = nil
            fallback = nil
            failed = true
            loaded = false
            stopPresentation()
        }
    }

    private func overlays(_ display: AtlasDriveDisplay, height: CGFloat, width: CGFloat) -> some View {
        let small = height < 195 || width < 265
        let compactSpeed = height < 148
        return ZStack {
            if !arrived && !controller.manualPause && !display.state.failure {
                VStack(spacing: 0) {
                    speedBadge(display.speedKPH, compact: compactSpeed)
                    Spacer(minLength: 0)
                }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.leading, 12).padding(.top, compactSpeed ? 6 : 12)
                    .allowsHitTesting(false)
            }
            VStack(spacing: 0) {
                Spacer(minLength: 0)
                HStack(alignment: .bottom, spacing: 6) {
                    Button { showCredits = true } label: {
                        Text(verbatim: credits)
                            .font(.caption2).lineLimit(2).minimumScaleFactor(0.78)
                            .padding(.horizontal, 9).padding(.vertical, 5)
                            .background(Color.spectorSurface, in: Capsule())
                            .frame(minHeight: 44).contentShape(Rectangle())
                    }
                    .dynamicTypeSize(...DynamicTypeSize.xLarge)
                    .accessibilityLabel(Text(verbatim: credits))
                    .accessibilityIdentifier("drive.attribution")
                    Spacer(minLength: 0)
                    mapControls(display, small: small)
                }
            }
            .padding(.horizontal, 12).padding(.bottom, 8)
        }
        .shadow(color: .black.opacity(0.12), radius: 6, y: 2)
        .buttonStyle(SpectorPressStyle())
    }

    private var credits: String {
        let source = "© OpenStreetMap · Overture"
        guard input.catalog.preview else { return source }
        let key = input.catalog.installed(input.region) ? "offline.source" : "map.source.preview"
        return copy(key) + " · " + source
    }

    /// A neutral speed reading, never a posted speed limit or inferred speed.
    private func speedBadge(_ reading: Int?, compact: Bool) -> some View {
        let number = reading?.formatted(.number.locale(input.locale))
        let unit = copy("guide.speedUnit")
        let spoken = number.map { $0 + " " + unit } ?? copy("guide.speedUnknown")
        let layout = compact ? AnyLayout(HStackLayout(alignment: .firstTextBaseline, spacing: 4))
                             : AnyLayout(VStackLayout(spacing: 0))
        return layout {
            Text(verbatim: number ?? "—")
                .font(.system(compact ? .headline : .title, design: .rounded, weight: .bold).monospacedDigit())
                .minimumScaleFactor(0.65)
            Text(verbatim: unit).font(.caption.weight(.semibold)).foregroundStyle(.secondary)
                .minimumScaleFactor(0.75)
        }
        .lineLimit(1).dynamicTypeSize(...DynamicTypeSize.xxLarge)
        .frame(width: compact ? 106 : 66, height: compact ? 36 : 64)
        .background(Color.spectorSurface, in: SpectorDesign.card(compact ? 18 : 20))
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text(verbatim: copy("guide.currentSpeed")))
        .accessibilityValue(Text(verbatim: spoken))
        .accessibilityIdentifier("drive.gpsSpeed")
    }

    private func mapControls(_ display: AtlasDriveDisplay, small: Bool) -> some View {
        let layout = small ? AnyLayout(HStackLayout(spacing: 0)) : AnyLayout(VStackLayout(spacing: 0))
        return layout {
            Menu {
                appearance.choices(overview: true)
                MapHandoffButton(target: .directions(nil, input.destination.point), pending: $handoff)
            } label: {
                Image(systemName: appearance.dark ? "moon.fill" : "sun.max.fill").frame(width: 48, height: 48)
            }
            .accessibilityLabel(copy("map.appearance")).accessibilityIdentifier("drive.layers")
            if !arrived {
                if !small { Divider().frame(width: 27) }
                Button(action: controller.toggleVoice) {
                    Image(systemName: controller.muted || controller.voice == nil ? "speaker.slash.fill" : "speaker.wave.2.fill")
                        .frame(width: 48, height: 48)
                }
                .disabled(controller.voice == nil)
                .accessibilityLabel(copy(controller.voice == nil ? "guide.noVoice" :
                    (controller.muted ? "guide.unmute" : "guide.mute")))
                .accessibilityIdentifier("drive.mute")
                if !small { Divider().frame(width: 27) }
                Button {
                    if mode == .following { fit() }
                    else {
                        let instant = Date()
                        guard let live = trip.followPosition(at: instant, mapReady: ready),
                              input.region.contains(live.point) else { return }
                        camera = followTarget(live.point, distance: live.distance, at: instant, force: true)
                        followedPath = trip.path?.id
                        mode = .following
                    }
                    if preferences.hapticsEnabled { RideFeedback.changed() }
                } label: {
                    Image(systemName: mode == .following ? "point.topleft.down.to.point.bottomright.curvepath" : "location.fill")
                        .foregroundStyle(mode == .following ? Color.primary : blue)
                        .frame(width: 48, height: 48)
                }
                .disabled(!display.active)
                .accessibilityLabel(copy(mode == .following ? "guide.overview" : "guide.follow"))
                .accessibilityIdentifier("drive.follow")
            }
        }
        .font(.system(size: 20, weight: .medium)).foregroundStyle(.primary)
        .background(Color.spectorSurface, in: Capsule())
    }

    private func fit() {
        guard ready, trip.arrival(at: Date()) != nil, let plan = trip.path?.plan,
              let frame = AtlasJourney.viewport(paths: [plan.path, [input.destination.point]],
                  width: Double(clearSize.width - 34), height: Double(clearSize.height)) else { return }
        let zoom = AtlasViewportMath.clampedZoom(frame.zoom, minimum: Double(input.region.minzoom), overview: false)
        mode = .overview
        camera = .init(center: frame.center, zoom: zoom, revision: UUID(), bearing: 0, pitch: 0)
    }

    // Bind the new anchor and camera in a single representable update. The
    // following onChange only records the last pose for zoom hysteresis.
    private func followTarget(_ point: GeoPoint?, distance: Double?, at now: Date,
                              force: Bool = false) -> SpectorMapCamera {
        guard let point, input.region.contains(point) else { return camera }
        let speed = trip.liveSpeed(at: now)
        let last = camera.bearing ?? 0
        let course = trip.frame?.bearing ?? last
        let change = AtlasViewportMath.delta(from: last, to: course)
        let bearing = abs(change) < 4 && !force ? last : AtlasViewportMath.normalized(course)
        let close = (distance ?? 1_000) < (camera.zoom == 17.2 ? 200 : 150)
        let fast = speed.map { $0 > (camera.zoom == 15.8 ? 18 : 23) } ?? (camera.zoom == 15.8)
        let zoom = close ? 17.2 : (fast ? 15.8 : 16.6)
        guard force || camera.center != point || camera.zoom != zoom || camera.bearing != bearing else { return camera }
        return .init(center: point, zoom: zoom, revision: force ? UUID() : camera.revision,
                     bearing: bearing, pitch: 0, tracking: !force && trip.path?.id == followedPath)
    }

    private func metric(_ value: String, label: String, prominent: Bool = false) -> some View {
        VStack(spacing: 3) {
            Text(verbatim: value)
                .font(prominent ? .title2.bold() : .title3.bold()).monospacedDigit()
                .lineLimit(typeSize.isAccessibilitySize ? nil : 2).minimumScaleFactor(0.75)
            Text(verbatim: copy(label)).font(.caption.weight(.medium)).foregroundStyle(.secondary)
                .lineLimit(typeSize.isAccessibilitySize ? nil : 2)
        }
        .multilineTextAlignment(.center)
        .frame(maxWidth: .infinity)
    }

    @ViewBuilder
    private func estimate(_ display: AtlasDriveDisplay, now: Date, narrow: Bool) -> some View {
        if let eta = display.estimate, let clock = AtlasArrivalClock(regionID: input.region.id) {
            let time = clock.time(eta.arrival, locale: input.locale)
            let context = clock.label(eta.arrival, from: now, locale: input.locale)
            let travel = eta.remainingSeconds < 60 ? copy("guide.underMinute") : format.duration(eta.remainingSeconds)
            let distance = format.distance(eta.remainingMetres)
            let stack = typeSize >= .xxLarge || (narrow && typeSize > .large)
            let layout = stack ? AnyLayout(VStackLayout(spacing: 7)) : AnyLayout(HStackLayout(spacing: 4))
            VStack(spacing: 6) {
                layout {
                    metric(time, label: "traffic.arrival", prominent: true)
                    if !stack { Divider().frame(height: 34) }
                    metric(travel, label: "atlas.route.travel")
                    if !stack { Divider().frame(height: 34) }
                    metric(distance, label: "atlas.route.remaining")
                }
                if let context {
                    Text(verbatim: context).font(.caption.weight(.medium)).foregroundStyle(.secondary)
                }
            }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(Text(verbatim: [copy("guide.arrival") + " " + time, context, travel, distance]
                .compactMap { $0 }.joined(separator: ", ")))
            .accessibilityIdentifier("drive.estimate")
        }
    }

    private func trafficSource(_ source: AtlasDriveDisplay.Source) -> String {
        switch source {
        case .base: return copy("traffic.base")
        case .observations: return copy("traffic.test")
        case .avoidingClosures: return copy("traffic.avoiding")
        }
    }

    private func destination(_ display: AtlasDriveDisplay) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 5) {
                Image(systemName: "flag.fill").font(.caption).accessibilityHidden(true)
                Text(verbatim: input.destination.title).lineLimit(typeSize.isAccessibilitySize ? nil : 2)
            }
            .font(.subheadline.weight(.semibold))
            if let number = input.destination.doorNumber {
                Text(verbatim: copy("journey.door") + " " + number.formatted(.number.locale(input.locale)))
                    .font(.footnote)
            }
            if display.active {
                Text(verbatim: trafficSource(display.source)).font(.caption).foregroundStyle(.secondary)
                    .accessibilityIdentifier("drive.traffic")
            }
        }.frame(maxWidth: .infinity, alignment: .leading)
    }

    @ViewBuilder
    private var actions: some View {
        HStack(spacing: 9) {
            if !arrived && loaded {
                if trip.state == .denied {
                    Button {
                        if let url = URL(string: UIApplication.openSettingsURLString) { openURL(url) }
                    } label: {
                        ViewThatFits(in: .horizontal) {
                            Label(copy("guide.settings"), systemImage: "gearshape.fill").fixedSize()
                            Image(systemName: "gearshape.fill").font(.system(size: 19, weight: .semibold))
                        }
                        .padding(.horizontal, 12).frame(minWidth: 46, minHeight: 46)
                        .background(Color.spectorField, in: Capsule())
                    }
                    .accessibilityLabel(copy("guide.settings"))
                    .accessibilityIdentifier("drive.settings")
                } else {
                    let restart = controller.manualPause || trip.state.failure || controller.signalTimeout
                    let key = restart ? (controller.manualPause ? "guide.resume" : "common.retry") : "guide.pause"
                    Button {
                        if restart { controller.retry() } else { controller.pause() }
                        if preferences.hapticsEnabled { RideFeedback.changed() }
                    } label: {
                        Image(systemName: restart ? (controller.manualPause ? "play.fill" : "arrow.clockwise") : "pause.fill")
                            .font(.system(size: 18, weight: .semibold))
                            .frame(width: 46, height: 46)
                            .background(Color.spectorField, in: Circle())
                    }
                    .accessibilityLabel(copy(key)).accessibilityIdentifier("drive.pause")
                }
            }
            Button(role: arrived ? nil : .destructive) {
                if arrived || failed { finish() } else { confirmEnd = true }
            } label: {
                Text(verbatim: copy(arrived ? "common.done" : "guide.finish"))
                    .foregroundStyle(arrived ? Color.spectorSurface : Color.white)
                    .lineLimit(2).minimumScaleFactor(0.8)
                    .padding(.horizontal, 18).padding(.vertical, 6)
                    .frame(maxWidth: arrived ? CGFloat.infinity : nil, minHeight: 46)
                    .background(arrived ? Color.primary : Color(red: 0.84, green: 0.105, blue: 0.15), in: Capsule())
            }
            .accessibilityIdentifier("drive.end")
            .layoutPriority(1)
        }
        .font(.subheadline.bold()).buttonStyle(SpectorPressStyle())
        .dynamicTypeSize(...DynamicTypeSize.xxxLarge)
    }

    private var commandBar: some View {
        actions
            .frame(maxWidth: .infinity, alignment: .trailing)
            .padding(.horizontal, 14).padding(.vertical, 8)
            .background(Color.spectorSurface)
            .overlay(alignment: .top) { Divider() }
            .fixedSize(horizontal: false, vertical: true)
            .layoutPriority(1)
    }

    private func summary(_ display: AtlasDriveDisplay, now: Date, narrow: Bool, includeActions: Bool = true) -> some View {
        let stacked = narrow || typeSize >= .xxLarge || trip.state == .denied || arrived
        let row = stacked ? AnyLayout(VStackLayout(alignment: .leading, spacing: 12)) :
            AnyLayout(HStackLayout(spacing: 10))
        return VStack(alignment: .leading, spacing: 12) {
            estimate(display, now: now, narrow: narrow)
            if let fraction = display.fraction {
                ProgressView(value: fraction).tint(blue)
                    .accessibilityLabel(copy("atlas.route.progress"))
                    .accessibilityIdentifier("drive.progress")
            }
            if let gap = trip.path?.plan.endOffset, arrived || (display.active && gap > 5) {
                Text(verbatim: copy("guide.gap") + " · " + format.distance(gap))
                    .font(.footnote).foregroundStyle(.secondary)
            }
            if controller.voice == nil && !arrived {
                Text(verbatim: copy("guide.noVoice")).font(.footnote).foregroundStyle(.secondary)
            }
            if !arrived && (trip.closuresUnverified || input.traffic?.withdrawn == true) {
                Text(verbatim: copy("traffic.withdrawn")).font(.footnote.weight(.medium))
                    .accessibilityIdentifier("drive.unverified")
            }
            row {
                destination(display)
                if includeActions { actions.layoutPriority(1) }
            }
        }
        .padding(.horizontal, 18).padding(.top, 18).padding(.bottom, 14)
    }
}
