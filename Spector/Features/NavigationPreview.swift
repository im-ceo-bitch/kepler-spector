import SwiftUI
import AVFoundation

@MainActor
struct NavigationPreview: View {
    let region: AtlasCatalog.Region
    let style: URL
    @Environment(\.locale) private var locale
    @Environment(\.dismiss) private var dismiss
    @State private var clips = [NavigationReplay]()
    @State private var failed = false
    @State private var selected = 0

    private func copy(_ key: String) -> String { SpectorCopy.text(key, locale: locale) }

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 12) {
                Text(verbatim: copy("nav.title")).font(.headline)
                Spacer()
                if !clips.isEmpty {
                    Menu {
                        ForEach(clips.indices, id: \.self) { i in
                            Button { selected = i } label: {
                                Label(copy("nav.scenario." + clips[i].id.rawValue), systemImage: i == selected ? "checkmark" : "road.lanes")
                            }
                        }
                    } label: {
                        Label(copy("nav.scenario." + clips[selected].id.rawValue), systemImage: "chevron.down")
                            .font(.subheadline.weight(.semibold))
                    }.accessibilityIdentifier("nav.scenario")
                }
                Button { dismiss() } label: { Image(systemName: "xmark.circle.fill").font(.title2) }
                    .accessibilityLabel(copy("common.close")).accessibilityIdentifier("nav.close")
            }.padding(.horizontal).frame(minHeight: 48)
            Text(verbatim: copy("nav.warning")).font(.caption.weight(.medium))
                .padding(.horizontal, 12).padding(.vertical, 7).frame(maxWidth: .infinity)
                .background(.orange.opacity(0.16))
            if failed {
                ContentUnavailableView(copy("nav.failure"), systemImage: "exclamationmark.triangle")
            } else if clips.indices.contains(selected) {
                NavigationPlayer(region: region, style: style, trip: clips[selected]).id(selected)
            } else { Spacer(); ProgressView(); Spacer() }
        }
        .background(Color.spectorSurface)
        .task {
            do {
                let area = region
                let parsed = try await Task.detached(priority: .userInitiated) {
                    try NavigationReplay.load(region: area)
                }.value
                try Task.checkCancellation()
                selected = parsed.firstIndex(where: { $0.id == .city }) ?? 0
                clips = parsed
            } catch { if !Task.isCancelled { failed = true } }
        }
    }
}

@MainActor
private struct NavigationPlayer: View {
    let region: AtlasCatalog.Region
    let style: URL
    let trip: NavigationReplay
    @Environment(\.locale) private var locale
    @Environment(\.scenePhase) private var phase
    @State private var cursor = 0
    @State private var playing = false
    @State private var following = true
    @State private var failed = false
    @State private var ready = false
    @State private var camera: SpectorMapCamera?
    @State private var zoom: Double = 16
    @State private var speech = AVSpeechSynthesizer()
    @State private var alternative = false
    @State private var endpointReview = false
    @State private var route = [GeoPoint]()

    private var frame: NavigationReplay.Frame { trip.frames[cursor] }
    private var plan: NavigationReplay.Plan { trip.routes[frame.route] }
    private var next: NavigationReplay.Step? { trip.preview(at: cursor) }
    private var atEnd: Bool { cursor == trip.frames.count - 1 }
    private var center: GeoPoint { frame.matched?.point ?? frame.raw.point }
    private var markers: [SpectorMapMarker] {
        guard !alternative else { return [] }
        var values = [SpectorMapMarker(point: frame.raw.point, title: copy("nav.raw"), kind: .rawFix)]
        if let matched = frame.matched {
            values.append(.init(point: matched.point, title: copy("nav.matched"), kind: .matchedFix))
        }
        return values
    }
    private func copy(_ key: String) -> String { SpectorCopy.text(key, locale: locale) }
    private func metres(_ n: Double) -> String { "\(Int(n.rounded())) " + copy("nav.m") }
    private func duration(_ n: Double) -> String { "\(Int(ceil(n / 60))) " + copy("common.min") }

