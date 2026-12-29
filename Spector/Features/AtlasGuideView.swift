import SwiftUI
import UIKit

@MainActor
struct AtlasGuideView: View {
    @StateObject private var controller: AtlasGuideController
    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var phase
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.openURL) private var openURL
    @EnvironmentObject private var preferences: AppPreferences
    @State private var camera: SpectorMapCamera
    @State private var following = true
    @State private var overview = false
    @State private var mapSize: CGSize = .zero
    @State private var confirmEnd = false
    @State private var style: URL?
    @State private var retry = UUID()
    @State private var renderer = UUID()
    @State private var loaded = false
    @State private var visible = false
    @State private var failed = false
    @State private var handoff: MapHandoff?
    @State private var showCredits = false
    private var appearance = MapAppearance()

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
    private var navigating: Bool { trip.state == .tracking && loaded && !trip.trafficExpired(at: Date()) }
    private var visiblePlan: AtlasRoutePlan? {
        if trip.state.failure || trip.state == .calculating || trip.state == .recalculating
            || trip.trafficExpired(at: Date()) { return nil }
        return trip.path?.plan
    }

    var body: some View { guide.mapHandoff($handoff) }

    private var guide: some View {
        GeometryReader { space in
            if space.size.width > space.size.height && space.size.height < 530 {
                HStack(spacing: 0) {
                    ScrollView {
                        VStack(spacing: 12) { instruction; summary }
                    }.frame(width: min(350, space.size.width * 0.45))
                    canvas
                }
            } else {
                VStack(spacing: 0) {
                    instruction.padding(.horizontal, 12).padding(.vertical, 8)
                    canvas
                    summary
                }
            }
        }
        .background(Color(uiColor: .systemBackground))
        .dynamicTypeSize(...DynamicTypeSize.accessibility2)
        .onAppear {
            visible = true
            if phase == .active && loaded { controller.activate() }
        }
        .task(id: styleKey) { await load() }
        .task {
            while !Task.isCancelled {
                do { try await Task.sleep(for: .seconds(1)) } catch { return }
                controller.tick(now: Date())
            }
        }
        .onChange(of: input.traffic?.revision) { _, _ in controller.trafficChanged() }
        .onChange(of: phase) { _, next in
            if visible && next == .active && loaded { controller.activate() }
            else { controller.deactivate() }
        }
        .onChange(of: trip.frame?.matched) { _, _ in if following { follow() } }
        .onChange(of: trip.current?.timestamp) { _, _ in
            if following { follow() }
        }
        .onChange(of: trip.path?.id) { _, _ in
            if overview { fit() } else if following { follow() }
        }
        .onDisappear { visible = false; controller.deactivate() }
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
        controller.deactivate()
        dismiss()
    }

    @ViewBuilder private var instruction: some View {
        HStack(spacing: 12) {
            if let step = trip.next, let distance = trip.distanceToNext, navigating {
                Image(systemName: symbol(step))
                    .font(.system(size: 36, weight: .semibold))
                    .environment(\.layoutDirection, .leftToRight)
                    .frame(width: 48).accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 2) {
                    Text(verbatim: format.distance(distance))
                        .font(.title.bold().monospacedDigit()).lineLimit(1).minimumScaleFactor(0.75)
                    Text(verbatim: controller.words.action(step))
                        .font(.headline).lineLimit(2).minimumScaleFactor(0.8)
                    if step.kind != .arrive, let road = step.road {
                        Text(verbatim: road).font(.subheadline).lineLimit(1).opacity(0.9)
                    }
                }
                .accessibilityElement(children: .combine)
                .accessibilityIdentifier("drive.instruction")
                Spacer(minLength: 0)
                if !controller.muted && controller.voice != nil {
                    Button(action: controller.repeatInstruction) {
                        Image(systemName: "speaker.wave.2.fill").frame(width: 44, height: 48)
                    }
                    .accessibilityLabel(copy("guide.repeat"))
                    .disabled(distance < 10)
                }
            } else {
                let blocked = trip.state == .noRoute && input.traffic?.snapshot?.closures.isEmpty == false
                let status = failed ? "guide.mapError" : (blocked ? "traffic.blocked" : "guide.state." + trip.state.rawValue)
                Image(systemName: arrived ? "flag.checkered" : (trip.state == .paused ? "pause.fill" :
                        (failed || trip.state.failure ? "exclamationmark.triangle" : "scope")))
                    .font(.title2.bold()).frame(width: 36).accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 4) {
                    Text(verbatim: copy(status)).font(.headline).accessibilityIdentifier("drive.status")
                    if controller.signalTimeout && !trip.state.failure && !arrived && !controller.manualPause {
                        Text(verbatim: copy("guide.noSignal")).font(.footnote)
                    } else if arrived {
                        Text(verbatim: copy("guide.roadEnd")).font(.subheadline)
                    }
                }
                Spacer(minLength: 0)
            }
        }
        .foregroundStyle(.white).buttonStyle(.plain)
        .padding(.horizontal, 14).padding(.vertical, 10)
        .frame(maxWidth: .infinity, minHeight: 76, alignment: .leading)
        .background(Color(red: 0.065, green: 0.17, blue: 0.26), in: RoundedRectangle(cornerRadius: 22, style: .continuous))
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

    // Draw travelled and remaining roads separately. The split uses the
    // projected point on a known segment, never an untrusted raw GPS fix.
    private var remaining: [GeoPoint] {
        guard let plan = visiblePlan else { return [] }
        guard !arrived else { return [] }
        guard navigating, let frame = trip.frame, let point = frame.matched,
              frame.vertex + 1 < plan.path.count else { return plan.path }
        let vertex = trip.remainingVertex
        guard vertex + 1 < plan.path.count else { return [] }
        if vertex != frame.vertex { return Array(plan.path[vertex...]) }
        return [point] + plan.path[(vertex + 1)...]
    }

    private func traffic(on path: [GeoPoint]) -> SpectorTrafficOverlay? {
        guard navigating, let plan = visiblePlan else { return nil }
        return input.traffic?.snapshot?.overlay(for: plan, from: trip.remainingVertex, path: path, at: Date())
    }

    private var markers: [SpectorMapMarker] {
        var marks = [SpectorMapMarker(point: input.destination.point, title: input.destination.title, kind: .destination)]
        if let point = trip.frame?.matched, !arrived {
            marks.append(.init(point: point, title: copy("location.title"), kind: following && trip.frame?.bearing != nil ? .navigator : .matchedFix))
        } else if let fix = trip.current, !arrived, trip.state != .uncertain, input.region.contains(fix.point) {
            marks.append(.init(point: fix.point, title: copy("nav.raw"), kind: .rawFix))
        }
        return marks
    }

    private var canvas: some View {
        ZStack {
            Color(uiColor: .secondarySystemBackground)
            if failed {
                VStack(spacing: 12) {
                    Button(copy("common.retry")) { retry = UUID() }.buttonStyle(.borderedProminent)
                    MapHandoffButton(target: .directions(nil, input.destination.point), pending: $handoff)
                        .buttonStyle(.bordered)
                }
            } else if let style {
                let attempt = renderer
                let road = remaining
                SpectorNativeMap(styleURL: style, packLease: input.catalog.pack, camera: camera, markers: markers, route: road,
                    traffic: traffic(on: road),
                    alternative: navigating ? (visiblePlan?.path ?? []) : [],
                    onViewport: { point, zoom in
                        if !following && !overview { saveViewport(point, zoom) }
                    }, reduceMotion: reduceMotion, atlasRegion: input.region,
                    atlasLanguage: input.language, routeDark: appearance.dark,
                    onGuideGesture: { following = false; overview = false },
                    onStatus: { ready in
                        guard visible, self.style == style, attempt == renderer, !failed else { return }
                        loaded = ready
                        failed = !ready
                        if ready && phase == .active { controller.activate() }
                        else { controller.deactivate() }
                    })
                    .id(style.absoluteString + attempt.uuidString)
                    .task {
                        do { try await Task.sleep(for: .seconds(25)) } catch { return }
                        if !loaded && !Task.isCancelled && self.style == style && renderer == attempt {
                            failed = true
                            controller.deactivate()
                        }
                    }
                if !loaded { ProgressView().controlSize(.large) }
            } else { ProgressView().controlSize(.large) }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .overlay(alignment: .topLeading) {
            if loaded && !arrived && !controller.manualPause && !trip.state.failure {
                speedBadge
                    .padding(12)
                    .allowsHitTesting(false)
            }
        }
        .overlay(alignment: .bottomTrailing) { if loaded { mapControls } }
        .overlay(alignment: .bottomLeading) {
            if loaded {
                Button { showCredits = true } label: {
                    Text(verbatim: input.catalog.preview ?
                         copy(input.catalog.installed(input.region) ? "offline.source" : "map.source.preview") + " · © OpenStreetMap · Overture"
                         : "© OpenStreetMap · Overture")
                        .font(.caption2).padding(.horizontal, 9).padding(.vertical, 6)
                        .background(.regularMaterial, in: Capsule())
                }.buttonStyle(.plain).padding(8)
            }
        }
        .background {
            GeometryReader { proxy in
                Color.clear.onChange(of: proxy.size, initial: true) { _, size in
                    mapSize = size
                    if overview { fit() }
                }
            }
        }
    }

    /// Fixed footprint for one, two or three digits and sensor loss. A
    /// neutral tile keeps this distinct from a posted speed-limit sign.
    private var speedBadge: some View {
        let reading = trip.speedKPH(at: Date())
        let number = reading?.formatted(.number.locale(input.locale))
        let unit = copy("guide.speedUnit")
        let spoken = number.map { $0 + " " + unit } ?? copy("guide.speedUnknown")
        return VStack(spacing: 0) {
            Text(verbatim: number ?? "—")
                .font(.system(.title, design: .rounded, weight: .bold).monospacedDigit())
                .minimumScaleFactor(0.65)
            Text(verbatim: unit)
                .font(.caption.weight(.semibold))
                .foregroundStyle(.secondary)
                .minimumScaleFactor(0.75)
        }
        .lineLimit(1)
        .dynamicTypeSize(...DynamicTypeSize.xxLarge)
        .frame(width: 62, height: 58)
        .padding(.horizontal, 4)
        .padding(.vertical, 3)
        .background(.thickMaterial, in: RoundedRectangle(cornerRadius: 17, style: .continuous))
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text(verbatim: copy("guide.currentSpeed")))
        .accessibilityValue(Text(verbatim: spoken))
        .accessibilityIdentifier("drive.gpsSpeed")
    }

    private var mapControls: some View {
        VStack(spacing: 0) {
            Menu {
                appearance.choices(overview: true)
                MapHandoffButton(target: .directions(nil, input.destination.point), pending: $handoff)
            } label: {
                Image(systemName: appearance.dark ? "moon.fill" : "sun.max.fill").frame(width: 48, height: 48)
            }.accessibilityLabel(copy("map.appearance"))
            if !arrived {
                Button(action: controller.toggleVoice) {
                    Image(systemName: controller.muted || controller.voice == nil ? "speaker.slash.fill" : "speaker.wave.2.fill")
                        .frame(width: 48, height: 48)
                }
                .disabled(controller.voice == nil)
                .accessibilityLabel(copy(controller.muted ? "guide.unmute" : "guide.mute"))
                .accessibilityIdentifier("drive.mute")
                Button {
                    if following { fit() }
                    else { following = true; overview = false; follow(force: true) }
                } label: {
                    Image(systemName: following ? "point.topleft.down.to.point.bottomright.curvepath" : "location.fill")
                        .frame(width: 48, height: 48)
                }.disabled(following ? visiblePlan == nil : (trip.current == nil || trip.state == .uncertain))
                    .accessibilityLabel(copy(following ? "guide.overview" : "guide.follow"))
                    .accessibilityIdentifier("drive.follow")
            }
        }
        .buttonStyle(.plain).font(.title3.weight(.medium))
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 20, style: .continuous))
        .padding(12)
    }

    private var trafficSource: String {
        guard navigating, let plan = visiblePlan, trip.trafficExpires != nil else { return copy("traffic.base") }
        if plan.hasTraffic(from: trip.remainingVertex) { return copy("traffic.test") }
        return copy(input.traffic?.snapshot?.closures.isEmpty == false ? "traffic.avoiding" : "traffic.base")
    }

    @ViewBuilder
    private func estimate(at now: Date) -> some View {
        if navigating, let estimate = trip.arrival(at: now),
           let clock = AtlasArrivalClock(regionID: input.region.id) {
            let arrival = clock.time(estimate.arrival, locale: input.locale)
            let context = clock.label(estimate.arrival, from: now, locale: input.locale)
            let interval = estimate.remainingSeconds < 60 ? copy("guide.underMinute")
                                                         : format.duration(estimate.remainingSeconds)
            let distance = format.distance(estimate.remainingMetres)
            let time = Text(verbatim: arrival).font(.title2.bold())
            let travel = Text(verbatim: interval + " · " + distance).font(.headline)
            VStack(alignment: .leading, spacing: 2) {
                ViewThatFits(in: .horizontal) {
                    HStack(alignment: .firstTextBaseline, spacing: 8) {
                        time.fixedSize()
                        Spacer(minLength: 0)
                        travel.fixedSize()
                    }
                    VStack(alignment: .leading, spacing: 2) {
                        time.lineLimit(1)
                        travel.lineLimit(2).minimumScaleFactor(0.8)
                    }
                }
                if let context {
                    Text(verbatim: context).font(.caption.weight(.medium)).foregroundStyle(.secondary)
                }
            }
            .monospacedDigit()
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(Text(verbatim: [copy("guide.arrival") + " " + arrival, context, interval, distance]
                .compactMap { $0 }.joined(separator: ", ")))
            .accessibilityIdentifier("drive.estimate")
        }
    }

    private var summary: some View {
        VStack(alignment: .leading, spacing: 7) {
            estimate(at: Date())
            HStack(spacing: 6) {
                Image(systemName: "flag.fill").font(.caption)
                Text(verbatim: input.destination.title).lineLimit(1)
                if let door = input.destination.doorNumber {
                    Text(verbatim: copy("journey.door") + " " + door.formatted(.number.locale(input.locale))).lineLimit(1)
                }
            }.font(.subheadline.weight(.medium))
            if let gap = trip.path?.plan.endOffset, arrived || (navigating && gap > 5) {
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
            if navigating {
                Text(verbatim: trafficSource).font(.caption).foregroundStyle(.secondary)
                    .accessibilityIdentifier("drive.traffic")
            }
            HStack {
                if !arrived {
                    if trip.state == .denied {
                        Button(copy("guide.settings")) {
                            if let url = URL(string: UIApplication.openSettingsURLString) { openURL(url) }
                        }
                    } else if loaded {
                        let restart = controller.manualPause || trip.state.failure || controller.signalTimeout
                        Button {
                            if restart { controller.retry() } else { controller.pause() }
                        } label: {
                            Label(copy(restart ? (controller.manualPause ? "guide.resume" : "common.retry") : "guide.pause"),
                                  systemImage: restart ? "play.fill" : "pause.fill")
                        }.accessibilityIdentifier("drive.pause")
                    }
                    Spacer(minLength: 4)
                }
                Button(role: arrived ? nil : .destructive) {
                    if arrived || !loaded { finish() } else { confirmEnd = true }
                } label: {
                    Text(verbatim: copy(arrived ? "common.done" : "guide.finish"))
                        .frame(maxWidth: arrived ? CGFloat.infinity : nil)
                }.buttonStyle(.borderedProminent).accessibilityIdentifier("drive.end")
            }.buttonStyle(.bordered).buttonBorderShape(.capsule).controlSize(.large)
                .lineLimit(1).minimumScaleFactor(0.8)
        }
        .padding(.horizontal, 16).padding(.vertical, 10)
    }

    @State private var lastViewport: SpectorMapCamera?
    private func saveViewport(_ point: GeoPoint, _ zoom: Double) {
        guard input.region.contains(point), zoom.isFinite else { return }
        lastViewport = .init(center: point, zoom: zoom, revision: UUID(), bearing: 0)
    }

    private func load() async {
        let key = styleKey
        if !following && !overview, let lastViewport { camera = lastViewport }
        renderer = UUID()
        style = nil
        failed = false
        loaded = false
        do {
            let url = try await input.catalog.renderStyle(input.region, language: input.language,
                                                           dark: appearance.dark, driving: true)
            try Task.checkCancellation()
            guard styleKey == key else { return }
            style = url
        } catch {
            guard !Task.isCancelled, key == styleKey else { return }
            failed = true
            controller.deactivate()
        }
    }

    private func fit() {
        guard let plan = visiblePlan, let frame = AtlasJourney.viewport(
            paths: [plan.path, [input.destination.point]], width: Double(mapSize.width),
            height: Double(mapSize.height)) else { return }
        following = false
        overview = true
        camera = .init(center: frame.center, zoom: max(Double(input.region.minzoom), frame.zoom), revision: UUID(), bearing: 0)
    }

    private func follow(force: Bool = false) {
        guard trip.state != .uncertain, let point = trip.frame?.matched ?? trip.current?.point, input.region.contains(point) else { return }
        let speed = trip.liveSpeed(at: Date())
        let last = camera.bearing ?? 0
        let course = trip.frame?.bearing ?? last
        let difference = abs(course - last)
        let bearing = min(difference, 360 - difference) < 4 && !force ? last : course
        let close = (trip.distanceToNext ?? 1_000) < (camera.zoom == 17.2 ? 200 : 150)
        // Keep the previous scale across a transient loss of speed instead
        // of zooming in and out while the car is still moving.
        let fast = speed.map { $0 > (camera.zoom == 15.8 ? 18 : 23) } ?? (camera.zoom == 15.8)
        let zoom = close ? 17.2 : (fast ? 15.8 : 16.6)
        guard force || camera.center != point || camera.zoom != zoom || camera.bearing != bearing else { return }
        camera = .init(center: point, zoom: zoom, revision: UUID(), bearing: bearing)
    }
}
