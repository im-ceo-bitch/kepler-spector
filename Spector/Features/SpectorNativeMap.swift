import SwiftUI
import UIKit
import CoreLocation
import MapLibre

struct SpectorMapMarker: Hashable {
    enum Kind: String, Hashable { case pickup, destination, vehicle, location }
    let point: GeoPoint
    let title: String
    var kind: Kind = .pickup
}

private final class SpectorPointAnnotation: MLNPointAnnotation {
    var kind: SpectorMapMarker.Kind = .pickup
}

struct SpectorMapCamera: Equatable {
    let center: GeoPoint
    let zoom: Double
    let revision: UUID
}

/// The only Spector Maps renderer. Its inputs contain public map resources and
/// display-only coordinates, not pairing credentials.
struct SpectorNativeMap: UIViewRepresentable {
    let styleURL: URL
    let camera: SpectorMapCamera
    var markers: [SpectorMapMarker] = []
    var route: [GeoPoint] = []
    var onCenter: (GeoPoint) -> Void = { _ in }
    var onMoving: (Bool) -> Void = { _ in }
    var onViewport: (GeoPoint, Double) -> Void = { _, _ in }
    var onStatus: (Bool) -> Void

    func makeCoordinator() -> Coordinator { Coordinator(parent: self) }
    func makeUIView(context: Context) -> MLNMapView {
        let view = MLNMapView(frame: .zero, styleURL: styleURL)
        view.delegate = context.coordinator
        view.setCenter(camera.center.coordinate, zoomLevel: camera.zoom, animated: false)
        context.coordinator.lastCamera = camera
        view.isPitchEnabled = false
        view.accessibilityIdentifier = "ride.map"
        return view
    }
    func updateUIView(_ view: MLNMapView, context: Context) {
        let coordinator = context.coordinator
        coordinator.parent = self
        if coordinator.lastCamera != camera {
            coordinator.lastCamera = camera
            view.setCenter(camera.center.coordinate, zoomLevel: camera.zoom, animated: false)
        }
        coordinator.updateOverlays(view)
    }

    static func dismantleUIView(_ uiView: MLNMapView, coordinator: Coordinator) {
        coordinator.active = false
        uiView.delegate = nil
    }

    final class Coordinator: NSObject, MLNMapViewDelegate {
        var active = true
        var parent: SpectorNativeMap
        var lastCamera: SpectorMapCamera?
        var lastMarkers: [SpectorMapMarker]?
        var lastRoute: [GeoPoint]?
        init(parent: SpectorNativeMap) { self.parent = parent }
        func updateOverlays(_ view: MLNMapView) {
            guard lastMarkers != parent.markers || lastRoute != parent.route else { return }
            lastMarkers = parent.markers; lastRoute = parent.route
            if let annotations = view.annotations { view.removeAnnotations(annotations) }
            var coordinates = parent.route.filter(\.isValid).map(\.coordinate)
            if coordinates.count >= 2 {
                let count = UInt(coordinates.count)
                let line = MLNPolyline(coordinates: &coordinates, count: count)
                view.addAnnotation(line)
            }
            for marker in parent.markers where marker.point.isValid {
                let annotation = SpectorPointAnnotation()
                annotation.kind = marker.kind
                annotation.coordinate = marker.point.coordinate
                annotation.title = marker.title
                view.addAnnotation(annotation)
            }
        }
        func mapView(_ mapView: MLNMapView, didFinishLoading style: MLNStyle) {
            lastMarkers = nil; lastRoute = nil
            updateOverlays(mapView)
        }
        func mapViewDidFinishRenderingMap(_ mapView: MLNMapView, fullyRendered: Bool) {
            guard fullyRendered else { return }
            DispatchQueue.main.async { [weak self] in
                guard let self, self.active else { return }
                self.parent.onStatus(true)
            }
        }
        func mapViewDidFailLoadingMap(_ mapView: MLNMapView, withError error: Error) {
            DispatchQueue.main.async { [weak self] in
                guard let self, self.active else { return }
                self.parent.onStatus(false)
            }
        }
        func mapView(_ mapView: MLNMapView, regionWillChangeAnimated animated: Bool) {
            DispatchQueue.main.async { [weak self] in
                guard let self, self.active else { return }
                self.parent.onMoving(true)
            }
        }
        func mapView(_ mapView: MLNMapView, regionDidChangeAnimated animated: Bool) {
            let point = GeoPoint(mapView.centerCoordinate)
            let zoom = mapView.zoomLevel
            DispatchQueue.main.async { [weak self] in
                guard let self, self.active else { return }
                self.parent.onViewport(point, zoom)
                self.parent.onCenter(point)
                self.parent.onMoving(false)
            }
        }
        func mapView(_ mapView: MLNMapView, strokeColorForShapeAnnotation annotation: MLNShape) -> UIColor { parent.styleURL.lastPathComponent.contains("-dark") ? .white : .black }
        func mapView(_ mapView: MLNMapView, lineWidthForPolylineAnnotation annotation: MLNPolyline) -> CGFloat { 5 }
        func mapView(_ mapView: MLNMapView, annotationCanShowCallout annotation: MLNAnnotation) -> Bool { true }
        func mapView(_ mapView: MLNMapView, imageFor annotation: MLNAnnotation) -> MLNAnnotationImage? {
            guard let marker = annotation as? SpectorPointAnnotation else { return nil }
            let reuse = "spector-" + marker.kind.rawValue
            if let saved = mapView.dequeueReusableAnnotationImage(withIdentifier: reuse) { return saved }
            let symbol: String
            let fill: UIColor
            switch marker.kind {
            case .pickup: symbol = "circle.inset.filled"; fill = .black
            case .destination: symbol = "flag.fill"; fill = .black
            case .vehicle: symbol = "car.fill"; fill = .black
            case .location: symbol = "location.fill"; fill = .systemBlue
            }
            let image = UIGraphicsImageRenderer(size: CGSize(width: 36, height: 36)).image { _ in
                UIColor.white.setFill()
                UIBezierPath(roundedRect: CGRect(x: 0, y: 0, width: 36, height: 36), cornerRadius: 14).fill()
                fill.setFill()
                UIBezierPath(roundedRect: CGRect(x: 2, y: 2, width: 32, height: 32), cornerRadius: 12).fill()
                if let glyph = UIImage(systemName: symbol, withConfiguration: UIImage.SymbolConfiguration(pointSize: 16, weight: .semibold)) {
                    glyph.withTintColor(.white, renderingMode: .alwaysOriginal).draw(in: CGRect(x: 9, y: 9, width: 18, height: 18))
                }
            }
            return MLNAnnotationImage(image: image, reuseIdentifier: reuse)
        }
    }
}