    var body: some View {
        VStack(spacing: 0) {
            if failed {
                ContentUnavailableView(copy("nav.failure"), systemImage: "exclamationmark.triangle")
            } else {
                canvas
                VStack(spacing: 6) {
                    details
                    if !alternative {
                        Slider(value: Binding(get: { Double(cursor) }, set: { seek(Int($0.rounded())) }),
                               in: 0...Double(trip.frames.count - 1), step: 1)
                            .accessibilityLabel(copy("nav.timeline")).accessibilityIdentifier("nav.timeline")
                        controls
                    }
                }
                .padding(.horizontal, 16).padding(.vertical, 10).disabled(!ready)
            }
        }
        .onAppear { route = plan.geometry.map(\.point); recenter() }
        .onChange(of: frame.route) { _, _ in route = plan.geometry.map(\.point) }
        .sheet(isPresented: $endpointReview) {
            NavigationEndpointReview(region: region, style: style, trip: trip)
        }
        .onDisappear { pause() }
        .onChange(of: phase) { _, value in if value != .active { pause() } }
        .task(id: playing) {
            guard playing else { return }
            while playing && !atEnd && phase == .active {
                let interval = trip.frames[cursor + 1].t_ms - frame.t_ms
                do { try await Task.sleep(for: .milliseconds(frame.state == .rerouted || frame.state == .off_route ? 1400 : min(1400, max(80, interval / 4)))) }
                catch { return }
                guard !Task.isCancelled, playing, phase == .active, !atEnd else { return }
                cursor += 1
                if following { recenter() }
            }
            if !Task.isCancelled { playing = false }
        }
    }

