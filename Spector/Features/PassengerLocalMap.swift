import SwiftUI

/// A lightweight passenger canvas. Only its style and renderer are replaced
/// on a day/night change. The sheet, trip and map choice belong to the parent.
@MainActor
struct PassengerLocalMap: View {
    let catalog: AtlasCatalog
    let region: AtlasCatalog.Region
    let camera: SpectorMapCamera
    let markers: [SpectorMapMarker]
    let route: [GeoPoint]
    let insets: UIEdgeInsets
    let viewport: (GeoPoint, Double) -> Void
    let alternative: () -> Void
    @Environment(\.locale) private var locale
    @Environment(\.accessibilityReduceMotion) private var reduced
    @State private var style: URL?
    @State private var lease: AtlasPackLease?
    @State private var attempt = UUID()
    @State private var ready: Bool?
    @State private var last: SpectorMapCamera?
    @State private var restored: SpectorMapCamera?
    var appearance = MapAppearance()

    private var language: String { locale.language.languageCode?.identifier ?? "en" }
    private var styleKey: String {
        [region.id, language, String(appearance.dark), String(appearance.driving),
         String(AtlasOfflineModel.shared.revision(region.id))].joined(separator: "/")
    }

    var body: some View {
        let token = attempt
        let current = restored.flatMap { $0.revision == camera.revision ? $0 : nil } ?? camera
        ZStack {
            Color.spectorSurface
            if let style, ready != false {
                SpectorNativeMap(styleURL: style, packLease: lease, camera: current, markers: markers,
                    route: route, viewportInsets: insets, onViewport: { point, zoom in
                        guard token == attempt, point.isValid, zoom.isFinite else { return }
                        last = .init(center: point, zoom: zoom, revision: current.revision)
                        viewport(point, zoom)
                    }, reduceMotion: reduced, atlasRegion: region, routeDark: appearance.dark,
                    onStatus: { loaded in
                        guard token == attempt, ready != false else { return }
                        ready = loaded
                    })
                    .id(token)
            }
            if ready != true {
                VStack(spacing: 8) {
                    if ready == false {
                        Text(verbatim: SpectorCopy.text("atlas.unavailable", locale: locale)).font(.subheadline)
                        HStack {
                            Button(SpectorCopy.text("common.retry", locale: locale), action: reset)
                            Button(SpectorCopy.text("handoff.open", locale: locale), action: alternative)
                        }.buttonStyle(.bordered)
                    } else {
                        ProgressView()
                    }
                }.padding(.top, insets.top).padding(.bottom, insets.bottom)
            }
        }
        .onChange(of: styleKey) { _, _ in reset() }
        .task(id: token) {
            do {
                let source = try await AtlasOfflineModel.shared.open(catalog, region: region)
                let url = try await source.renderStyle(region, language: language, dark: appearance.dark,
                                                       driving: appearance.driving)
                guard !Task.isCancelled, attempt == token else { return }
                lease = source.pack
                style = url
                try await Task.sleep(for: .seconds(20))
                guard attempt == token, ready == nil else { return }
                ready = false
            } catch {
                if !Task.isCancelled, attempt == token { ready = false }
            }
        }
    }

    private func reset() {
        restored = last
        style = nil
        ready = nil
        attempt = UUID()
    }
}