/// No silent MapKit fallback. A bad release or load failure is explicit and
/// retryable; existing map annotations are never presented as a route result.
struct SpectorMapSurface: View {
    let release: SpectorMapRelease
    let camera: SpectorMapCamera
    var markers: [SpectorMapMarker] = []
    var route: [GeoPoint] = []
    var onCenter: (GeoPoint) -> Void = { _ in }
    var onMoving: (Bool) -> Void = { _ in }
    var onAvailability: (Bool) -> Void = { _ in }
    @Environment(\.locale) private var locale
    @Environment(\.colorScheme) private var colorScheme
    @State private var loaded: Bool?
    @State private var visibleCenter: GeoPoint?
    @State private var attempt = UUID()
    @State private var lastViewport: SpectorMapCamera?
    @State private var preservedCamera: SpectorMapCamera?
    private var styleURL: URL { release.style(arabic: arabic, dark: colorScheme == .dark) }
    private var arabic: Bool { locale.language.languageCode?.identifier == "ar" }

    var body: some View {
        let rendererAttempt = attempt
        let rendererStyle = styleURL
        ZStack(alignment: .top) {
            Color.spectorSurface
            SpectorNativeMap(styleURL: rendererStyle, camera: preservedCamera ?? camera,
                             markers: markers, route: route, onCenter: { point in
                guard attempt == rendererAttempt, styleURL == rendererStyle, point.isValid else { return }
                if visibleCenter != point { visibleCenter = point }; onCenter(point)
            }, onMoving: { moving in
                guard attempt == rendererAttempt, styleURL == rendererStyle else { return }
                onMoving(moving)
            }, onViewport: { point, zoom in
                guard attempt == rendererAttempt, styleURL == rendererStyle, point.isValid, zoom.isFinite else { return }
                lastViewport = .init(center: point, zoom: release.displayZoom(zoom), revision: UUID())
            }) { value in
                guard attempt == rendererAttempt, styleURL == rendererStyle else { return }
                if loaded != value { loaded = value; onAvailability(value) }
            }
            .id("\(release.version)-\(attempt)")
            .opacity(loaded == false ? 0 : 1)
            .accessibilityHidden(loaded != true)
            .allowsHitTesting(loaded == true)
            if loaded != true {
                Color.spectorSurface.accessibilityHidden(true)
                VStack(spacing: 12) {
                    if loaded == nil { ProgressView() }
                    else {
                        Image(systemName: "map").font(.title2)
                        Text(verbatim: SpectorCopy.text("map.spectorUnavailable", locale: locale))
                            .font(.subheadline).multilineTextAlignment(.center)
                        Button(SpectorCopy.text("common.retry", locale: locale)) {
                            loaded = nil; visibleCenter = nil; onAvailability(false); attempt = UUID()
                        }.buttonStyle(.borderedProminent)
                    }
                }
                .padding(20)
                .background(Color.spectorSurface, in: SpectorDesign.card(SpectorDesign.Radius.card))
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
            if loaded == true {
                VStack(alignment: .leading, spacing: 3) {
                    Text(verbatim: release.manifest.attribution).font(.caption2)
                    if !release.contains(visibleCenter ?? camera.center) {
                        Text(verbatim: SpectorCopy.text("map.outsideCoverage", locale: locale)).font(.caption2)
                    }
                    if !release.labels_available {
                        Text(verbatim: SpectorCopy.text("map.labelsUnavailable", locale: locale)).font(.caption2)
                    }
                }
                .foregroundStyle(.primary).padding(7)
                .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 8))
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomLeading)
                .padding(8)
                .allowsHitTesting(false)
            }
        }
        .task(id: attempt) {
            // Some transport failures surface only as a missing render callback.
            try? await Task.sleep(for: .seconds(25))
            guard !Task.isCancelled, loaded == nil else { return }
            loaded = false; onAvailability(false)
        }
        .onChange(of: styleURL) { _, _ in
            preservedCamera = lastViewport
            loaded = nil; onAvailability(false); attempt = UUID()
        }
        .onChange(of: camera) { _, _ in preservedCamera = nil; lastViewport = nil }
    }
}

