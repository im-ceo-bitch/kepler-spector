import SwiftUI
import CoreLocation

/// Isolated from navigation preview and ride booking. The view deliberately
/// has no action to share or copy raw coordinates.
@MainActor
struct FieldCaptureView: View {
    let region: AtlasCatalog.Region
    let style: URL?
    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var phase
    @Environment(\.locale) private var locale
    @StateObject private var recorder = FieldRecorder()
    @State private var consent = false
    @State private var erasing = false
    @State private var index = 0

    private func copy(_ key: String) -> String { SpectorCopy.text(key, locale: locale) }

    var body: some View {
        NavigationStack {
            List {
                Section {
                    Label(copy("atlas." + region.id), systemImage: "map")
                    Text(verbatim: copy("field.safety")).font(.subheadline.weight(.medium))
                }
                if let status = recorder.status {
                    Section { Label(copy(status), systemImage: "exclamationmark.triangle") }
                }
                if recorder.active { transport }
                else if !recorder.hasArchive { start }
                if recorder.hasArchive { archive }
            }
            .navigationTitle(copy("field.title"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(copy("common.close")) { recorder.stop(); dismiss() }
                }
            }
            .confirmationDialog(copy("field.confirm"), isPresented: $erasing, titleVisibility: .visible) {
                Button(copy("field.erase"), role: .destructive) {
                    recorder.erase()
                    consent = false
                    index = 0
                }
            }
        }
        .onAppear { recorder.refresh() }
        .onDisappear { recorder.stop() }
        .onChange(of: phase) { _, value in
            if value != .active { recorder.inactive(); index = 0; consent = false }
            else { recorder.refresh() }
        }
        .task {
            while !Task.isCancelled {
                do { try await Task.sleep(for: .seconds(60)) } catch { return }
                if phase == .active && !recorder.active && recorder.hasArchive { recorder.refresh() }
            }
        }
        .privacySensitive()
    }

    @ViewBuilder private var start: some View {
        Section {
            Text(verbatim: copy("field.policy")).font(.subheadline)
            Text(verbatim: copy("field.retention")).font(.caption).foregroundStyle(.secondary)
            if recorder.authorization == .notDetermined {
                Button(copy("field.permission")) { recorder.requestPermission() }
                    .accessibilityIdentifier("field.permission")
            } else if !recorder.permitted {
                Text(verbatim: copy("field.denied"))
            }
            Toggle(copy("field.consent"), isOn: $consent).accessibilityIdentifier("field.consent")
            SpectorPrimaryButton(title: "field.start", enabled: recorder.permitted && consent) {
                recorder.start(region, consent: consent, language: locale.identifier)
                consent = false
            }.accessibilityIdentifier("field.start")
        }
    }

    private var transport: some View {
        Section {
            if recorder.mode == .recording {
                Label(copy("field.recording"), systemImage: "record.circle.fill").foregroundStyle(.red)
                Button(copy("nav.pause")) { recorder.pause() }
            } else {
                Label(copy("field.paused"), systemImage: "pause.circle")
                Button(copy("field.resume")) { recorder.resume() }.disabled(!recorder.permitted)
            }
            LabeledContent(copy("field.samples"), value: String(recorder.samples))
            Button(copy("field.stop")) { recorder.stop() }.accessibilityIdentifier("field.stop")
        }
    }

    private var archive: some View {
        Section {
            if let saved = recorder.saved {
                Label(copy("atlas." + saved.region), systemImage: "lock.fill")
                Text(saved.started, format: .dateTime.day().month().hour().minute()).font(.caption)
                if !recorder.active {
                    if recorder.review.isEmpty {
                        Button(copy("field.review")) { index = 0; recorder.inspect() }
                    } else {
                        LabeledContent(copy("field.samples"), value: String(recorder.samples))
                        if let last = recorder.review.last, ![FieldJournal.Event.stop, .revoked, .limit].contains(last.event) {
                            Text(verbatim: copy("field.incomplete")).foregroundStyle(.orange)
                        }
                        if saved.region == region.id && saved.map == region.archive_sha256 && saved.graph == region.graph_sha256 {
                            if phase == .active, recorder.review.indices.contains(index) { timeline(recorder.review[index]) }
                        } else { Text(verbatim: copy("field.region")) }
                    }
                }
            }
            Button(copy("field.erase"), role: .destructive) { erasing = true }
                .accessibilityIdentifier("field.erase")
        } header: {
            Text(verbatim: copy("field.archive"))
        } footer: {
            Text(verbatim: copy("field.retention"))
        }
    }

    @ViewBuilder private func timeline(_ event: FieldJournal.Record) -> some View {
        if recorder.review.count > 1 {
            Slider(value: Binding(get: { Double(index) }, set: { index = Int($0.rounded()) }),
                   in: 0...Double(recorder.review.count - 1), step: 1)
                .accessibilityLabel(copy("nav.timeline"))
        }
        HStack {
            Text(verbatim: copy("field.event." + event.event.rawValue))
            Spacer()
            Text(verbatim: String(format: "%02d:%02d", event.elapsedMS / 60000, event.elapsedMS / 1000 % 60))
                .monospacedDigit().environment(\.layoutDirection, .leftToRight)
        }
        if let observation = event.observation {
            if observation.stale || observation.horizontal_m == nil || observation.reducedPrecision {
                Text(verbatim: copy("field.uncertain")).font(.caption).foregroundStyle(.orange)
            }
            if observation.simulated == true {
                Text(verbatim: copy("field.simulated")).font(.caption).foregroundStyle(.orange)
            }
            if let radius = observation.horizontal_m {
                Text(verbatim: "± " + String(format: "%.1f", radius) + " " + copy("nav.m"))
            }
            if let style, region.contains(observation.point) {
                FieldReviewMap(style: style, region: region, observation: observation, revision: event.id)
                    .frame(height: 210)
            }
        }
    }
}

@MainActor
private struct FieldReviewMap: View {
    let style: URL
    let region: AtlasCatalog.Region
    let observation: FieldJournal.Observation
    let revision: UUID
    @Environment(\.locale) private var locale
    @State private var failed = false

    var body: some View {
        if failed {
            Text(verbatim: SpectorCopy.text("atlas.unavailable", locale: locale))
        } else {
            SpectorNativeMap(styleURL: style, camera: .init(center: observation.point, zoom: 16, revision: revision),
                             markers: [.init(point: observation.point, title: SpectorCopy.text("nav.raw", locale: locale), kind: .rawFix)],
                             reduceMotion: true, atlasRegion: region,
                             routeDark: style.lastPathComponent.contains("-dark"), onStatus: { ok in failed = !ok })
                .overlay(alignment: .bottomLeading) {
                    Text(verbatim: "© OpenStreetMap · Overture").font(.caption2).padding(5).background(.regularMaterial)
                }
        }
    }
}
