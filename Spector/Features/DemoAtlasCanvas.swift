#if DEBUG
import SwiftUI

/// Only for isolated UI tests. Real passenger flows always use their release.
@MainActor
struct DemoAtlasCanvas: View {
    let camera: SpectorMapCamera
    var markers: [SpectorMapMarker] = []
    var route: [GeoPoint] = []
    var monitor: SpectorPinMonitor?
    var center: (GeoPoint?) -> Void = { _ in }
    var moved: () -> Void = {}
    @Environment(\.locale) private var locale
    @State private var style: URL?
    @State private var lease: AtlasPackLease?
    private var styleID: String {
        let offline = AtlasOfflineModel.shared
        return [camera.revision.uuidString, String(offline.revision("sa-riyadh-ruh")),
                String(offline.revision("uz-tashkent")), locale.identifier,
                String(appearance.dark), String(appearance.driving)].joined(separator: "-")
    }
    @State private var region: AtlasCatalog.Region?
    @State private var failed = false
    var appearance = MapAppearance()

    var body: some View {
        Group {
            if failed {
                Text(verbatim: SpectorCopy.text("map.spectorUnavailable", locale: locale))
            } else if let style, let region {
                SpectorNativeMap(styleURL: style, packLease: lease, camera: camera, markers: markers, route: route,
                    pinMonitor: monitor, onCenter: { center($0) }, onMoving: { if $0 { center(nil) } },
                    onViewport: { point, zoom in
                        if !point.represents(camera.center) || abs(camera.zoom - zoom) > 0.05 { moved() }
                    }, atlasRegion: region, routeDark: appearance.dark, onStatus: { failed = !$0 })
                    .id(style)
            } else { ProgressView() }
        }.task(id: styleID) {
            do {
                guard let root = AtlasCatalog.resourceDirectory else { throw AtlasFailure.unavailable }
                let catalog = try AtlasCatalog(root: root)
                guard let local = catalog.regions.first(where: { !$0.overview && $0.contains(camera.center) })
                else { throw AtlasFailure.unavailable }
                let selected = try await AtlasOfflineModel.shared.open(catalog, region: local)
                let url = try await selected.renderStyle(local, language: locale.language.languageCode?.identifier ?? "en",
                                                        dark: appearance.dark, driving: appearance.driving)
                try Task.checkCancellation()
                lease = selected.pack
                region = local
                style = url
                failed = false
            } catch { if !Task.isCancelled { failed = true; lease = nil; center(nil) } }
        }
    }
}

@MainActor
struct DemoAtlasPicker: View {
    let start: GeoPoint
    let onPick: (RidePlace) -> Void
    @Environment(\.locale) private var locale
    @Environment(\.dismiss) private var dismiss
    @State private var monitor = SpectorPinMonitor()
    @State private var revision = UUID()
    @State private var point: GeoPoint?

    var body: some View {
        NavigationStack {
            VStack {
                DemoAtlasCanvas(camera: .init(center: start, zoom: 16, revision: revision),
                                monitor: monitor, center: { point = $0 })
                .overlay {
                    Image(systemName: "mappin.circle.fill").font(.system(size: 40))
                        .background(.regularMaterial, in: Circle()).offset(y: -20).allowsHitTesting(false)
                }
                SpectorPrimaryButton(title: "address.confirmPin", enabled: point != nil) {
                    guard let point, monitor.isSettled(at: point) else { return }
                    let label = String(format: "%.5f, %.5f", point.latitude, point.longitude)
                    onPick(RidePlace(name: label, point: point))
                }.accessibilityIdentifier("address.confirmPin").padding()
            }
            .navigationTitle(SpectorCopy.text("address.mapPick", locale: locale))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(SpectorCopy.text("common.close", locale: locale)) { dismiss() }
                }
            }
        }
    }
}
#endif
