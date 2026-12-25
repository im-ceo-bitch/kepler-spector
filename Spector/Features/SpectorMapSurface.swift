import CoreLocation
import MapLibre
import SwiftUI

struct SpectorMapCamera: Equatable {
    let id = UUID()
    let center: GeoPoint
    let zoom: Double
    var fit: [GeoPoint] = []
}

struct SpectorMapMarker: Equatable {
    let place: GeoPoint
    let title: String
}

@MainActor
struct SpectorMapSurface: View {
    let service: PassengerRideService
    let camera: SpectorMapCamera
    var geometry: [GeoPoint] = []
    var markers: [SpectorMapMarker] = []
    var onCenter: ((GeoPoint) -> Void)?
    @Environment(\.locale) private var locale
    @Environment(\.colorScheme) private var scheme
    @State private var load: Load = .loading
    @State private var attempt = 0

    enum Load { case loading, ready, failed }

    var body: some View {
        let language = locale.language.languageCode?.identifier == "ar" ? "ar" : "en"
        let style = service.client.endpoint("maps/\(service.session.map.version)/style-\(language).json")
        NativeSpectorMap(styleURL: style, camera: camera, geometry: geometry,
                         markers: markers, dark: scheme == .dark, onCenter: onCenter) {
            load = $0
        }
        .id(attempt)
        .background(Color.spectorSurface)
        .overlay {
            switch load {
            case .loading:
                ProgressView("backend.loadingMap")
                    .padding(14).background(.regularMaterial, in: RoundedRectangle(cornerRadius: 16))
                    .allowsHitTesting(false)
            case .ready:
                EmptyView()
            case .failed:
                VStack(spacing: 8) {
                    Text("backend.mapUnavailable").font(.subheadline.weight(.semibold))
                    Button("backend.retryMap") {
                        load = .loading
                        attempt += 1
                    }
                }
                .multilineTextAlignment(.center)
                .padding(14).background(.regularMaterial, in: RoundedRectangle(cornerRadius: 16))
            }
        }
        .task(id: attempt) {
            do {
                try await Task.sleep(for: .seconds(22))
                if load == .loading { load = .failed }
            } catch {}
        }
        .accessibilityIdentifier("ride.spectorMap")
    }
}

private struct NativeSpectorMap: UIViewRepresentable {
    let styleURL: URL
    let camera: SpectorMapCamera
    let geometry: [GeoPoint]
    let markers: [SpectorMapMarker]
    let dark: Bool
    let onCenter: ((GeoPoint) -> Void)?
    let onLoad: (SpectorMapSurface.Load) -> Void

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    func makeUIView(context: Context) -> MLNMapView {
        let map = MLNMapView(frame: .zero, styleURL: styleURL)
        map.delegate = context.coordinator
        map.isRotateEnabled = false
        map.isPitchEnabled = false
        return map
    }

    func updateUIView(_ map: MLNMapView, context: Context) {
        let coordinator = context.coordinator
        coordinator.parent = self
        if map.styleURL != styleURL {
            map.styleURL = styleURL
        }
        if let style = map.style { coordinator.applyAppearance(style) }
        if coordinator.lastCamera != camera {
            coordinator.lastCamera = camera
            map.setCenter(camera.center.coordinate, zoomLevel: camera.zoom, animated: false)
            if let first = camera.fit.first, camera.fit.count > 1 {
                var south = first.latitude, north = first.latitude
                var west = first.longitude, east = first.longitude
                for point in camera.fit {
                    south = min(south, point.latitude)
                    north = max(north, point.latitude)
                    west = min(west, point.longitude)
                    east = max(east, point.longitude)
                }
                let bounds = MLNCoordinateBounds(sw: .init(latitude: south, longitude: west),
                                                ne: .init(latitude: north, longitude: east))
                map.setVisibleCoordinateBounds(bounds, edgePadding: .init(top: 135, left: 34, bottom: 115, right: 34),
                                               animated: false, completionHandler: nil)
            }
        }
        coordinator.updateAnnotations(map)
    }

    @MainActor
    final class Coordinator: NSObject, @preconcurrency MLNMapViewDelegate {
        var parent: NativeSpectorMap
        var lastCamera: SpectorMapCamera?
        private var lastMarkers: [SpectorMapMarker] = []
        private var lastGeometry: [GeoPoint] = []
        private var lastStyle: MLNStyle?
        private var lastDark: Bool?

        init(_ parent: NativeSpectorMap) { self.parent = parent }