struct SpectorMapPreview: View {
    let origin: PassengerOrigin
    @Environment(\.locale) private var locale
    @State private var release: SpectorMapRelease?
    @State private var camera: SpectorMapCamera?
    @State private var failed = false
    @State private var retry = UUID()
    var body: some View {
        Group {
            if let release, let camera {
                SpectorMapSurface(release: release, camera: camera)
            } else if failed {
                VStack(spacing: 12) {
                    Text(verbatim: SpectorCopy.text("map.spectorUnavailable", locale: locale))
                    Button(SpectorCopy.text("common.retry", locale: locale)) { retry = UUID() }
                }.padding()
            } else { ProgressView() }
        }
        .navigationTitle(SpectorCopy.text("map.spectorPreview", locale: locale))
        .navigationBarTitleDisplayMode(.inline)
        .task(id: retry) {
            failed = false
            do {
                let found = try await SpectorMapRelease.discover(origin: origin)
                try Task.checkCancellation()
                release = found
                camera = .init(center: found.center, zoom: found.displayZoom(12), revision: UUID())
            } catch { if !Task.isCancelled { failed = true } }
        }
    }
}

/// Main passenger map in paired mode. It cannot call the Apple renderer.
@MainActor
struct ConnectedPassengerMap: View {
    @ObservedObject var store: TripStore
    @ObservedObject var viewport: RideViewport
    @ObservedObject var location: LocationProvider
    let release: SpectorMapRelease
    @Environment(\.locale) private var locale
    private var markers: [SpectorMapMarker] {
        var values: [SpectorMapMarker] = []
        if store.pickupConfirmed {
            values.append(.init(point: store.draft.pickup.point, title: SpectorCopy.text("map.pickup", locale: locale)))
        }
        if let destination = store.draft.destination {
            values.append(.init(point: destination.point, title: SpectorCopy.text("map.destination", locale: locale), kind: .destination))
        }
        if store.statusFreshness() == .current, let ride = store.ride, !ride.phase.isTerminal,
           let vehicle = ride.telemetry?.freshPoint(at: Date()) {
            values.append(.init(point: vehicle, title: SpectorCopy.text("active.vehicle", locale: locale), kind: .vehicle))
        }
        if let fix = location.freshLocation(), release.contains(GeoPoint(fix.coordinate)) {
            values.append(.init(point: GeoPoint(fix.coordinate), title: SpectorCopy.text("location.title", locale: locale), kind: .location))
        }
        return values
    }
    var body: some View {
        TimelineView(.periodic(from: .now, by: 15)) { _ in
            SpectorMapSurface(release: release, camera: viewport.nativeCamera, markers: markers,
                              route: store.route?.coordinates ?? [], onCenter: { point in
                let center = viewport.nativeCamera.center
                let moved = abs(point.latitude - center.latitude) > 0.0001 || abs(point.longitude - center.longitude) > 0.0001
                if moved && !viewport.nativeMoved { viewport.nativeMoved = true }
            })
        }
    }
}