    private var canvas: some View {
        ZStack(alignment: .bottom) {
            if let camera {
                SpectorNativeMap(styleURL: style, camera: camera, markers: markers, route: route,
                                 onViewport: { _, level in if !alternative { zoom = level } },
                                 reduceMotion: true, atlasRegion: region,
                                 routeDark: style.lastPathComponent.contains("-dark"), onStatus: { ok in
                    ready = ok
                    if !ok { pause(); failed = true }
                })
            }
            if !ready { ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity) }
            HStack {
                Text(verbatim: "© OpenStreetMap · Overture").font(.caption2).lineLimit(2).minimumScaleFactor(0.8)
                    .padding(6).background(.regularMaterial, in: Capsule())
                Spacer()
                if !alternative {
                    Menu {
                        if let deviation = trip.frames.firstIndex(where: { $0.state == .deviating }) {
                            Button(copy("nav.jump.deviation")) { following = true; seek(deviation) }
                        }
                        if let update = trip.frames.firstIndex(where: { $0.state == .rerouted }) {
                            Button(copy("nav.jump.reroute")) { following = true; seek(update) }
                        }
                        if let cue = trip.frames.indices.first(where: { $0 > cursor && trip.frames[$0].cue != nil }) {
                            Button(copy("nav.jump.cue")) { following = true; seek(cue) }
                        }
                        Button(copy("nav.jump.end")) { following = true; seek(trip.frames.count - 1) }
                    } label: {
                        Image(systemName: "list.bullet")
                            .frame(width: 44, height: 44).background(.regularMaterial, in: Circle())
                    }.accessibilityLabel(copy("nav.jump")).accessibilityIdentifier("nav.jump")
                    Button { pause(); endpointReview = true } label: {
                        Image(systemName: "mappin.and.ellipse")
                            .frame(width: 44, height: 44).background(.regularMaterial, in: Circle())
                    }.accessibilityLabel(copy("nav.endpoints")).accessibilityIdentifier("nav.endpoints")
                    Button {
                        following.toggle()
                        if following { recenter() }
                    } label: {
                        Image(systemName: following ? "location.fill" : "location")
                            .frame(width: 44, height: 44).background(.regularMaterial, in: Circle())
                    }.accessibilityLabel(copy(following ? "nav.unfollow" : "nav.follow"))
                }
            }.padding(10)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    @ViewBuilder private var details: some View {
        if alternative, let other = plan.alternative {
            Text(verbatim: copy("nav.alternative")).font(.headline)
            Text(verbatim: metres(other.distance_m) + " · " + copy("nav.static") + " " + duration(other.duration_s))
                .font(.subheadline)
            Button(copy("nav.back")) { alternative = false; route = plan.geometry.map(\.point); following = true; recenter() }
                .buttonStyle(.bordered)
        } else {
            HStack {
                Label(copy("nav.raw"), systemImage: "circle").foregroundStyle(.orange)
                if frame.matched != nil {
                    Label(copy("nav.matched"), systemImage: "circle.fill").foregroundStyle(.blue)
                    Text(verbatim: copy("nav.score") + " " + String(format: "%.2f", frame.confidence))
                }
                Spacer()
                Text(verbatim: "\(cursor + 1)/\(trip.frames.count)").monospacedDigit()
            }.font(.caption)
            HStack {
                Text(verbatim: copy("nav.state." + frame.state.rawValue)).font(.subheadline.bold())
                    .accessibilityIdentifier("nav.state")
                Spacer()
                if let _ = plan.alternative {
                    Button(copy("nav.alternative")) { showAlternative() }.font(.caption.weight(.semibold))
                }
            }
            HStack {
                if let next, let distance = frame.to_next_m {
                    VStack(alignment: .leading, spacing: 2) {
                        if let cue = frame.cue {
                            Text(verbatim: copy("nav.cue." + cue.rawValue)).font(.caption.bold()).foregroundStyle(.blue)
                        }
                        Text(verbatim: copy("nav.move." + next.kind.rawValue) + " · " + metres(distance))
                            .font(.headline)
                        if let name = next.road, !name.isEmpty {
                            Text(verbatim: name).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                        }
                    }
                    Spacer()
                    Button { speak(next, distance) } label: { Image(systemName: "speaker.wave.2.fill").frame(width: 44, height: 44) }
                        .accessibilityLabel(copy("nav.voice")).accessibilityIdentifier("nav.voice")
                } else {
                    Text(verbatim: copy(frame.state == .arrived ? "nav.end" : "nav.withheld"))
                        .font(.subheadline).foregroundStyle(.secondary)
                    Spacer()
                }
            }.frame(minHeight: 42)
            if frame.state.permitsPreview && frame.matched != nil {
                Text(verbatim: metres(frame.remaining_m) + " · " + copy("nav.static") + " " + duration(frame.remaining_s))
                    .font(.caption).frame(maxWidth: .infinity, alignment: .leading)
            }
        }
    }

    private var controls: some View {
        HStack {
            playerButton("stop.fill", "nav.stop") { seek(0) }
            Spacer()
            playerButton("backward.end.fill", "nav.previous") { seek(cursor - 1) }.disabled(cursor == 0)
            Spacer()
            playerButton(playing ? "pause.fill" : "play.fill", playing ? "nav.pause" : "nav.play") {
                if playing { pause() }
                else {
                    if atEnd { seek(0) }
                    speech.stopSpeaking(at: .immediate)
                    playing = true
                }
            }
            .background(.primary.opacity(0.1), in: Circle())
            Spacer()
            playerButton("forward.end.fill", "nav.next") { seek(cursor + 1) }.disabled(atEnd)
            Spacer()
            Text(verbatim: String(format: "%02d:%02d", frame.t_ms / 60000, frame.t_ms / 1000 % 60))
                .font(.caption.monospacedDigit()).environment(\.layoutDirection, .leftToRight)
        }.font(.title3)
    }

    private func playerButton(_ icon: String, _ key: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: icon).frame(width: 44, height: 44)
        }.accessibilityLabel(copy(key)).accessibilityIdentifier(key)
    }

    private func pause() { playing = false; speech.stopSpeaking(at: .immediate) }

    private func seek(_ index: Int) {
        pause()
        cursor = min(max(index, 0), trip.frames.count - 1)
        if following { recenter() }
    }

    private func recenter() { camera = .init(center: center, zoom: zoom, revision: UUID()) }

    private func showAlternative() {
        guard let other = plan.alternative else { return }
        pause()
        alternative = true
        let points = other.geometry.map(\.point)
        route = points
        let x = points.map(\.longitude), y = points.map(\.latitude)
        guard let x0 = x.min(), let x1 = x.max(), let y0 = y.min(), let y1 = y.max() else { return }
        let middle = GeoPoint(latitude: (y0 + y1) / 2, longitude: (x0 + x1) / 2)
        let extent = max(0.001, x1 - x0, (y1 - y0) / cos(middle.latitude * .pi / 180))
        let level = max(Double(region.minzoom), min(17, log2(170 / extent)))
        camera = .init(center: middle, zoom: level, revision: UUID())
    }

    /// Opt-in one-shot voice samples only, with explicit simulation prefix.
    /// Never speak untrusted road strings, device positions or live instructions.
    private func speak(_ step: NavigationReplay.Step, _ distance: Double) {
        pause()
        guard phase == .active, ready, frame.state.permitsPreview, !alternative else { return }
        let cue = frame.cue.map { copy("nav.cue." + $0.rawValue) + ". " } ?? ""
        let phrase = copy("nav.title") + ". " + cue + copy("nav.move." + step.kind.rawValue) + ". " + metres(distance)
        let utterance = AVSpeechUtterance(string: phrase)
        let languages = ["ar": "ar-SA", "ru": "ru-RU", "en": "en-US"]
        let lang = locale.language.languageCode?.identifier ?? "en"
        guard let voice = AVSpeechSynthesisVoice(language: languages[lang] ?? "en-US") else { return }
        utterance.voice = voice
        speech.speak(utterance)
    }
}

