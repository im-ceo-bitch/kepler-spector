import SwiftUI
import MapKit
import QuartzCore

/// The passenger screen owns the camera, pins, quote and sheet. Switching
/// the basemap only changes how their existing, validated geometry is drawn.
@MainActor
struct AppleRideMap: UIViewRepresentable {
    let camera: SpectorMapCamera
    let markers: [SpectorMapMarker]
    let route: [GeoPoint]
    let vehicle: VehicleObservation?
    let viewportInsets: UIEdgeInsets
    let onVisibleRegion: (GeoPoint, Double) -> Void
    @Environment(\.locale) private var locale
    @Environment(\.scenePhase) private var phase
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    private var appearance = MapAppearance()

    init(camera: SpectorMapCamera, markers: [SpectorMapMarker], route: [GeoPoint],
         vehicle: VehicleObservation? = nil, viewportInsets: UIEdgeInsets = .zero,
         onVisibleRegion: @escaping (GeoPoint, Double) -> Void) {
        self.camera = camera
        self.markers = markers
        self.route = route
        self.vehicle = vehicle
        self.viewportInsets = viewportInsets
        self.onVisibleRegion = onVisibleRegion
    }

    func makeUIView(context: Context) -> Canvas { Canvas(frame: .zero) }

    func updateUIView(_ view: Canvas, context: Context) {
        view.configure(driving: appearance.driving)
        view.updateCamera(camera, insets: viewportInsets, report: onVisibleRegion)
        view.updateRoute(route, dark: appearance.dark)
        view.updatePins(markers)
        view.updateVehicle(phase == .active ? vehicle : nil,
                           title: SpectorCopy.text("active.vehicle", locale: locale),
                           reduceMotion: reduceMotion)
    }

    static func dismantleUIView(_ uiView: Canvas, coordinator: ()) {
        uiView.stop()
    }

    final class Canvas: UIView, MKMapViewDelegate {
        private let map = MKMapView(frame: .zero)
        private var driving: Bool?
        private var focus: SpectorMapCamera?
        private var insets = UIEdgeInsets.zero
        private var needsPosition = false
        private var revision: UInt = 0
        private var report: ((GeoPoint, Double) -> Void)?
        private var route: [GeoPoint] = []
        private var line: MKPolyline?
        private var casing: MKMultiPolyline?
        private var pins: [SpectorMapMarker.Kind: MKPointAnnotation] = [:]
        private var motion = VehicleMotion()
        private let frames = VehicleFrameDriver()

        override init(frame: CGRect) {
            super.init(frame: frame)
            map.isPitchEnabled = false
            map.isRotateEnabled = false
            map.insetsLayoutMarginsFromSafeArea = false
            map.accessibilityIdentifier = "ride.appleMap"
            map.delegate = self
            addSubview(map)
        }

        required init?(coder: NSCoder) { nil }

        func stop() {
            frames.stop()
            report = nil
            map.delegate = nil
        }

        func configure(driving: Bool) {
            guard self.driving != driving else { return }
            self.driving = driving
            let style = MKStandardMapConfiguration(elevationStyle: .flat)
            if driving { style.pointOfInterestFilter = .excludingAll }
            map.preferredConfiguration = style
        }

        // The store issues a new revision on recenter, a changed route or a
        // location request. A vehicle poll must never undo a passenger's pan.
        func updateCamera(_ camera: SpectorMapCamera, insets: UIEdgeInsets,
                          report: @escaping (GeoPoint, Double) -> Void) {
            self.report = report
            guard focus?.revision != camera.revision || self.insets != insets else { return }
            if focus?.revision != camera.revision { focus = camera }
            self.insets = insets
            needsPosition = true
            setNeedsLayout()
        }

