import SwiftUI
import UIKit
import CoreLocation
import MapLibre
import QuartzCore

struct SpectorMapMarker: Hashable {
    enum Kind: String, Hashable { case pickup, destination, vehicle, location, rawFix, matchedFix }
    let point: GeoPoint
    let title: String
    var kind: Kind = .pickup
}

private final class SpectorPointAnnotation: MLNPointAnnotation {
    var kind: SpectorMapMarker.Kind = .pickup
}

/// Runs only during a bounded transition. The run loop owns the link. Its
/// target holds a weak reference back to the link and never retains the map.
@MainActor
private final class VehicleFrameDriver: NSObject {
    private weak var link: CADisplayLink?
    private var render: (() -> Bool)?

    func start(_ frame: @escaping () -> Bool) {
        render = frame
        guard link == nil else { return }
        let display = CADisplayLink(target: self, selector: #selector(tick(_:)))
        display.preferredFramesPerSecond = 30
        link = display
        display.add(to: .main, forMode: .common)
    }

    @objc private func tick(_ sender: CADisplayLink) {
        if render?() != true { stop() }
    }

    func stop() {
        link?.invalidate()
        link = nil
        render = nil
    }
}

/// Synchronous check for taps made before SwiftUI has received a gesture
/// callback. This is intentionally not observable and does not retain the map.
final class SpectorPinMonitor {
    private weak var view: MLNMapView?
    private var settled = false

    fileprivate func attach(_ map: MLNMapView) {
        view = map
        settled = false
    }

    fileprivate func setSettled(_ value: Bool, for map: MLNMapView) {
        guard view === map else { return }
        settled = value
    }

    fileprivate func detach(_ map: MLNMapView) {
        guard view === map else { return }
        view = nil
        settled = false
    }

    @MainActor
    func isSettled(at point: GeoPoint) -> Bool {
        guard settled, let view, point.isValid else { return false }
        let live = view.centerCoordinate
        return abs(live.latitude - point.latitude) <= 1e-9 && abs(live.longitude - point.longitude) <= 1e-9
    }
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
    var vehicle: VehicleObservation? = nil
    var viewportInsets: UIEdgeInsets? = nil
    var pinMonitor: SpectorPinMonitor? = nil
    var onCenter: (GeoPoint) -> Void = { _ in }
    var onMoving: (Bool) -> Void = { _ in }
    var onViewport: (GeoPoint, Double) -> Void = { _, _ in }
    var vehicleTitle = ""
    var reduceMotion = false
    var atlasRegion: AtlasCatalog.Region? = nil
    var onAtlasTap: ((AtlasHit) -> Void)? = nil
    var onStatus: (Bool) -> Void