        func updateAnnotations(_ map: MLNMapView) {
            guard lastMarkers != parent.markers || lastGeometry != parent.geometry else { return }
            lastMarkers = parent.markers
            lastGeometry = parent.geometry
            if let old = map.annotations { map.removeAnnotations(old) }
            var annotations: [MLNAnnotation] = parent.markers.map { marker in
                let annotation = MLNPointAnnotation()
                annotation.coordinate = marker.place.coordinate
                annotation.title = marker.title
                return annotation
            }
            if parent.geometry.count >= 2 {
                let coordinates = parent.geometry.map(\.coordinate)
                annotations.insert(MLNPolyline(coordinates: coordinates, count: UInt(coordinates.count)), at: 0)
            }
            map.addAnnotations(annotations)
        }

        func applyAppearance(_ style: MLNStyle) {
            guard lastStyle !== style || lastDark != parent.dark else { return }
            if lastStyle !== style {
                lightRoadColor = (style.layer(withIdentifier: "roads") as? MLNLineStyleLayer)?.lineColor
            }
            lastStyle = style
            lastDark = parent.dark
            color(style, layer: "background", light: 0xf4f3ee, dark: 0x181c20)
            color(style, layer: "landuse", light: 0xdfe7d8, dark: 0x25342d)
            color(style, layer: "water", light: 0xa5cedf, dark: 0x233b4a)
            color(style, layer: "buildings", light: 0xe2dcd1, dark: 0x323238)
            if let roads = style.layer(withIdentifier: "road-casing") as? MLNLineStyleLayer {
                roads.lineColor = NSExpression(forConstantValue: UIColor(gray: parent.dark ? 0.25 : 0.69))
            }
            if let roads = style.layer(withIdentifier: "roads") as? MLNLineStyleLayer {
                if parent.dark {
                    roads.lineColor = NSExpression(forConstantValue: UIColor(gray: 0.43))
                } else if let lightRoadColor { roads.lineColor = lightRoadColor }
            }
        }

        private var lightRoadColor: NSExpression?

        private func color(_ style: MLNStyle, layer id: String, light: UInt32, dark: UInt32) {
            let hex = parent.dark ? dark : light
            let color = UIColor(red: CGFloat((hex >> 16) & 255) / 255,
                                green: CGFloat((hex >> 8) & 255) / 255,
                                blue: CGFloat(hex & 255) / 255, alpha: 1)
            let value = NSExpression(forConstantValue: color)
            if let background = style.layer(withIdentifier: id) as? MLNBackgroundStyleLayer {
                background.backgroundColor = value
            }
            if let fill = style.layer(withIdentifier: id) as? MLNFillStyleLayer {
                fill.fillColor = value
                if id == "buildings" {
                    fill.fillOutlineColor = parent.dark ? value : NSExpression(
                        forConstantValue: UIColor(red: 0.84, green: 0.81, blue: 0.76, alpha: 1)
                    )
                }
            }
        }

        func mapView(_ mapView: MLNMapView, didFinishLoading style: MLNStyle) {
            applyAppearance(style)
            Task { @MainActor in parent.onLoad(.ready) }
        }

        func mapViewDidFailLoadingMap(_ mapView: MLNMapView, withError error: any Error) {
            Task { @MainActor in parent.onLoad(.failed) }
        }

        func mapView(_ mapView: MLNMapView, regionDidChangeAnimated animated: Bool) {
            let point = GeoPoint(mapView.centerCoordinate)
            guard point.isValid else { return }
            Task { @MainActor in parent.onCenter?(point) }
        }

        func mapView(_ mapView: MLNMapView, annotationCanShowCallout annotation: MLNAnnotation) -> Bool {
            annotation is MLNPointAnnotation
        }

        func mapView(_ mapView: MLNMapView, strokeColorForShapeAnnotation annotation: MLNShape) -> UIColor {
            parent.dark ? .white : .black
        }

        func mapView(_ mapView: MLNMapView, lineWidthForPolylineAnnotation annotation: MLNPolyline) -> CGFloat { 5 }
    }
}

private extension UIColor {
    convenience init(gray: CGFloat) { self.init(white: gray, alpha: 1) }
}

@MainActor
struct ConnectedPassengerMap: View {
    @ObservedObject var store: TripStore
    @ObservedObject var viewport: RideViewport
    @ObservedObject var location: LocationProvider
    let service: PassengerRideService
    let editPickup: () -> Void
    @EnvironmentObject private var preferences: AppPreferences
    @State private var expiredFix: Date?