        override func layoutSubviews() {
            super.layoutSubviews()
            guard bounds.width > 1, bounds.height > 1, needsPosition || map.frame != bounds else { return }
            needsPosition = false
            revision &+= 1
            map.frame = bounds
            // MapKit uses these margins for its own attribution and controls.
            // Keep them on screen when the passenger changes sheet detents.
            let top = min(max(insets.top, 8), max(0, bounds.height - 128))
            let bottom = min(max(insets.bottom + 8, 8), max(0, bounds.height - top - 112))
            map.layoutMargins = UIEdgeInsets(top: top, left: max(8, insets.left),
                                             bottom: bottom, right: max(8, insets.right))
            guard let focus, focus.center.isValid, abs(focus.center.latitude) <= 85.051129,
                  focus.zoom.isFinite else { return }
            let area = map.bounds.inset(by: map.layoutMargins)
            guard area.width > 0, area.height > 0 else { return }
            // Both renderers use Web Mercator. MapLibre has 512 points per
            // tile at zoom 0, MapKit expresses its world in MKMapPoints.
            let scale = MKMapRect.world.size.width / (512 * pow(2, min(21, max(0, focus.zoom))))
            let center = MKMapPoint(focus.center.coordinate)
            let width = Double(area.width) * scale, height = Double(area.height) * scale
            let rect = MKMapRect(x: center.x - width / 2, y: center.y - height / 2,
                                 width: width, height: height)
            map.setVisibleMapRect(rect, animated: false)
        }

        func mapView(_ mapView: MKMapView, regionWillChangeAnimated animated: Bool) {
            revision &+= 1
        }

        func mapView(_ mapView: MKMapView, regionDidChangeAnimated animated: Bool) {
            // MapKit also calls this synchronously during layout. Wait until
            // the last region change before publishing to SwiftUI.
            revision &+= 1
            let event = revision
            DispatchQueue.main.async { [weak self] in
                guard let self, self.report != nil, self.revision == event,
                      !self.needsPosition, let camera = self.focus else { return }
                let area = self.map.bounds.inset(by: self.map.layoutMargins)
                let anchor = CGPoint(x: area.midX, y: area.midY)
                let point = GeoPoint(self.map.convert(anchor, toCoordinateFrom: self.map))
                let scale = self.map.visibleMapRect.size.width / Double(self.map.bounds.width)
                let zoom = log2(MKMapRect.world.size.width / (512 * scale))
                guard point.isValid, zoom.isFinite, scale > 0 else { return }
                self.focus = .init(center: point, zoom: zoom, revision: camera.revision)
                self.report?(point, zoom)
            }
        }

        // A casing and a stroke reference one immutable set of vertices.
        // Discard an entire invalid line instead of bridging missing points.
        func updateRoute(_ points: [GeoPoint], dark: Bool) {
            let style: UIUserInterfaceStyle = dark ? .dark : .light
            let changed = map.overrideUserInterfaceStyle != style
            if changed { map.overrideUserInterfaceStyle = style }
            if route != points {
                if let casing { map.removeOverlay(casing) }
                if let line { map.removeOverlay(line) }
                line = nil
                casing = nil
                route = SpectorRoadGeometry.accepts(points) ? points : []
                guard !route.isEmpty else { return }
                let coordinates = route.map(\.coordinate)
                let path = MKPolyline(coordinates: coordinates, count: coordinates.count)
                let border = MKMultiPolyline([path])
                line = path
                casing = border
                map.addOverlay(border, level: .aboveRoads)
                map.addOverlay(path, level: .aboveRoads)
            } else if changed {
                for overlay in map.overlays {
                    if let renderer = map.renderer(for: overlay) as? MKOverlayPathRenderer {
                        applyPaint(renderer, border: overlay is MKMultiPolyline)
                        renderer.setNeedsDisplay()
                    }
                }
            }
        }

        private func applyPaint(_ renderer: MKOverlayPathRenderer, border: Bool) {
            let paint = SpectorRoadPaint(dark: map.overrideUserInterfaceStyle == .dark)
            let rgb = border ? paint.border : paint.line
            renderer.strokeColor = UIColor(red: CGFloat(rgb >> 16) / 255,
                green: CGFloat((rgb >> 8) & 255) / 255, blue: CGFloat(rgb & 255) / 255, alpha: 1)
            renderer.lineWidth = border ? 9 : 6
            renderer.lineCap = .round
            renderer.lineJoin = .round
        }