    func makeCoordinator() -> Coordinator { Coordinator(parent: self) }
    func makeUIView(context: Context) -> MLNMapView {
        let view = MLNMapView(frame: .zero, styleURL: styleURL)
        pinMonitor?.attach(view)
        if viewportInsets != nil { view.automaticallyAdjustsContentInset = false }
        view.delegate = context.coordinator
        view.setCenter(camera.center.coordinate, zoomLevel: camera.zoom, animated: false)
        context.coordinator.lastCamera = camera
        view.isPitchEnabled = atlasRegion?.overview == false
        view.accessibilityIdentifier = atlasRegion == nil ? "ride.map" : "atlas.canvas"
        if let atlasRegion {
            view.minimumZoomLevel = Double(atlasRegion.minzoom)
            view.maximumZoomLevel = atlasRegion.overview ? 10 : 20
            let b = atlasRegion.bounds
            view.maximumScreenBounds = MLNCoordinateBounds(
                sw: CLLocationCoordinate2D(latitude: b[1], longitude: b[0]),
                ne: CLLocationCoordinate2D(latitude: b[3], longitude: b[2]))
            if onAtlasTap != nil {
                let tap = UITapGestureRecognizer(target: context.coordinator, action: #selector(Coordinator.atlasTap(_:)))
                tap.cancelsTouchesInView = false
                for case let other as UITapGestureRecognizer in view.gestureRecognizers ?? [] where other.numberOfTapsRequired > 1 {
                    tap.require(toFail: other)
                }
                view.addGestureRecognizer(tap)
            }
        }
        return view
    }
    func updateUIView(_ view: MLNMapView, context: Context) {
        let coordinator = context.coordinator
        guard coordinator.active else { return }
        // A new style owns a new view. Never send its callbacks through the
        // previous renderer while SwiftUI is replacing the representable.
        guard coordinator.parent.styleURL == styleURL else {
            coordinator.active = false
            coordinator.stopVehicle(view)
            coordinator.parent.pinMonitor?.detach(view)
            return
        }
        coordinator.parent = self
        coordinator.updateInsets(view)
        if coordinator.lastCamera != camera {
            coordinator.lastCamera = camera
            view.setCenter(camera.center.coordinate, zoomLevel: camera.zoom, animated: false)
        }
        coordinator.updateOverlays(view)
    }

    static func dismantleUIView(_ uiView: MLNMapView, coordinator: Coordinator) {
        coordinator.active = false
        coordinator.stopVehicle(uiView)
        coordinator.parent.pinMonitor?.detach(uiView)
        uiView.delegate = nil
    }

    @MainActor
    final class Coordinator: NSObject, MLNMapViewDelegate {
        private let frames = VehicleFrameDriver()
        private var motion = VehicleMotion()
        private var vehicleMarker: SpectorPointAnnotation?
        private var drivingFrames = false
        var active = true
        var parent: SpectorNativeMap
        var lastCamera: SpectorMapCamera?
        private var annotations: [SpectorMapMarker.Kind: SpectorPointAnnotation] = [:]
        private var routeLine: MLNPolyline?
        private var lastRoute: [GeoPoint] = []
        private var styleLoaded = false
        private var rendered = false
        private var ready = false
        private var failed = false
        private var moving = false
        private var reportedMoving = false
        private var movement: UInt = 0
        private var previousCenter: GeoPoint?
        private var previousZoom: Double?

        init(parent: SpectorNativeMap) { self.parent = parent }
        @objc fileprivate func atlasTap(_ gesture: UITapGestureRecognizer) {
            guard active, rendered, styleLoaded, !failed, !moving, gesture.state == .ended,
                  let view = gesture.view as? MLNMapView, let region = parent.atlasRegion else { return }
            let pixel = gesture.location(in: view)
            let point = GeoPoint(view.convert(pixel, toCoordinateFrom: view))
            guard region.contains(point) else { return }
            let groups: [(String, Set<String>)] = region.overview
                ? [("place", ["settlement-labels"]), ("road", ["highway-labels"])]
                : [("place", ["overture-labels", "landmark-labels", "landmark-icons", "place-dots"]),
                   ("address", ["house-numbers"]), ("building", ["buildings", "building-measured-height"]),
                   ("estimate", ["estimated-footprints"]), ("place", ["settlement-labels"]), ("road", ["road-labels"])]
            for (kind, layers) in groups {
                guard let feature = view.visibleFeatures(at: pixel, styleLayerIdentifiers: layers).first else { continue }
                let data = feature.attributes
                let key = (data["osm_id"] as? String) ?? (data["source_id"] as? String)
                let title = (data["name"] as? String) ?? (data["name_en"] as? String) ?? (data["name_ar"] as? String)
                parent.onAtlasTap?(AtlasHit(id: key, kind: kind, title: title, point: point))
                return
            }
            parent.onAtlasTap?(AtlasHit(id: nil, kind: "pin", title: nil, point: point))
        }

        fileprivate func updateInsets(_ view: MLNMapView) {
            guard active, !failed, var insets = parent.viewportInsets, view.bounds.height > 0 else { return }
            // Do not fit an almost fully covered map into a zero-height strip.
            insets.top = min(insets.top, max(0, view.bounds.height - 176))
            insets.bottom = min(insets.bottom, max(0, view.bounds.height - insets.top - 176))
            guard insets != view.contentInset else { return }
            view.contentInset = insets
        }

        func updateOverlays(_ view: MLNMapView) {
            guard active, styleLoaded, !failed else { return }
            if lastRoute != parent.route {
                lastRoute = parent.route
                // Do not draw shortcuts across missing or invalid route points.
                if lastRoute.count >= 2, lastRoute.allSatisfy(\.isValid) {
                    var coordinates = lastRoute.map(\.coordinate)
                    let count = UInt(coordinates.count)
                    if let routeLine {
                        routeLine.setCoordinates(&coordinates, count: count)
                    } else {
                        let line = MLNPolyline(coordinates: &coordinates, count: count)
                        routeLine = line
                        view.addAnnotation(line)
                    }
                } else if let line = routeLine {
                    view.removeAnnotation(line)
                    routeLine = nil
                }
            }

            // The passenger map has one pin per role. MapLibre observes
            // coordinate changes, so only publish measured positions.
            var visible = Set<SpectorMapMarker.Kind>()
            for marker in parent.markers where marker.kind != .vehicle && marker.point.isValid {
                guard visible.insert(marker.kind).inserted else { continue }
                if let annotation = annotations[marker.kind] {
                    if annotation.title != marker.title { annotation.title = marker.title }
                    if GeoPoint(annotation.coordinate) != marker.point {
                        annotation.coordinate = marker.point.coordinate
                    }
                    continue
                }
                let annotation = SpectorPointAnnotation()
                annotation.kind = marker.kind
                annotation.coordinate = marker.point.coordinate
                annotation.title = marker.title
                annotations[marker.kind] = annotation
                view.addAnnotation(annotation)
            }
            for key in annotations.keys.filter({ !visible.contains($0) }) {
                if let previous = annotations.removeValue(forKey: key) { view.removeAnnotation(previous) }
            }
            updateVehicle(view)
        }

        private func updateVehicle(_ view: MLNMapView) {
            let visible = motion.update(parent.vehicle, route: lastRoute, now: Date(),
                                        uptime: CACurrentMediaTime(), reduceMotion: parent.reduceMotion)
            guard let visible else { stopVehicle(view); return }
            let marker: SpectorPointAnnotation
            if let current = vehicleMarker {
                marker = current
                if marker.title != parent.vehicleTitle { marker.title = parent.vehicleTitle }
                if GeoPoint(marker.coordinate) != visible { marker.coordinate = visible.coordinate }
            } else {
                marker = SpectorPointAnnotation()
                marker.kind = .vehicle
                marker.title = parent.vehicleTitle
                marker.coordinate = visible.coordinate
                vehicleMarker = marker
                view.addAnnotation(marker)
            }
            guard motion.animating else {
                if drivingFrames { frames.stop(); drivingFrames = false }
                return
            }
            guard !drivingFrames else { return }
            drivingFrames = true
            frames.start { [weak self, weak view] in
                guard let self, let view, self.active, !self.failed, let marker = self.vehicleMarker else { return false }
                guard let point = self.motion.frame(now: Date(), uptime: CACurrentMediaTime()) else {
                    self.stopVehicle(view)
                    return false
                }
                if GeoPoint(marker.coordinate) != point { marker.coordinate = point.coordinate }
                self.drivingFrames = self.motion.animating
                return self.drivingFrames
            }
        }

        fileprivate func stopVehicle(_ view: MLNMapView) {
            if drivingFrames { frames.stop(); drivingFrames = false }
            motion = VehicleMotion()
            if let vehicleMarker { view.removeAnnotation(vehicleMarker) }
            vehicleMarker = nil
        }
        func mapView(_ mapView: MLNMapView, didFinishLoading style: MLNStyle) {
            guard active, !failed else { return }
            styleLoaded = true
            updateInsets(mapView)
            updateOverlays(mapView)
            if rendered && !moving { publishViewport(mapView) }
        }
        func mapViewDidFinishRenderingMap(_ mapView: MLNMapView, fullyRendered: Bool) {
            guard active, !failed, fullyRendered, !rendered else { return }
            updateInsets(mapView)
            rendered = true
            if !moving { publishViewport(mapView) }
        }
        func mapViewDidFailLoadingMap(_ mapView: MLNMapView, withError error: Error) {
            guard active, !failed else { return }
            failed = true
            stopVehicle(mapView)
            parent.pinMonitor?.setSettled(false, for: mapView)
            DispatchQueue.main.async { [weak self] in
                guard let self, self.active else { return }
                self.parent.onStatus(false)
            }
        }
        func mapView(_ mapView: MLNMapView, regionWillChangeAnimated animated: Bool) {
            guard active, !failed else { return }
            moving = true
            parent.pinMonitor?.setSettled(false, for: mapView)
            movement &+= 1
            let revision = movement
            DispatchQueue.main.async { [weak self] in
                guard let self, self.active, !self.failed, self.movement == revision else { return }
                if !self.reportedMoving {
                    self.reportedMoving = true
                    self.parent.onMoving(true)
                }
            }
        }
        func mapView(_ mapView: MLNMapView, regionDidChangeAnimated animated: Bool) {
            guard active, !failed else { return }
            moving = false
            parent.pinMonitor?.setSettled(rendered && styleLoaded, for: mapView)
            publishViewport(mapView)
        }

        // Rendering can finish before the initial region change. Always give
        // the picker the *actual* center before unlocking address lookup.
        private func publishViewport(_ mapView: MLNMapView) {
            let revision = movement
            DispatchQueue.main.async { [weak self, weak mapView] in
                guard let self, let mapView, self.active, !self.failed, !self.moving,
                      self.styleLoaded, self.rendered,
                      self.movement == revision else { return }
                let point = GeoPoint(mapView.centerCoordinate)
                let zoom = mapView.zoomLevel
                guard point.isValid, zoom.isFinite else { return }
                self.parent.pinMonitor?.setSettled(true, for: mapView)
                if self.previousCenter != point || self.previousZoom != zoom {
                    self.previousCenter = point
                    self.previousZoom = zoom
                    self.parent.onViewport(point, zoom)
                    self.parent.onCenter(point)
                }
                if self.reportedMoving {
                    self.reportedMoving = false
                    self.parent.onMoving(false)
                }
                if !self.ready {
                    self.ready = true
                    self.parent.onStatus(true)
                }
            }
        }
        func mapView(_ mapView: MLNMapView, strokeColorForShapeAnnotation annotation: MLNShape) -> UIColor { parent.styleURL.lastPathComponent.contains("-dark") ? .white : .black }
        func mapView(_ mapView: MLNMapView, lineWidthForPolylineAnnotation annotation: MLNPolyline) -> CGFloat { 5 }
        func mapView(_ mapView: MLNMapView, annotationCanShowCallout annotation: MLNAnnotation) -> Bool { true }
        func mapView(_ mapView: MLNMapView, imageFor annotation: MLNAnnotation) -> MLNAnnotationImage? {
            guard let marker = annotation as? SpectorPointAnnotation else { return nil }
            let reuse = "spector-" + marker.kind.rawValue
            if let saved = mapView.dequeueReusableAnnotationImage(withIdentifier: reuse) { return saved }
            if marker.kind == .rawFix || marker.kind == .matchedFix {
                // Concentric symbols keep both fixes legible at exactly the same point.
                let raw = marker.kind == .rawFix
                let size: CGFloat = raw ? 28 : 14
                let bounds = CGRect(x: 0, y: 0, width: size, height: size)
                let image = UIGraphicsImageRenderer(size: bounds.size).image { _ in
                    let path = UIBezierPath(ovalIn: bounds.insetBy(dx: 3, dy: 3))
                    UIColor.white.setStroke()
                    path.lineWidth = 6
                    path.stroke()
                    if raw {
                        UIColor.systemOrange.setStroke()
                        path.lineWidth = 3
                        path.stroke()
                    } else {
                        UIColor.systemBlue.setFill()
                        path.fill()
                    }
                }
                return MLNAnnotationImage(image: image, reuseIdentifier: reuse)
            }
            let symbol: String
            let fill: UIColor
            switch marker.kind {
            case .rawFix, .matchedFix: return nil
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
    var vehicle: VehicleObservation? = nil
    var viewportInsets: UIEdgeInsets? = nil
    var pinMonitor: SpectorPinMonitor? = nil
    var onCenter: (GeoPoint) -> Void = { _ in }
    var onMoving: (Bool) -> Void = { _ in }
    var onAvailability: (Bool) -> Void = { _ in }
    var onVisibleRegion: (GeoPoint, Double) -> Void = { _, _ in }
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.locale) private var locale
    @Environment(\.colorScheme) private var colorScheme
    @State private var loaded: Bool?
    @State private var visibleCenter: GeoPoint?
    @State private var attempt = UUID()
    @State private var lastViewport: SpectorMapCamera?
    @State private var preservedCamera: SpectorMapCamera?
    private var styleURL: URL { release.style(language: locale.language.languageCode?.identifier ?? "en", dark: colorScheme == .dark) }

    private var renderer: some View {
        let rendererAttempt = attempt
        let rendererStyle = styleURL
        let showOverlays = loaded == true
        return SpectorNativeMap(styleURL: rendererStyle, camera: preservedCamera ?? camera,
                                markers: showOverlays ? markers : [], route: showOverlays ? route : [],
                                vehicle: showOverlays ? vehicle : nil,
                                viewportInsets: viewportInsets, pinMonitor: pinMonitor, onCenter: { point in
            guard attempt == rendererAttempt, styleURL == rendererStyle, loaded != false, point.isValid else { return }
            if visibleCenter != point { visibleCenter = point }
            onCenter(point)
        }, onMoving: { moving in
            guard attempt == rendererAttempt, styleURL == rendererStyle, loaded == true else { return }
            onMoving(moving)
        }, onViewport: { point, zoom in
            guard attempt == rendererAttempt, styleURL == rendererStyle, loaded != false,
                  point.isValid, zoom.isFinite else { return }
            lastViewport = .init(center: point, zoom: release.displayZoom(zoom), revision: UUID())
            onVisibleRegion(point, zoom)
        }, vehicleTitle: SpectorCopy.text("active.vehicle", locale: locale), reduceMotion: reduceMotion) { value in
            guard attempt == rendererAttempt, styleURL == rendererStyle, loaded != false else { return }
            if loaded != value { loaded = value; onAvailability(value) }
        }
        .id("\(release.version)-\(rendererAttempt)")
        .accessibilityHidden(loaded != true)
        .allowsHitTesting(loaded == true)
    }

    var body: some View {
        ZStack(alignment: .top) {
            Color.spectorSurface
            // A timeout also tears down the renderer and its pin monitor.
            // Late native callbacks cannot revive a failed attempt.
            if loaded != false { renderer }
            if loaded != true {
                Color.spectorSurface.accessibilityHidden(true)
                VStack(spacing: 12) {
                    if loaded == nil { ProgressView() }
                    else {
                        Image(systemName: "map").font(.title2)
                        Text(verbatim: SpectorCopy.text("map.spectorUnavailable", locale: locale))
                            .font(.subheadline).multilineTextAlignment(.center)
                        Button(SpectorCopy.text("common.retry", locale: locale)) {
                            preservedCamera = lastViewport ?? preservedCamera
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
            preservedCamera = lastViewport ?? preservedCamera
            visibleCenter = nil
            loaded = nil; onAvailability(false); attempt = UUID()
        }
        .onChange(of: camera) { _, _ in preservedCamera = nil; lastViewport = nil }
    }
}

struct SpectorMapPreview: View {
    let origin: PassengerOrigin
    var initialZoom: Double = 12
    var useAtlas = true
    var body: some View {
        if useAtlas {
            SpectorAtlasBrowser(compact: true)
        } else {
            SpectorServerPreview(origin: origin, initialZoom: initialZoom)
        }
    }
}

@MainActor
private struct SpectorServerPreview: View {
    let origin: PassengerOrigin
    var initialZoom: Double = 12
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
                camera = .init(center: found.center, zoom: found.displayZoom(initialZoom), revision: UUID())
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
    let viewportInsets: UIEdgeInsets
    @Environment(\.locale) private var locale
    @State private var expiredLocation: Date?

    private var passengerFix: CLLocation? {
        guard store.passengerMapReady, let fix = location.freshLocation(),
              fix.timestamp != expiredLocation, release.contains(GeoPoint(fix.coordinate)) else { return nil }
        return fix
    }

    private func endpoint(_ place: RidePlace, role: String, kind: SpectorMapMarker.Kind) -> SpectorMapMarker {
        let label = SpectorCopy.text(role, locale: locale)
        let name = place.name.trimmingCharacters(in: .whitespacesAndNewlines)
        return .init(point: place.point, title: name.isEmpty ? label : "\(label) · \(name)", kind: kind)
    }

    private var markers: [SpectorMapMarker] {
        guard store.passengerMapReady else { return [] }
        let journey = store.ride?.request.draft ?? store.draft
        var values: [SpectorMapMarker] = []
        if (store.ride != nil || store.pickupConfirmed), release.contains(journey.pickup.point) {
            values.append(endpoint(journey.pickup, role: "map.pickup", kind: .pickup))
        }
        if let destination = journey.destination, release.contains(destination.point) {
            values.append(endpoint(destination, role: "map.destination", kind: .destination))
        }
        if let fix = passengerFix {
            values.append(.init(point: GeoPoint(fix.coordinate), title: SpectorCopy.text("location.title", locale: locale), kind: .location))
        }
        return values
    }
    var body: some View {
        let stamp = passengerFix?.timestamp
        SpectorMapSurface(release: release, camera: viewport.nativeCamera, markers: markers,
                          route: store.visibleRoute, vehicle: store.visibleVehicle(),
                          viewportInsets: viewportInsets, onVisibleRegion: { point, zoom in
            guard store.passengerMapReady else { return }
            let reference = viewport.nativeCamera
            let moved = abs(point.latitude - reference.center.latitude) > 0.0001 ||
                abs(point.longitude - reference.center.longitude) > 0.0001 || abs(zoom - reference.zoom) > 0.05
            if moved && !viewport.nativeMoved { viewport.nativeMoved = true }
        })
        .task(id: stamp) {
            // A one-shot fix expires independently of the vehicle and quote.
            // No polling, camera changes or extra location requests.
            guard let stamp else { return }
            let deadline = stamp.addingTimeInterval(LocationProvider.maximumFixAge)
            do { try await Task.sleep(for: .seconds(max(0, deadline.timeIntervalSinceNow))) }
            catch { return }
            guard !Task.isCancelled, location.location?.timestamp == stamp else { return }
            expiredLocation = stamp
        }
    }
}

/// The visual center is the passenger's pin. Recommended road points stay separate
/// until the passenger explicitly previews one and confirms it.
@MainActor
struct SpectorPinPicker: View {
    let connection: PassengerConnection
    let service: any PassengerMapService
    let pickup: Bool
    private let directed: Bool
    let initialFix: CLLocation?
    let enabled: Bool
    let onPick: (RidePlace) -> Void
    @Environment(\.locale) private var locale
    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var scene
    @Environment(\.dynamicTypeSize) private var type
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var camera: SpectorMapCamera
    @State private var center: GeoPoint?
    @State private var loaded = false
    @State private var mapMoving = false
    @State private var monitor = SpectorPinMonitor()
    @State private var fixElapsed = false
    @State private var selection: PinSelection

    init(connection: PassengerConnection, service: any PassengerMapService, pickup: Bool,
         start: GeoPoint, source: RidePlace?, initialFix: CLLocation? = nil, selectingStop: Bool = true,
         enabled: Bool, onPick: @escaping (RidePlace) -> Void) {
        self.connection = connection
        self.service = service
        self.pickup = pickup
        self.initialFix = initialFix
        self.enabled = enabled
        self.onPick = onPick
        let release = connection.release
        let needsDirection = connection.maps06Enabled && selectingStop
        self.directed = needsDirection
        let seed = source?.passengerPin
        let requested = seed?.point ?? start
        let point = release.contains(requested) ? requested : release.center
        _camera = State(initialValue: .init(center: point, zoom: release.displayZoom(16), revision: UUID()))
        _selection = State(initialValue: PinSelection(pickup: pickup, gazetteer: release.manifest.gazetteer_sha256,
                                                     source: seed, directed: needsDirection,
                                                     covers: release.contains))
    }

    private var checkingKey: String { directed ? "pin.directedChecking" : "pin.checkingPickup" }
    private var unavailableKey: String { directed ? "pin.directedUnavailable" : "pin.pickupUnavailable" }
    private var selectionTitle: String {
        guard directed else { return "pin.alternatives" }
        return pickup ? "pin.directedPickup" : "pin.directedDropoff"
    }

    private var language: String { locale.language.languageCode?.identifier ?? "en" }
    private var fixAtCenter: CLLocation? {
        guard let initialFix, let center, center.represents(GeoPoint(initialFix.coordinate)) else { return nil }
        return initialFix
    }
    private var expiredFix: Bool {
        guard let fix = fixAtCenter else { return false }
        return fixElapsed || !LocationProvider.isFresh(fix, at: Date())
    }
    private var usable: Bool {
        enabled && connection.expires > Date() && scene == .active && loaded && !mapMoving && !expiredFix
    }
    private var preview: RidePlace? { selection.preview?.place }
    private var markers: [SpectorMapMarker] {
        guard let preview else { return [] }
        return [.init(point: preview.point, title: candidateTitle(preview), kind: pickup ? .pickup : .destination)]
    }
    private func text(_ key: String) -> String { SpectorCopy.text(key, locale: locale) }

    var body: some View {
        let work = selection.request
        let previewWork = selection.preview
        NavigationStack {
            GeometryReader { bounds in
                VStack(spacing: 0) {
                    // Keep the map frame stable when either endpoint completes.
                    map.frame(height: bounds.size.height * (type.isAccessibilitySize ? 0.38 : 0.53))
                    ScrollView {
                        VStack(alignment: .leading, spacing: 10) {
                            summary
                            if let work { suggestions(work) }
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.horizontal, 16).padding(.vertical, 12)
                    }
                    .id(work?.id)
                    .scrollBounceBehavior(.basedOnSize)
                    confirmation(work)
                        .padding(.horizontal, 16).padding(.vertical, 8)
                }
            }
            .background(Color.spectorSurface)
            .task(id: work?.id) {
                guard let work else { return }
                await selection.resolve(work, service: service)
            }
            .task(id: previewWork?.id) {
                guard let previewWork else { return }
                await selection.checkPreview(previewWork, service: service)
            }
            .task(id: initialFix?.timestamp) {
                guard let initialFix else { return }
                let deadline = initialFix.timestamp.addingTimeInterval(LocationProvider.maximumFixAge)
                do { try await Task.sleep(for: .seconds(max(0, deadline.timeIntervalSinceNow))) }
                catch { return }
                guard !Task.isCancelled else { return }
                fixElapsed = true
                if fixAtCenter != nil { clear() }
            }
            .onAppear { settle() }
            .onChange(of: language) { _, _ in clear(); settle() }
            .onChange(of: enabled) { _, _ in clear(); settle() }
            .onChange(of: scene) { _, _ in clear(); settle() }
            .onDisappear { clear() }
            .navigationTitle(text(pickup ? "address.pickup" : "address.mapPick"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(text("common.close")) { clear(); dismiss() }
                }
            }
        }
    }

    private var map: some View {
        SpectorMapSurface(release: connection.release, camera: camera, markers: markers, pinMonitor: monitor,
            onCenter: { point in
                if center != point { clear(); center = point }
                settle()
            }, onMoving: { moving in
                mapMoving = moving
                if moving { clear() } else { settle() }
            }, onAvailability: { value in
                loaded = value
                if value { settle() }
                else { mapMoving = false; center = nil; clear() }
            })
        .overlay {
            if loaded {
                ZStack {
                    Circle().fill(.black).frame(width: 8, height: 8)
                        .overlay(Circle().strokeBorder(.white, lineWidth: 1.5))
                    Image(systemName: "mappin.circle.fill").font(.system(size: 40))
                        .foregroundStyle(.black).background(.white, in: Circle())
                        .offset(y: mapMoving && !reduceMotion ? -29 : -23)
                        .animation(reduceMotion ? nil : .easeOut(duration: 0.14), value: mapMoving)
                }
                .opacity(preview == nil ? 1 : 0.4)
                .allowsHitTesting(false).accessibilityHidden(true)
            }
        }
    }

    @ViewBuilder private var summary: some View {
        if !enabled || selection.sessionDenied || connection.expires <= Date() {
            Text(verbatim: text("backend.pairingExpired"))
        } else if expiredFix && !mapMoving {
            Text(verbatim: text("pin.fixExpired")).accessibilityIdentifier("pin.expired")
        } else if selection.outside {
            Text(verbatim: text("map.outsideCoverage")).accessibilityIdentifier("pin.outside")
        } else if !loaded || mapMoving || selection.request == nil {
            Text(verbatim: text("address.mapInstruction")).foregroundStyle(.secondary)
        } else {
            if let fix = fixAtCenter {
                Text(verbatim: String(format: text("pin.accuracy"), locale: locale, max(1, ceil(fix.horizontalAccuracy))))
                    .font(.footnote).foregroundStyle(.secondary)
            }
            if let place = selection.address {
                VStack(alignment: .leading, spacing: 5) {
                    Text(verbatim: place.name).font(.headline)
                    if let distance = place.nearbyDistance {
                        Text(verbatim: String(format: text("pin.nearby"), locale: locale, distance))
                            .font(.footnote).foregroundStyle(.secondary)
                    }
                    if !place.detail.isEmpty {
                        Text(verbatim: place.detail).font(.footnote).foregroundStyle(.secondary)
                    }
                }
                .accessibilityElement(children: .combine)
                .accessibilityIdentifier("pin.address")
            }
            if selection.busy {
                HStack(spacing: 8) {
                    ProgressView().controlSize(.small)
                    Text(verbatim: text(selection.address != nil || selection.addressFailed
                        ? checkingKey : "address.searching")).font(.subheadline)
                }.accessibilityIdentifier("pin.loading")
            }
            if selection.restricted {
                Text(verbatim: text(pickup ? (selection.options?.policy == .staging ? "pin.staging" : "pin.zoneUnknown") : "pin.directedBlocked"))
                    .font(.subheadline.weight(.medium)).accessibilityIdentifier("pin.restricted")
            } else if !selection.busy {
                if (selection.addressFailed || selection.optionsFailed), let work = selection.request {
                    Text(verbatim: text(selection.optionsFailed ? unavailableKey : "pin.addressUnavailable"))
                        .font(.subheadline)
                    Button(text("common.retry")) {
                        selection.retry(work.id)
                    }.frame(minHeight: 44).accessibilityIdentifier("pin.retry")
                }
                if pickup || directed, let options = selection.options {
                    if pickup && options.policy == .airport {
                        Text(verbatim: text("pin.airport")).font(.subheadline.weight(.medium))
                    }
                    if directed && !selection.choices.contains(where: { $0.directedStop?.confirmable == true }) {
                        Text(verbatim: text("pin.directedBlocked")).font(.subheadline.weight(.medium))
                    } else if directed || options.fallbackRequired || options.candidates.isEmpty {
                        Text(verbatim: text("pin.unverifiedAccess")).font(.footnote).foregroundStyle(.secondary)
                    } else {
                        Text(verbatim: text("backend.pinEvidence")).font(.footnote).foregroundStyle(.secondary)
                    }
                }
            }
        }
    }

    @ViewBuilder private func suggestions(_ work: PinSelection.Request) -> some View {
        if !selection.choices.isEmpty && !selection.busy && usable {
            Text(verbatim: text(selectionTitle)).font(.subheadline.weight(.semibold))
            ForEach(selection.choices) { candidate in
                let selected = candidate.id == preview?.id
                let blocked = directed && candidate.directedStop?.confirmable != true
                Button {
                    guard usable, selection.request?.id == work.id, monitor.isSettled(at: work.point) else { return }
                    selection.togglePreview(candidate, requestID: work.id)
                    RideFeedback.changed()
                } label: {
                    SpectorPlaceRow(icon: blocked ? "exclamationmark.circle" : (selected ? "checkmark.circle.fill" : "mappin.circle"),
                                    title: candidateTitle(candidate), detail: candidateDetail(candidate), chevron: false)
                }
                .buttonStyle(SpectorPressStyle())
                .disabled(blocked)
                .accessibilityAddTraits(selected ? .isSelected : [])
                .accessibilityHint(Text(verbatim: text(blocked ? "pin.reviewNeeded" : "pin.previewHint")))
                .accessibilityIdentifier("pin.candidate")
                if selected, let item = selection.preview {
                    previewNotice(item)
                }
            }
            if selection.options?.truncated == true {
                Text(verbatim: text("pin.partial")).font(.footnote).foregroundStyle(.secondary)
            }
        }
    }

    @ViewBuilder private func previewNotice(_ item: PinSelection.Preview) -> some View {
        switch selection.previewStatus {
        case .checking:
            HStack {
                ProgressView().controlSize(.small)
                Text(verbatim: text(checkingKey)).font(.footnote)
            }
        case .failed:
            Text(verbatim: text(unavailableKey)).font(.footnote)
            Button(text("common.retry")) {
                selection.retryPreview(item.id)
            }.frame(minHeight: 44).accessibilityIdentifier("pin.retryPreview")
        case .checked(let policy):
            if !policy.permitsSelection {
                Text(verbatim: text(pickup ? (policy == .staging ? "pin.staging" : "pin.zoneUnknown") : "pin.directedBlocked"))
                    .font(.subheadline.weight(.medium))
            } else if pickup && policy == .airport {
                Text(verbatim: text("pin.airport")).font(.footnote)
            }
        case .idle:
            EmptyView()
        }
    }

    private func confirmation(_ work: PinSelection.Request?) -> some View {
        let item = selection.preview
        let candidate = item?.place
        let selected = candidate ?? selection.address
        let allowed = usable && (selection.canConfirmPreview || selection.canConfirm)
        let title = directed ? "pin.directedConfirm" : (candidate == nil ? "address.confirmPin" : "pin.confirmAlternative")
        let originalName = directed ? selection.address?.name : nil
        return SpectorPrimaryButton(title: title, enabled: allowed) {
            guard usable, let work, let selected,
                  let point = selection.confirm(selected, requestID: work.id, language: language,
                                                previewID: item?.id, isSettled: { monitor.isSettled(at: $0) }) else { return }
            if let info = point.pickupInfo {
                let coords = String(format: "%.5f, %.5f", point.point.latitude, point.point.longitude)
                let detail = point.directedStop.map { text($0.sideKey) + " · " + coords } ?? coords
                var road = RidePlace(id: point.id, name: originalName ?? candidateTitle(point), detail: detail, point: point.point)
                road.directedStop = point.directedStop
                road.sourceID = point.sourceID
                road.sourceGazetteer = point.sourceGazetteer
                road.pickupInfo = info
                road.addressVerified = false
                onPick(road)
            } else {
                onPick(point)
            }
        }.accessibilityIdentifier("address.confirmPin")
    }

    private func candidateTitle(_ place: RidePlace) -> String {
        guard let info = place.pickupInfo else { return text("backend.candidate") }
        switch info.entry_kind ?? info.evidence {
        case "main_entrance": return text("pin.nearMain")
        case "entrance", "nearby_mapped_entrance": return text("pin.nearEntrance")
        case "taxi_stand", "mapped_taxi_stand": return text("mobile.stand")
        default: return text("backend.candidate")
        }
    }

    private func candidateDetail(_ place: RidePlace) -> String {
        guard let info = place.pickupInfo else { return place.name }
        var lines: [String] = []
        if let stop = place.directedStop {
            lines.append(text(stop.sideKey))
            if let warning = stop.warningKey, warning != stop.sideKey { lines.append(text(warning)) }
        }
        lines.append(String(format: text("mobile.offset"), locale: locale, info.passenger_offset_m))
        if info.walking.status == "mapped_path", let meters = info.walking.distance_m,
           meters.isFinite, meters >= 0 {
            lines.append(String(format: text("pin.pathSegment"), locale: locale, meters))
        }
        lines.append(place.name)
        return lines.joined(separator: " · ")
    }

    private func clear() {
        selection.invalidate()
    }
    private func settle() {
        guard usable, let center else { return }
        selection.settle(at: center, language: language, accuracy: directed ? fixAtCenter?.horizontalAccuracy : nil)
    }
}