/// Pin selection uses the same versioned map, then calls Spector reverse and
/// pickup evidence endpoints. A candidate is never accepted automatically.
@MainActor
struct SpectorPinPicker: View {
    let release: SpectorMapRelease
    let service: any PassengerMapService
    let pickup: Bool
    let onPick: (RidePlace) -> Void
    @Environment(\.locale) private var locale
    @Environment(\.dismiss) private var dismiss
    @State private var camera: SpectorMapCamera
    @State private var center: GeoPoint
    @State private var loaded = false
    @State private var mapMoving = false
    @State private var inspection: UUID?
    @State private var failed = false
    @State private var proposed: RidePlace?
    private var busy: Bool { inspection != nil }
    @State private var candidates: [RidePlace] = []
    init(release: SpectorMapRelease, service: any PassengerMapService, pickup: Bool,
         start: GeoPoint, onPick: @escaping (RidePlace) -> Void) {
        self.release = release; self.service = service; self.pickup = pickup; self.onPick = onPick
        let point = release.contains(start) ? start : release.center
        _center = State(initialValue: point)
        _camera = State(initialValue: .init(center: point, zoom: release.displayZoom(15), revision: UUID()))
    }
    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                SpectorMapSurface(release: release, camera: camera, onCenter: { point in
                    if center != point {
                        center = point
                        clearInspection()
                    }
                }, onMoving: { moving in
                    mapMoving = moving
                    if moving { clearInspection() }
                }, onAvailability: { value in
                    loaded = value
                    if !value { mapMoving = false; clearInspection() }
                })
                .overlay {
                    if loaded {
                        Image(systemName: "mappin.circle.fill").font(.system(size: 40))
                            .foregroundStyle(.black).background(.white, in: Circle()).offset(y: -20)
                            .allowsHitTesting(false).accessibilityHidden(true)
                    }
                }
                VStack(spacing: 10) {
                    if let proposed {
                        Text(verbatim: proposed.name).font(.headline).multilineTextAlignment(.center)
                        Text(verbatim: SpectorCopy.text("backend.pinEvidence", locale: locale))
                            .font(.caption).foregroundStyle(.secondary).multilineTextAlignment(.center)
                        if pickup && !candidates.isEmpty {
                            ScrollView {
                                VStack(spacing: 4) {
                                    ForEach(candidates) { candidate in
                                        Button { confirm(candidate) } label: {
                                            SpectorPlaceRow(icon: "mappin.circle", title: candidate.name,
                                                           detail: SpectorCopy.text("backend.candidate", locale: locale))
                                        }.buttonStyle(SpectorPressStyle()).disabled(!loaded || mapMoving)
                                    }
                                }
                            }.frame(maxHeight: 150)
                        }
                        SpectorPrimaryButton(title: "address.confirmPin", enabled: loaded && !mapMoving && release.contains(proposed.point)) { confirm(proposed) }
                    } else {
                        if failed { Text(verbatim: SpectorCopy.text("address.searchUnavailable", locale: locale)).font(.footnote) }
                        Text(verbatim: SpectorCopy.text("address.mapInstruction", locale: locale))
                            .font(.subheadline).foregroundStyle(.secondary)
                        SpectorPrimaryButton(title: "backend.inspectPin", busy: busy, enabled: loaded && !mapMoving && release.contains(center)) {
                            inspection = UUID()
                            failed = false
                        }
                    }
                }.padding(16).background(Color.spectorSurface)
            }
            .task(id: inspection) {
                guard let id = inspection else { return }
                await inspect(id)
            }
            .onDisappear { clearInspection() }
            .navigationTitle(SpectorCopy.text("address.mapPick", locale: locale))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button(SpectorCopy.text("common.close", locale: locale)) { dismiss() } } }
        }
    }
    private func clearInspection() {
        inspection = nil
        proposed = nil
        candidates = []
        failed = false
    }

    private func confirm(_ place: RidePlace) {
        guard loaded, !mapMoving, let proposed, proposed.point == center,
              release.contains(place.point), place == proposed || candidates.contains(place) else { return }
        onPick(place)
    }

    private func inspect(_ id: UUID) async {
        guard inspection == id, loaded, !mapMoving, release.contains(center) else {
            if inspection == id { inspection = nil }
            return
        }
        let point = center
        defer { if inspection == id { inspection = nil } }
        do {
            let place = try await service.reverse(point, language: locale.language.languageCode?.identifier ?? "en")
            let choices = pickup ? try await service.pickupCandidates(point) : []
            try Task.checkCancellation()
            guard inspection == id, point == center, loaded, !mapMoving, place.point == point else { return }
            proposed = place; candidates = choices.filter { release.contains($0.point) }
        } catch {
            if !Task.isCancelled, inspection == id, point == center { failed = true }
        }
    }
}