        func mapView(_ mapView: MKMapView, rendererFor overlay: MKOverlay) -> MKOverlayRenderer {
            if let border = overlay as? MKMultiPolyline {
                let renderer = MKMultiPolylineRenderer(multiPolyline: border)
                applyPaint(renderer, border: true)
                return renderer
            }
            if let path = overlay as? MKPolyline {
                let renderer = MKPolylineRenderer(polyline: path)
                applyPaint(renderer, border: false)
                return renderer
            }
            return MKOverlayRenderer(overlay: overlay)
        }

        func updatePins(_ markers: [SpectorMapMarker]) {
            var visible = Set<SpectorMapMarker.Kind>()
            for marker in markers where marker.kind != .vehicle && marker.point.isValid {
                guard visible.insert(marker.kind).inserted else { continue }
                place(marker.kind, at: marker.point, title: marker.title)
            }
            for kind in pins.keys.filter({ $0 != .vehicle && !visible.contains($0) }) {
                remove(kind)
            }
        }

        private func place(_ kind: SpectorMapMarker.Kind, at point: GeoPoint, title: String) {
            if let pin = pins[kind] {
                if GeoPoint(pin.coordinate) != point { pin.coordinate = point.coordinate }
                if pin.title != title {
                    pin.title = title
                    map.view(for: pin)?.accessibilityLabel = title
                }
            } else {
                let pin = MKPointAnnotation()
                pin.title = title
                pin.coordinate = point.coordinate
                pins[kind] = pin
                map.addAnnotation(pin)
            }
        }

        private func remove(_ kind: SpectorMapMarker.Kind) {
            if let pin = pins.removeValue(forKey: kind) { map.removeAnnotation(pin) }
        }

        func mapView(_ mapView: MKMapView, viewFor annotation: MKAnnotation) -> MKAnnotationView? {
            guard let kind = pins.first(where: { $0.value === annotation })?.key else { return nil }
            let id = "spector." + kind.rawValue
            let view = mapView.dequeueReusableAnnotationView(withIdentifier: id)
                ?? MKAnnotationView(annotation: annotation, reuseIdentifier: id)
            if view.image == nil {
                let symbol: String
                let fill: UIColor
                switch kind {
                case .pickup: symbol = "circle.inset.filled"; fill = .black
                case .destination: symbol = "flag.fill"; fill = .black
                case .selection: symbol = "mappin"; fill = .systemIndigo
                case .vehicle: symbol = "car.fill"; fill = .black
                case .location, .rawFix, .matchedFix, .navigator: symbol = "location.fill"; fill = .systemBlue
                }
                let size = CGSize(width: 36, height: 36)
                view.image = UIGraphicsImageRenderer(size: size).image { _ in
                    let bounds = CGRect(origin: .zero, size: size)
                    UIColor.white.setFill()
                    UIBezierPath(roundedRect: bounds, cornerRadius: 14).fill()
                    fill.setFill()
                    UIBezierPath(roundedRect: bounds.insetBy(dx: 2, dy: 2), cornerRadius: 12).fill()
                    let config = UIImage.SymbolConfiguration(pointSize: 16, weight: .semibold)
                    let glyph = UIImage(systemName: symbol, withConfiguration: config)?.withTintColor(.white)
                    glyph?.draw(in: bounds.insetBy(dx: 9, dy: 9))
                }
            }
            view.annotation = annotation
            view.displayPriority = .required
            view.canShowCallout = false
            view.isAccessibilityElement = true
            view.accessibilityLabel = pins[kind]?.title
            return view
        }

        func updateVehicle(_ sample: VehicleObservation?, title: String, reduceMotion: Bool) {
            guard let point = motion.update(sample, route: route, now: Date(),
                                            uptime: CACurrentMediaTime(), reduceMotion: reduceMotion) else {
                frames.stop()
                remove(.vehicle)
                return
            }
            place(.vehicle, at: point, title: title)
            guard motion.animating else { frames.stop(); return }
            frames.start { [weak self] in
                guard let self else { return false }
                guard let point = self.motion.frame(now: Date(), uptime: CACurrentMediaTime()) else {
                    self.remove(.vehicle)
                    return false
                }
                self.place(.vehicle, at: point, title: title)
                return self.motion.animating
            }
        }
    }
}