    private var markers: [SpectorMapMarker] {
        var values: [SpectorMapMarker] = []
        if store.passengerPickupConfirmed {
            values.append(.init(place: store.draft.pickup.point, title: store.draft.pickup.name))
        }
        if let destination = store.draft.destination {
            values.append(.init(place: destination.point, title: destination.name))
        }
        if let fix = location.location {
            values.append(.init(place: GeoPoint(fix.coordinate), title: preferences.localized("location.title")))
        }
        if let ride = store.ride, !ride.phase.isTerminal, let telemetry = ride.telemetry,
           telemetry.recordedAt != expiredFix, let point = telemetry.freshPoint(at: Date()) {
            values.append(.init(place: point, title: preferences.localized("active.vehicle")))
        }
        return values
    }

    var body: some View {
        SpectorMapSurface(service: service, camera: viewport.spectorCamera,
                          geometry: store.route?.coordinates ?? [], markers: markers)
            .overlay(alignment: .bottomLeading) {
                Button(action: editPickup) {
                    Label("address.pickup", systemImage: "mappin.circle")
                        .font(.subheadline.weight(.semibold))
                        .padding(.horizontal, 14)
                        .frame(minHeight: 44)
                        .background(.regularMaterial, in: Capsule())
                }
                .buttonStyle(.plain)
                .disabled(!store.ready || store.ride != nil)
                .padding(.leading, 12)
                .padding(.bottom, 45)
            }
            .task(id: store.ride?.telemetry?.recordedAt) {
                guard let fix = store.ride?.telemetry else { return }
                do {
                    try await Task.sleep(for: .seconds(max(0, min(90, fix.validUntil.timeIntervalSinceNow))))
                    expiredFix = fix.recordedAt
                } catch {}
            }
    }
}

@MainActor
struct PassengerPinPicker: View {
    let service: PassengerRideService
    let suggestPickup: Bool
    let onPick: (RidePlace) -> Void
    @State private var camera: SpectorMapCamera
    @State private var center: GeoPoint
    @State private var proposal: RidePlace?
    @State private var loading = false
    @State private var errorKey: String?
    @State private var lookup: Task<Void, Never>?
    @Environment(\.locale) private var locale
    @Environment(\.dismiss) private var dismiss

    init(service: PassengerRideService, start: GeoPoint, suggestPickup: Bool, onPick: @escaping (RidePlace) -> Void) {
        self.service = service
        self.suggestPickup = suggestPickup
        self.onPick = onPick
        _camera = State(initialValue: SpectorMapCamera(center: start, zoom: 15))
        _center = State(initialValue: start)
    }

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                SpectorMapSurface(service: service, camera: camera, onCenter: { point in
                    center = point
                    if let proposal, hypot(proposal.point.latitude - point.latitude,
                                           proposal.point.longitude - point.longitude) > 0.00001 {
                        self.proposal = nil
                    }
                })
                .allowsHitTesting(!loading)
                .overlay {
                    Image(systemName: "mappin.circle.fill").font(.system(size: 38))
                        .background(Color.spectorSurface, in: Circle()).offset(y: -17)
                        .accessibilityHidden(true).allowsHitTesting(false)
                }
                VStack(spacing: 10) {
                    Text(proposal == nil ? "address.mapInstruction" : "backend.pinConfirmation")
                        .font(.subheadline).multilineTextAlignment(.center)
                    if let proposal { Text(verbatim: proposal.name).font(.subheadline.weight(.semibold)) }
                    if let errorKey { Text(LocalizedStringKey(errorKey)).foregroundStyle(.secondary) }
                    SpectorPrimaryButton(title: proposal == nil ? "backend.checkPin" : "address.confirmPin",
                                         busy: loading, action: checkOrConfirm)
                        .accessibilityIdentifier("address.confirmPin")
                }.padding(16).background(Color.spectorSurface)
            }
            .navigationTitle("address.mapPick").navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("common.close") { dismiss() } } }
            .onDisappear { lookup?.cancel() }
        }
    }

    private func checkOrConfirm() {
        if let proposal {
            onPick(proposal)
            return
        }
        loading = true
        errorKey = nil
        let requested = center
        let language = locale.language.languageCode?.identifier ?? "en"
        lookup = Task {
            defer { loading = false }
            do {
                let result = try await service.place(at: requested, language: language, suggestPickup: suggestPickup)
                try Task.checkCancellation()
                proposal = result
                camera = SpectorMapCamera(center: result.point, zoom: 16)
            } catch {
                if !Task.isCancelled { errorKey = TripStore.key(for: error) }
            }
        }
    }
}