/// Compare the original request and its road projection. The displacement is
/// not a pedestrian route and no stopping permit is inferred.
@MainActor
private struct NavigationEndpointReview: View {
    let region: AtlasCatalog.Region
    let style: URL
    let trip: NavigationReplay
    @Environment(\.locale) private var locale
    @Environment(\.dismiss) private var dismiss
    @State private var pickup = true
    @State private var failed = false
    @State private var revision = UUID()
    private var plan: NavigationReplay.Plan { trip.routes[0] }
    private var endpoint: NavigationReplay.Endpoint { pickup ? plan.pickup : plan.dropoff }
    private var selected: GeoPoint { pickup ? trip.origin.point : trip.destination.point }
    private var projected: GeoPoint { plan.geometry[pickup ? 0 : plan.geometry.count - 1].point }
    private var distance: Double { pickup ? plan.origin_offset_m : plan.destination_offset_m }
    private var camera: SpectorMapCamera {
        let point = GeoPoint(latitude: (selected.latitude + projected.latitude) / 2,
                             longitude: (selected.longitude + projected.longitude) / 2)
        return SpectorMapCamera(center: point, zoom: distance > 45 ? 16.8 : 18, revision: revision)
    }
    private func copy(_ key: String) -> String { SpectorCopy.text(key, locale: locale) }
    var body: some View {
        NavigationStack {
            VStack(alignment: .leading, spacing: 12) {
                Picker(copy("nav.endpoints"), selection: $pickup) {
                    Text(verbatim: copy("nav.pickup")).tag(true)
                    Text(verbatim: copy("nav.dropoff")).tag(false)
                }.pickerStyle(.segmented).onChange(of: pickup) { _, _ in revision = UUID() }
                if failed {
                    Text(verbatim: copy("atlas.unavailable"))
                } else {
                    SpectorNativeMap(styleURL: style, camera: camera, markers: [
                        .init(point: selected, title: copy("nav.request"), kind: .rawFix),
                        .init(point: projected, title: copy("nav.projection"), kind: .matchedFix)
                    ], route: plan.geometry.map(\.point), reduceMotion: true, atlasRegion: region,
                        routeDark: style.lastPathComponent.contains("-dark"),
                        onStatus: { ok in failed = !ok })
                    .overlay(alignment: .bottomLeading) {
                        Text(verbatim: "© OpenStreetMap · Overture").font(.caption2).padding(5).background(.regularMaterial)
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .clipShape(RoundedRectangle(cornerRadius: 16))
                }
                HStack {
                    Label(copy("nav.request"), systemImage: "circle").foregroundStyle(.orange)
                    Label(copy("nav.projection"), systemImage: "circle.fill").foregroundStyle(.blue)
                }.font(.caption)
                LabeledContent(copy("nav.offset"), value: String(format: "%.1f ", distance) + copy("nav.m"))
                LabeledContent(copy("nav.side"), value: copy("nav.side." + endpoint.side.rawValue))
                Text(verbatim: copy("nav.review." + endpoint.review.rawValue)).font(.headline)
                Text(verbatim: copy("nav.stopWarning")).font(.subheadline).foregroundStyle(.secondary)
            }
            .padding()
            .navigationTitle(copy("nav.endpoints")).navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button(copy("common.close")) { dismiss() } }
            }
        }
    }
}
