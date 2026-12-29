import SwiftUI
import UIKit
import CoreLocation
import MapLibre
import QuartzCore

struct SpectorMapMarker: Hashable {
    enum Kind: String, Hashable { case pickup, destination, vehicle, location, rawFix, matchedFix, navigator, selection }
    let point: GeoPoint
    let title: String
    var kind: Kind = .pickup
}

private final class SpectorDiscoveryAnnotation: MLNPointAnnotation {
    var number = 0
}

private final class SpectorDoorAnnotation: MLNPointAnnotation {
    var badge: AtlasDoorBadge?
}

private final class SpectorPointAnnotation: MLNPointAnnotation {
    var kind: SpectorMapMarker.Kind = .pickup
    var approachAngle: Int?
}

/// The casing and inner stroke share one immutable path. Keep street names
/// and markers above both strokes. Only a changed path updates the source.
@MainActor
private final class SpectorRouteLayers {
    private let source: MLNShapeSource
    private let casing, stroke: MLNLineStyleLayer
    var bottom: MLNStyleLayer { casing }
    private var dark: Bool?

    enum Role { case selected, other, section, walk }
    private let role: Role

    init(style: MLNStyle, role: Role = .selected) {
        self.role = role
        // A passenger style can already have layers named "route".
        let id = "spector-ios-path-" + UUID().uuidString
        source = MLNShapeSource(identifier: id, shape: nil, options: [.simplificationTolerance: 0])
        style.addSource(source)
        casing = MLNLineStyleLayer(identifier: id + "-border", source: source)
        stroke = MLNLineStyleLayer(identifier: id + "-line", source: source)
        let label = style.layers.first { $0 is MLNSymbolStyleLayer }
        for layer in [casing, stroke] {
            layer.lineCap = NSExpression(forConstantValue: "round")
            layer.lineJoin = NSExpression(forConstantValue: "round")
            if let label { style.insertLayer(layer, below: label) }
            else { style.addLayer(layer) }
        }
    }

    func apply(dark: Bool) {
        guard dark != self.dark else { return }
        self.dark = dark
        func color(_ rgb: UInt32) -> NSExpression {
            NSExpression(forConstantValue: UIColor(red: CGFloat(rgb >> 16) / 255,
                green: CGFloat((rgb >> 8) & 255) / 255, blue: CGFloat(rgb & 255) / 255, alpha: 1))
        }
        let paint = SpectorRoadPaint(dark: dark)
        casing.lineColor = color(role == .other ? (dark ? 0x162232 : 0xffffff) : paint.border)
        casing.lineWidth = NSExpression(mglJSONObject: paint.outerWidth)
        switch role {
        case .selected: stroke.lineColor = color(paint.line)
        case .other: stroke.lineColor = color(dark ? 0x8194ad : 0x75859e)
        case .walk:
            casing.lineColor = color(dark ? 0x152233 : 0xffffff)
            casing.lineWidth = NSExpression(forConstantValue: 6.5)
            stroke.lineColor = color(dark ? 0x79f0dc : 0x006b60)
            stroke.lineWidth = NSExpression(forConstantValue: 3.5)
            stroke.lineDashPattern = NSExpression(forConstantValue: [0.45, 1.85])
            return
        case .section: stroke.lineColor = color(dark ? 0xffbf52 : 0xa43070)
        }
        stroke.lineWidth = NSExpression(mglJSONObject: paint.width)
    }

    func contains(_ point: CGPoint, in map: MLNMapView) -> Bool {
        !map.visibleFeatures(at: point, styleLayerIdentifiers: [casing.identifier, stroke.identifier]).isEmpty
    }

    func replace(with route: [GeoPoint]) {
        guard !route.isEmpty else { source.shape = nil; return }
        var coordinates = route.map(\.coordinate)
        let count = UInt(coordinates.count)
        source.shape = MLNPolylineFeature(coordinates: &coordinates, count: count)
    }
}

/// Traffic is purely visual. The blue route remains the sole geometry used
/// for taps, progress, map matching and guidance. With no current observations
/// MapLibre draws the unchanged route and no closure annotations.
@MainActor
private final class SpectorTrafficLayers {
    typealias Kind = SpectorTrafficOverlay.Kind
    private var sources: [Kind: MLNShapeSource] = [:]
    private var strokes: [Kind: MLNLineStyleLayer] = [:]
    private var patterns: [Kind: MLNLineStyleLayer] = [:]
    private var outline: MLNLineStyleLayer?
    private var dark: Bool?
    private var differentiated: Bool?

    init(style: MLNStyle, section: MLNStyleLayer?) {
        let prefix = "spector-ios-traffic-" + UUID().uuidString
        let label = style.layers.first { $0 is MLNSymbolStyleLayer }
        for kind in Kind.allCases {
            let id = prefix + "-" + kind.rawValue
            let source = MLNShapeSource(identifier: id, shape: nil, options: [.simplificationTolerance: 0])
            style.addSource(source)
            sources[kind] = source
            // Keep focused turns visible. Actual closures always take priority.
            let above = kind == .closed ? label : (section ?? label)
            func line(_ name: String) -> MLNLineStyleLayer {
                let layer = MLNLineStyleLayer(identifier: id + name, source: source)
                layer.lineCap = NSExpression(forConstantValue: "butt")
                layer.lineJoin = NSExpression(forConstantValue: "round")
                if let above { style.insertLayer(layer, below: above) }
                else { style.addLayer(layer) }
                return layer
            }
            if kind == .closed { outline = line("-border") }
            strokes[kind] = line("-stroke")

            // Extra non-colour cues for Differentiate Without Color.
            // Closures always have a striped centre, even when zoomed out.
            if kind != .flowing {
                let stripe = line("-pattern")
                let pattern: [Double]
                switch kind {
                case .closed: pattern = [1.7, 2.1]
                case .heavy: pattern = [0.8, 4]
                default: pattern = [4, 6]
                }
                stripe.lineWidth = NSExpression(forConstantValue: kind == .closed ? 2.2 : 1.8)
                stripe.lineColor = NSExpression(forConstantValue: UIColor.white)
                stripe.lineDashPattern = NSExpression(forConstantValue: pattern)
                patterns[kind] = stripe
            }
        }
    }

    func apply(dark: Bool, differentiate: Bool) {
        if differentiated != differentiate {
            differentiated = differentiate
            for (kind, pattern) in patterns { pattern.isVisible = kind == .closed || differentiate }
        }
        guard self.dark != dark else { return }
        self.dark = dark
        func ink(_ rgb: UInt32) -> NSExpression {
            NSExpression(forConstantValue: UIColor(red: CGFloat(rgb >> 16) / 255,
                green: CGFloat((rgb >> 8) & 255) / 255, blue: CGFloat(rgb & 255) / 255, alpha: 1))
        }
        strokes[.flowing]?.lineColor = ink(dark ? 0x28d5a0 : 0x008267)
        strokes[.slow]?.lineColor = ink(dark ? 0xffc34a : 0xd98000)
        strokes[.heavy]?.lineColor = ink(dark ? 0xff714f : 0xcf381a)
        strokes[.closed]?.lineColor = ink(dark ? 0xe02952 : 0xb8113a)
        let paint = SpectorRoadPaint(dark: dark)
        for stroke in strokes.values { stroke.lineWidth = NSExpression(mglJSONObject: paint.width) }
        outline?.lineColor = ink(paint.border)
        outline?.lineWidth = NSExpression(mglJSONObject: paint.outerWidth)
    }

    func replace(_ drawing: SpectorTrafficOverlay.Drawing?, previous: SpectorTrafficOverlay.Drawing?) {
        for (kind, source) in sources {
            // As the driver advances, most of the line can remain untouched.
            guard drawing?.lines[kind] != previous?.lines[kind] else { continue }
            guard let paths = drawing?.lines[kind], !paths.isEmpty else { source.shape = nil; continue }
            let parts = paths.map { path -> MLNPolyline in
                var coordinates = path.map(\.coordinate)
                let count = UInt(coordinates.count)
                return MLNPolyline(coordinates: &coordinates, count: count)
            }
            source.shape = MLNMultiPolyline(polylines: parts)
        }
    }
}

private final class SpectorClosureAnnotation: MLNPointAnnotation {}

/// Runs only during a bounded transition. The run loop owns the link. Its
/// target holds a weak reference back to the link and never retains the map.
@MainActor
final class VehicleFrameDriver: NSObject {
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
    var bearing: Double? = nil
}

/// The only Spector Maps renderer. Its inputs contain public map resources and
/// display-only coordinates, not pairing credentials.
struct SpectorNativeMap: UIViewRepresentable {
    let styleURL: URL
    // A retiring regional directory remains readable until its native map
    // and coordinator have stopped asking for tiles and fonts.
    var packLease: AtlasPackLease? = nil
    let camera: SpectorMapCamera
    var markers: [SpectorMapMarker] = []
    var approach: PassengerApproach? = nil
    var route: [GeoPoint] = []
    var traffic: SpectorTrafficOverlay? = nil
    var alternative: [GeoPoint] = []
    var onAlternative: (() -> Void)? = nil
    var focusSection: AtlasRoadSection? = nil
    var vehicle: VehicleObservation? = nil
    var viewportInsets: UIEdgeInsets? = nil
    var pinMonitor: SpectorPinMonitor? = nil
    var onCenter: (GeoPoint) -> Void = { _ in }
    var onMoving: (Bool) -> Void = { _ in }
    var onViewport: (GeoPoint, Double) -> Void = { _, _ in }
    var vehicleTitle = ""
    var reduceMotion = false
    var atlasRegion: AtlasCatalog.Region? = nil
    var atlasLanguage: String? = nil
    var onAtlasTap: ((AtlasHit) -> Void)? = nil
    var entranceBadges: [AtlasDoorBadge] = []
    var onEntranceTap: ((AtlasDoorBadge.Tap) -> Void)? = nil
    var discoveryMarkers: [AtlasDiscoveryMarker] = []
    var onDiscoveryTap: ((AtlasDiscoveryMarker.Tap) -> Void)? = nil
    var routeDark = false
    var onGuideGesture: (() -> Void)? = nil
    var onStatus: (Bool) -> Void
    @Environment(\.locale) private var locale
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.accessibilityDifferentiateWithoutColor) private var differentiate

    func makeCoordinator() -> Coordinator { Coordinator(parent: self) }
    func makeUIView(context: Context) -> MLNMapView {
        let view = MLNMapView(frame: .zero, styleURL: styleURL)
        view.backgroundColor = routeDark ? UIColor(red: 0.06, green: 0.11, blue: 0.18, alpha: 1) : .systemGray6
        pinMonitor?.attach(view)
        if viewportInsets != nil { view.automaticallyAdjustsContentInset = false }
        view.delegate = context.coordinator
        if onGuideGesture != nil {
            for gesture in view.gestureRecognizers ?? [] where gesture is UIPanGestureRecognizer ||
                gesture is UIPinchGestureRecognizer || gesture is UIRotationGestureRecognizer || gesture is UITapGestureRecognizer {
                gesture.addTarget(context.coordinator, action: #selector(Coordinator.guideGesture(_:)))
            }
            view.accessibilityIdentifier = "drive.map"
        }
        context.coordinator.position(view, camera)
        context.coordinator.lastCamera = camera
        view.isPitchEnabled = atlasRegion?.overview == false
        if onGuideGesture == nil { view.accessibilityIdentifier = atlasRegion == nil ? "ride.map" : "atlas.canvas" }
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
                tap.delegate = context.coordinator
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
            coordinator.clearTraffic(view)
            coordinator.parent.pinMonitor?.detach(view)
            return
        }
        coordinator.parent = self
        coordinator.updateInsets(view)
        if coordinator.lastCamera != camera {
            coordinator.position(view, camera)
            coordinator.lastCamera = camera
        }
        coordinator.updateOverlays(view)
    }

    static func dismantleUIView(_ uiView: MLNMapView, coordinator: Coordinator) {
        coordinator.active = false
        coordinator.stopVehicle(uiView)
        coordinator.clearTraffic(uiView)
        coordinator.parent.pinMonitor?.detach(uiView)
        uiView.delegate = nil
        coordinator.parent.packLease = nil
    }

    @MainActor
    final class Coordinator: NSObject, MLNMapViewDelegate, UIGestureRecognizerDelegate {
        private let frames = VehicleFrameDriver()
        private var motion = VehicleMotion()
        private var vehicleMarker: SpectorPointAnnotation?
        private var drivingFrames = false
        var active = true
        var parent: SpectorNativeMap
        var lastCamera: SpectorMapCamera?
        private var annotations: [SpectorMapMarker.Kind: SpectorPointAnnotation] = [:]
        private var doorAnnotations: [SpectorDoorAnnotation] = []
        private var shownBadges: [AtlasDoorBadge] = []
        private var discoveryAnnotations: [SpectorDiscoveryAnnotation] = []
        private var shownPlaces: [AtlasDiscoveryMarker] = []
        private var walkLayers: SpectorRouteLayers?
        private var lastWalk: [GeoPoint] = []
        private var routeLayers: SpectorRouteLayers?
        private var lastRoute: [GeoPoint] = []
        private var shownTraffic: SpectorTrafficOverlay?
        private var trafficDrawing: SpectorTrafficOverlay.Drawing?
        private var trafficLayers: SpectorTrafficLayers?
        private var closureSigns: [GeoPoint: SpectorClosureAnnotation] = [:]
        private var trafficValue: String?
        private var expiry: Task<Void, Never>?
        private var secondaryLayers: SpectorRouteLayers?
        private var lastAlternative: [GeoPoint] = []
        private var sectionLayers: SpectorRouteLayers?
        private var lastSection: Int?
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
        // MapLibre can also see a marker under the finger. Let the atlas
        // resolve crowded doors by distance, even above an existing A/B pin.
        func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer,
                               shouldRecognizeSimultaneouslyWith otherGestureRecognizer: UIGestureRecognizer) -> Bool {
            guard !shownBadges.isEmpty || !shownPlaces.isEmpty, let tap = otherGestureRecognizer as? UITapGestureRecognizer else { return false }
            return tap.numberOfTapsRequired == 1 && tap.numberOfTouchesRequired == 1
        }

        @objc fileprivate func guideGesture(_ gesture: UIGestureRecognizer) {
            guard active, !failed, gesture.state == .began ||
                    (gesture.state == .ended && (gesture as? UITapGestureRecognizer)?.numberOfTapsRequired == 2)
            else { return }
            parent.onGuideGesture?()
        }

        fileprivate func position(_ view: MLNMapView, _ camera: SpectorMapCamera) {
            if let bearing = camera.bearing, bearing.isFinite, parent.onGuideGesture != nil {
                let close = lastCamera.map { AtlasRoutePlan.separation($0.center, camera.center) < 90 } ?? false
                view.setCenter(camera.center.coordinate, zoomLevel: camera.zoom, direction: bearing,
                               animated: close && ready && !parent.reduceMotion)
            } else {
                view.setCenter(camera.center.coordinate, zoomLevel: camera.zoom, animated: false)
            }
        }

        @objc fileprivate func atlasTap(_ gesture: UITapGestureRecognizer) {
            guard active, rendered, styleLoaded, !failed, !moving, gesture.state == .ended,
                  let view = gesture.view as? MLNMapView, let region = parent.atlasRegion else { return }
            let pixel = gesture.location(in: view)
            let point = GeoPoint(view.convert(pixel, toCoordinateFrom: view))
            guard region.contains(point) else { return }
            // Resolve overlap in screen space. Never auto-select an arbitrary
            // entrance when multiple symbols cover the same tap.
            if let action = parent.onEntranceTap, !shownBadges.isEmpty {
                let distances = shownBadges.map { badge -> (AtlasDoor, Double) in
                    let p = view.convert(badge.door.point.coordinate, toPointTo: view)
                    return (badge.door, Double(hypot(p.x - pixel.x, p.y - pixel.y)))
                }
                let tap = AtlasDoorBadge.hit(distances)
                if tap != .miss { action(tap); return }
            }

            if let action = parent.onDiscoveryTap, !shownPlaces.isEmpty {
                let distances = shownPlaces.map { marker -> (Int, Double) in
                    let p = view.convert(marker.place.point.coordinate, toPointTo: view)
                    return (marker.number, Double(hypot(p.x - pixel.x, p.y - pixel.y)))
                }
                let tap = AtlasDiscoveryMarker.hit(distances)
                if tap != .miss { action(tap); return }
            }

            func hit(_ kind: String, _ layers: Set<String>) -> AtlasHit? {
                for feature in view.visibleFeatures(at: pixel, styleLayerIdentifiers: layers) {
                    let data = feature.attributes
                    // A standalone entrance feature has no authoritative site ID.
                    if data["class"] as? String == "mapped_entrance" { continue }
                    let identity = (data["osm_id"] as? String) ?? (data["source_id"] as? String)
                    let footprint = kind == "building" ? feature.identifier as? String : nil
                    let key = identity ?? footprint.flatMap { $0.hasPrefix("way:") || $0.hasPrefix("relation:") ? $0 : nil }
                    let title = AtlasPlace.tileTitle(data, language: parent.atlasLanguage ?? "en")
                    if kind == "place" && title == nil { continue }
                    let source = kind == "estimate" ? "Microsoft · Overture" :
                        ((data["source_attribution"] as? String) ?? (data["source_id"] == nil ? "OpenStreetMap" : "Overture"))
                    let height = (data["height_m"] as? NSNumber)?.doubleValue
                    return AtlasHit(id: kind == "estimate" ? nil : key, kind: kind, title: title,
                                    point: point, number: data["number"] as? String, source: source, height: height)
                }
                return nil
            }

            let building = region.overview ? nil :
                (hit("building", ["buildings", "building-measured-height", "spector-footprints-v1"])
                    ?? hit("estimate", ["estimated-footprints"]))
            var address = region.overview ? nil : hit("address", ["house-numbers"])
            if let building, building.id == address?.id { address?.height = building.height }
            var named = hit("place", region.overview ? ["settlement-labels"] :
                ["destination-labels", "local-hotel-labels", "overture-labels", "landmark-labels",
                 "landmark-icons", "place-dots", "settlement-labels"])
            if let building, building.id == named?.id { named?.height = building.height }
            if let choose = parent.onAlternative, !lastAlternative.isEmpty,
               shownBadges.isEmpty, shownPlaces.isEmpty, address == nil, named == nil, building == nil,
               parent.markers.allSatisfy({ $0.kind != .selection }),
               secondaryLayers?.contains(pixel, in: view) == true, routeLayers?.contains(pixel, in: view) == false {
                choose()
                return
            }
            let road = hit("road", region.overview ? ["highway-labels"] : ["road-labels"])
            parent.onAtlasTap?(AtlasHit.pick(address: address, named: named, footprint: building, road: road, at: point))
        }

        private func updateDiscovery(_ view: MLNMapView) {
            guard shownPlaces != parent.discoveryMarkers else { return }
            for item in discoveryAnnotations { view.removeAnnotation(item) }
            discoveryAnnotations.removeAll(keepingCapacity: true)
            shownPlaces = parent.discoveryMarkers
            for marker in shownPlaces.reversed() {
                let item = SpectorDiscoveryAnnotation()
                item.coordinate = marker.place.point.coordinate
                item.number = marker.number
                item.title = String(marker.number) + " · " + marker.place.title
                discoveryAnnotations.append(item)
                view.addAnnotation(item)
            }
        }

        private func discoveryImage(_ number: Int, in view: MLNMapView) -> MLNAnnotationImage {
            let key = "spector-discovery-\(number)"
            if let cached = view.dequeueReusableAnnotationImage(withIdentifier: key) { return cached }
            let size = CGSize(width: 34, height: 34)
            let image = UIGraphicsImageRenderer(size: size).image { _ in
                let rect = CGRect(origin: .zero, size: size)
                UIColor.white.setFill()
                UIBezierPath(ovalIn: rect).fill()
                UIColor(red: 0.08, green: 0.31, blue: 0.79, alpha: 1).setFill()
                UIBezierPath(ovalIn: rect.insetBy(dx: 2.5, dy: 2.5)).fill()
                let label = String(number) as NSString
                let attributes: [NSAttributedString.Key: Any] = [
                    .font: UIFont.monospacedDigitSystemFont(ofSize: 15, weight: .bold),
                    .foregroundColor: UIColor.white
                ]
                let box = label.size(withAttributes: attributes)
                label.draw(at: CGPoint(x: (size.width - box.width) / 2, y: (size.height - box.height) / 2),
                           withAttributes: attributes)
            }
            let marker = MLNAnnotationImage(image: image, reuseIdentifier: key)
            marker.isEnabled = false
            return marker
        }

        private func updateDoors(_ view: MLNMapView) {
            guard parent.entranceBadges != shownBadges else { return }
            for annotation in doorAnnotations { view.removeAnnotation(annotation) }
            doorAnnotations.removeAll()
            shownBadges = parent.entranceBadges
            // Draw the chosen entrance last. Numbering always follows the list.
            for badge in shownBadges.filter({ !$0.selected }) + shownBadges.filter({ $0.selected }) {
                let annotation = SpectorDoorAnnotation()
                annotation.coordinate = badge.door.point.coordinate
                annotation.badge = badge
                annotation.title = String(badge.number)
                doorAnnotations.append(annotation)
                view.addAnnotation(annotation)
            }
        }

        private func doorImage(_ badge: AtlasDoorBadge, in view: MLNMapView) -> MLNAnnotationImage {
            let key = "entrance-\(badge.number)-\(badge.selected)-\(badge.door.main)"
            if let cached = view.dequeueReusableAnnotationImage(withIdentifier: key) { return cached }
            let size: CGFloat = badge.selected ? 36 : 29
            let rect = CGRect(x: 0, y: 0, width: size, height: size)
            let image = UIGraphicsImageRenderer(size: rect.size).image { _ in
                let ink = UIColor(red: 0.08, green: 0.14, blue: 0.28, alpha: 1)
                let blue = UIColor(red: 0.10, green: 0.32, blue: 0.89, alpha: 1)
                UIColor.white.setFill()
                UIBezierPath(ovalIn: rect).fill()
                (badge.selected ? blue : ink).setFill()
                UIBezierPath(ovalIn: rect.insetBy(dx: 2, dy: 2)).fill()
                if !badge.selected {
                    UIColor.white.setFill()
                    UIBezierPath(ovalIn: rect.insetBy(dx: 4, dy: 4)).fill()
                }
                let text = String(badge.number) as NSString
                let attributes: [NSAttributedString.Key: Any] = [
                    .font: UIFont.monospacedDigitSystemFont(ofSize: badge.selected ? 16 : 12, weight: .bold),
                    .foregroundColor: badge.selected ? UIColor.white : ink
                ]
                let bounds = text.size(withAttributes: attributes)
                text.draw(at: CGPoint(x: (size - bounds.width) / 2, y: (size - bounds.height) / 2),
                          withAttributes: attributes)
            }
            let marker = MLNAnnotationImage(image: image, reuseIdentifier: key)
            marker.isEnabled = false // The atlas recognizer owns selection and the list.
            return marker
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
            if let walkLayers {
                let points = parent.approach?.walk ?? []
                if points != lastWalk {
                    lastWalk = SpectorRoadGeometry.accepts(points) ? points : []
                    walkLayers.replace(with: lastWalk)
                }
                walkLayers.apply(dark: parent.routeDark)
            }
            let changedRoute = lastRoute != parent.route
            if changedRoute {
                // Withhold an invalid path from the motion matcher too. Never
                // drop a vertex and connect its neighbours across a gap.
                lastRoute = SpectorRoadGeometry.accepts(parent.route) ? parent.route : []
                routeLayers?.replace(with: lastRoute)
            }
            routeLayers?.apply(dark: parent.routeDark)
            if let sectionLayers {
                if changedRoute || lastSection != parent.focusSection?.id {
                    lastSection = parent.focusSection?.id
                    if let part = parent.focusSection, part.id >= 0, part.id < part.lastVertex,
                       part.lastVertex < lastRoute.count {
                        sectionLayers.replace(with: Array(lastRoute[part.id...part.lastVertex]))
                    } else { sectionLayers.replace(with: []) }
                }
                sectionLayers.apply(dark: parent.routeDark)
            }
            if let secondaryLayers {
                let candidate = lastRoute.isEmpty && parent.onGuideGesture == nil ? [] : parent.alternative
                if candidate != lastAlternative {
                    lastAlternative = SpectorRoadGeometry.accepts(candidate) ? candidate : []
                    secondaryLayers.replace(with: lastAlternative)
                }
                secondaryLayers.apply(dark: parent.routeDark)
            }

            // The passenger map has one pin per role. MapLibre observes
            // coordinate changes, so only publish measured positions.
            var visible = Set<SpectorMapMarker.Kind>()
            for marker in parent.markers where marker.kind != .vehicle && marker.point.isValid {
                guard visible.insert(marker.kind).inserted else { continue }
                // These are upright MapLibre annotations. Correct the road
                // direction once, after the map settles, including rotation.
                var angle: Int?
                if parent.pinMonitor != nil, let heading = parent.approach?.bearing,
                   (0..<360).contains(heading), view.direction.isFinite, !moving {
                    let north = Int(view.direction.truncatingRemainder(dividingBy: 360).rounded())
                    angle = (heading - north + 360) % 360
                }
                if let old = annotations[marker.kind], old.approachAngle != angle {
                    view.removeAnnotation(old)
                    annotations.removeValue(forKey: marker.kind)
                }
                if let annotation = annotations[marker.kind] {
                    if annotation.title != marker.title { annotation.title = marker.title }
                    if GeoPoint(annotation.coordinate) != marker.point {
                        annotation.coordinate = marker.point.coordinate
                    }
                    continue
                }
                let annotation = SpectorPointAnnotation()
                annotation.kind = marker.kind
                annotation.approachAngle = angle
                annotation.coordinate = marker.point.coordinate
                annotation.title = marker.title
                annotations[marker.kind] = annotation
                view.addAnnotation(annotation)
            }
            for key in annotations.keys.filter({ !visible.contains($0) }) {
                if let previous = annotations.removeValue(forKey: key) { view.removeAnnotation(previous) }
            }
            updateDoors(view)
            updateDiscovery(view)
            updateVehicle(view)
            updateTraffic(view, routeChanged: changedRoute)
        }

        private func updateTraffic(_ view: MLNMapView, routeChanged: Bool) {
            guard parent.scenePhase == .active, let traffic = parent.traffic, traffic.expiresAt > Date(),
                  let style = view.style else { clearTraffic(view); return }

            if routeChanged || shownTraffic != traffic {
                // Check the original route, too. A rejected path must never
                // look like a valid empty-map request for standalone closures.
                guard lastRoute == parent.route, let drawing = traffic.drawing(for: lastRoute) else {
                    clearTraffic(view)
                    return
                }
                if trafficLayers == nil {
                    trafficLayers = SpectorTrafficLayers(style: style, section: sectionLayers?.bottom)
                }
                trafficLayers?.replace(drawing, previous: trafficDrawing)
                trafficDrawing = drawing
                if traffic.expiresAt != shownTraffic?.expiresAt {
                    scheduleExpiry(traffic.expiresAt, in: view)
                }
                shownTraffic = traffic
            }
            trafficLayers?.apply(dark: parent.routeDark, differentiate: parent.differentiate)
            let labels = SpectorTrafficOverlay.Kind.allCases.compactMap { kind -> String? in
                guard trafficDrawing?.lines[kind] != nil else { return nil }
                return SpectorCopy.text(kind.label, locale: parent.locale)
            }.joined(separator: " · ")
            // Respect any existing map accessibility value.
            if view.accessibilityValue == nil || view.accessibilityValue == trafficValue {
                if view.accessibilityValue != labels { view.accessibilityValue = labels }
                trafficValue = labels
            }
            updateClosureSigns(view)
        }

        private func scheduleExpiry(_ deadline: Date, in view: MLNMapView) {
            expiry?.cancel()
            // Expire even on a stationary map with no new network or GPS events.
            expiry = Task { @MainActor [weak self, weak view] in
                while !Task.isCancelled {
                    let remaining = deadline.timeIntervalSinceNow
                    if remaining <= 0 { break }
                    do { try await Task.sleep(for: .seconds(min(remaining, 30))) }
                    catch { return }
                }
                guard !Task.isCancelled, let self, let view, self.shownTraffic?.expiresAt == deadline else { return }
                self.clearTraffic(view)
            }
        }

        fileprivate func clearTraffic(_ view: MLNMapView) {
            guard shownTraffic != nil else { return }
            expiry?.cancel()
            expiry = nil
            shownTraffic = nil
            trafficLayers?.replace(nil, previous: trafficDrawing)
            trafficDrawing = nil
            if let trafficValue, view.accessibilityValue == trafficValue { view.accessibilityValue = nil }
            trafficValue = nil
            for sign in closureSigns.values { view.removeAnnotation(sign) }
            closureSigns.removeAll()
        }

        private func updateClosureSigns(_ view: MLNMapView) {
            guard let drawing = trafficDrawing, !drawing.signs.isEmpty || !closureSigns.isEmpty else { return }
            func pixel(_ point: GeoPoint) -> CGPoint { view.convert(point.coordinate, toPointTo: view) }
            var occupied = annotations.values.map { view.convert($0.coordinate, toPointTo: view) }
            occupied += shownBadges.map { pixel($0.door.point) }
            occupied += shownPlaces.map { pixel($0.place.point) }
            if let vehicleMarker {
                occupied.append(view.convert(vehicleMarker.coordinate, toPointTo: view))
                if let target = parent.vehicle?.point, target.isValid { occupied.append(pixel(target)) }
            }
            if parent.pinMonitor != nil { occupied.append(view.convert(view.centerCoordinate, toPointTo: view)) }
            let visible = drawing.visibleSigns(in: view.bounds.inset(by: view.contentInset),
                                                avoiding: occupied, project: pixel)
            for point in closureSigns.keys.filter({ !visible.contains($0) }) {
                if let old = closureSigns.removeValue(forKey: point) { view.removeAnnotation(old) }
            }
            let label = SpectorCopy.text(SpectorTrafficOverlay.Kind.closed.label, locale: parent.locale)
            for point in visible {
                if let old = closureSigns[point] {
                    if old.title != label { old.title = label }
                    continue
                }
                let sign = SpectorClosureAnnotation()
                sign.title = label
                sign.coordinate = point.coordinate
                closureSigns[point] = sign
                view.addAnnotation(sign)
            }
        }

        private func closureImage(in view: MLNMapView) -> MLNAnnotationImage {
            let key = "spector-closure"
            if let cached = view.dequeueReusableAnnotationImage(withIdentifier: key) { return cached }
            let size = CGSize(width: 26, height: 26)
            let image = UIGraphicsImageRenderer(size: size).image { _ in
                let rim = CGRect(origin: .zero, size: size)
                UIColor.black.withAlphaComponent(0.28).setFill()
                UIBezierPath(ovalIn: rim).fill()
                UIColor.white.setFill()
                UIBezierPath(ovalIn: rim.insetBy(dx: 1, dy: 1)).fill()
                UIColor(red: 0.79, green: 0.06, blue: 0.19, alpha: 1).setFill()
                UIBezierPath(ovalIn: rim.insetBy(dx: 3, dy: 3)).fill()
                UIColor.white.setFill()
                UIBezierPath(roundedRect: CGRect(x: 6, y: 11, width: 14, height: 4), cornerRadius: 1).fill()
            }
            let badge = MLNAnnotationImage(image: image, reuseIdentifier: key)
            badge.isEnabled = false
            return badge
        }

        // During short playback, check only the ten visible signs. Restore
        // the full set at rest instead of laying out the route each frame.
        private func protectVehicle(_ point: GeoPoint, in view: MLNMapView) {
            guard !closureSigns.isEmpty else { return }
            let p = view.convert(point.coordinate, toPointTo: view)
            for sign in closureSigns.keys.filter({ key in
                let q = view.convert(key.coordinate, toPointTo: view)
                return hypot(q.x - p.x, q.y - p.y) < 44
            }) {
                if let old = closureSigns.removeValue(forKey: sign) { view.removeAnnotation(old) }
            }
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
                if self.drivingFrames { self.protectVehicle(point, in: view) }
                else { self.updateClosureSigns(view) }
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
            trafficLayers = nil
            clearTraffic(mapView)
            // Secondary line goes underneath the selected route and labels.
            // Never pass it to the vehicle matcher or a passenger surface.
            secondaryLayers = parent.onAtlasTap == nil && parent.onGuideGesture == nil
                ? nil : SpectorRouteLayers(style: style, role: .other)
            lastAlternative = []
            walkLayers = parent.pinMonitor == nil ? nil : SpectorRouteLayers(style: style, role: .walk)
            lastWalk = []
            routeLayers = SpectorRouteLayers(style: style)
            sectionLayers = parent.onAlternative == nil ? nil : SpectorRouteLayers(style: style, role: .section)
            lastSection = nil
            lastRoute = []
            styleLoaded = true
            updateInsets(mapView)
            updateOverlays(mapView)
            if rendered && !moving { publishViewport(mapView) }
        }
        func mapViewDidFinishRenderingMap(_ mapView: MLNMapView, fullyRendered: Bool) {
            guard active, !failed, fullyRendered, !rendered else { return }
            updateInsets(mapView)
            rendered = true
            updateClosureSigns(mapView)
            if !moving { publishViewport(mapView) }
        }
        func mapViewDidFailLoadingMap(_ mapView: MLNMapView, withError error: Error) {
            guard active, !failed else { return }
            failed = true
            stopVehicle(mapView)
            clearTraffic(mapView)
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
            if parent.approach != nil { updateOverlays(mapView) }
            updateClosureSigns(mapView)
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
        func mapView(_ mapView: MLNMapView, annotationCanShowCallout annotation: MLNAnnotation) -> Bool {
            !(annotation is SpectorDoorAnnotation) && !(annotation is SpectorDiscoveryAnnotation) && !(annotation is SpectorClosureAnnotation)
        }
        func mapView(_ mapView: MLNMapView, imageFor annotation: MLNAnnotation) -> MLNAnnotationImage? {
            if annotation is SpectorClosureAnnotation { return closureImage(in: mapView) }
            if let item = annotation as? SpectorDiscoveryAnnotation { return discoveryImage(item.number, in: mapView) }
            if let badge = (annotation as? SpectorDoorAnnotation)?.badge { return doorImage(badge, in: mapView) }
            guard let marker = annotation as? SpectorPointAnnotation else { return nil }
            if let angle = marker.approachAngle {
                let key = "spector-approach-" + marker.kind.rawValue + "-" + String(angle)
                if let saved = mapView.dequeueReusableAnnotationImage(withIdentifier: key) { return saved }
                let image = UIGraphicsImageRenderer(size: CGSize(width: 36, height: 36)).image { ctx in
                    UIColor.white.setFill()
                    UIBezierPath(ovalIn: CGRect(x: 0, y: 0, width: 36, height: 36)).fill()
                    let fill = marker.kind == .pickup ? UIColor(red: 0.02, green: 0.4, blue: 0.33, alpha: 1) : UIColor.black
                    fill.setFill()
                    UIBezierPath(ovalIn: CGRect(x: 2, y: 2, width: 32, height: 32)).fill()
                    let cg = ctx.cgContext
                    cg.translateBy(x: 18, y: 18)
                    cg.rotate(by: CGFloat(angle) * .pi / 180)
                    let arrow = UIBezierPath()
                    arrow.move(to: CGPoint(x: 0, y: -11))
                    arrow.addLine(to: CGPoint(x: 8, y: 8))
                    arrow.addLine(to: CGPoint(x: 0, y: 4))
                    arrow.addLine(to: CGPoint(x: -8, y: 8))
                    arrow.close()
                    UIColor.white.setFill()
                    arrow.fill()
                }
                return MLNAnnotationImage(image: image, reuseIdentifier: key)
            }
            let reuse = "spector-" + marker.kind.rawValue
            if let saved = mapView.dequeueReusableAnnotationImage(withIdentifier: reuse) { return saved }
            if marker.kind == .navigator {
                // The driving camera already aligns the road to the top.
                // Free pan and overview use the neutral fixed-position dot.
                let image = UIGraphicsImageRenderer(size: CGSize(width: 42, height: 42)).image { _ in
                    let disk = UIBezierPath(ovalIn: CGRect(x: 2, y: 2, width: 38, height: 38))
                    UIColor.white.setFill()
                    disk.fill()
                    UIColor(red: 0.02, green: 0.33, blue: 0.89, alpha: 1).setFill()
                    UIBezierPath(ovalIn: CGRect(x: 5, y: 5, width: 32, height: 32)).fill()
                    let arrow = UIBezierPath()
                    arrow.move(to: CGPoint(x: 21, y: 9))
                    arrow.addLine(to: CGPoint(x: 31, y: 31))
                    arrow.addLine(to: CGPoint(x: 21, y: 26))
                    arrow.addLine(to: CGPoint(x: 11, y: 31))
                    arrow.close()
                    UIColor.white.setFill()
                    arrow.fill()
                }
                let badge = MLNAnnotationImage(image: image, reuseIdentifier: reuse)
                badge.isEnabled = false
                return badge
            }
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
            case .rawFix, .matchedFix, .navigator: return nil
            case .selection: symbol = "mappin"; fill = .systemIndigo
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
    var approach: PassengerApproach? = nil
    var route: [GeoPoint] = []
    var traffic: SpectorTrafficOverlay? = nil
    var vehicle: VehicleObservation? = nil
    var viewportInsets: UIEdgeInsets? = nil
    var pinMonitor: SpectorPinMonitor? = nil
    var onCenter: (GeoPoint) -> Void = { _ in }
    var onMoving: (Bool) -> Void = { _ in }
    var onAvailability: (Bool) -> Void = { _ in }
    var onVisibleRegion: (GeoPoint, Double) -> Void = { _, _ in }
    // The main ride map is behind a persistent sheet. Let that sheet present
    // both choices so UIKit never tries to present from a covered controller.
    var handoffHost: Binding<MapHandoff?>? = nil
    var switchToApple: (() -> Void)? = nil
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.locale) private var locale
    var appearance = MapAppearance()
    @State private var loaded: Bool?
    @State private var handoff: MapHandoff?

    private var externalTarget: MapHandoff {
        .target(from: markers.first(where: { $0.kind == .pickup })?.point,
                to: markers.first(where: { $0.kind == .destination })?.point,
                center: lastViewport?.center ?? camera.center, zoom: lastViewport?.zoom ?? camera.zoom)
    }
    @State private var visibleCenter: GeoPoint?
    @State private var attempt = UUID()
    @State private var lastViewport: SpectorMapCamera?
    @State private var preservedCamera: SpectorMapCamera?
    @State private var styleURL: URL?
    private var language: String { locale.language.languageCode?.identifier ?? "en" }
    private var dark: Bool { appearance.dark && release.style_ar_dark != nil }
    private var styleKey: String {
        release.style(language: language, dark: dark).absoluteString + (appearance.driving ? "|drive" : "|style")
    }

    private func renderer(_ rendererStyle: URL) -> some View {
        let rendererAttempt = attempt
        let showOverlays = loaded == true
        return SpectorNativeMap(styleURL: rendererStyle, camera: preservedCamera ?? camera,
                                markers: showOverlays ? markers : [], approach: showOverlays ? approach : nil,
                                route: showOverlays ? route : [],
                                traffic: showOverlays ? traffic : nil,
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
        }, vehicleTitle: SpectorCopy.text("active.vehicle", locale: locale), reduceMotion: reduceMotion, routeDark: dark) { value in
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
            if loaded != false, let styleURL { renderer(styleURL) }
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
                            styleURL = nil; loaded = nil; visibleCenter = nil; onAvailability(false); attempt = UUID()
                        }.buttonStyle(.borderedProminent)
                        if let switchToApple {
                            Button(SpectorCopy.text("handoff.open", locale: locale), action: switchToApple).buttonStyle(.bordered)
                        } else {
                            MapHandoffButton(target: externalTarget, pending: handoffHost ?? $handoff).buttonStyle(.bordered)
                        }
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
        .mapHandoff($handoff)
        .task(id: attempt) {
            let revision = attempt
            do {
                let prepared = try await release.passengerStyle(language: language, dark: dark, driving: appearance.driving)
                guard !Task.isCancelled, revision == attempt else { return }
                styleURL = prepared
            } catch {
                guard !Task.isCancelled, revision == attempt else { return }
                loaded = false; onAvailability(false)
                return
            }
            // Some transport failures surface only as a missing render callback.
            try? await Task.sleep(for: .seconds(25))
            guard !Task.isCancelled, loaded == nil else { return }
            loaded = false; onAvailability(false)
        }
        .onChange(of: styleKey) { _, _ in
            styleURL = nil
            preservedCamera = lastViewport ?? preservedCamera
            visibleCenter = nil
            loaded = nil; onAvailability(false); attempt = UUID()
        }
        .onChange(of: camera) { _, _ in preservedCamera = nil; lastViewport = nil }
    }
}

@MainActor
struct SpectorMapPreview: View {
    let origin: PassengerOrigin
    var initialZoom: Double = 12
    @Environment(\.locale) private var locale
    @State private var release: SpectorMapRelease?
    @State private var camera: SpectorMapCamera?
    @State private var failed = false
    @State private var retry = UUID()
    @State private var handoff: MapHandoff?
    @State private var visibleArea: MapHandoff?
    var body: some View {
        Group {
            if let release, let camera {
                SpectorMapSurface(release: release, camera: camera, onVisibleRegion: { point, zoom in
                    visibleArea = .camera(point, zoom)
                }, handoffHost: $handoff)
            } else if failed {
                VStack(spacing: 12) {
                    Text(verbatim: SpectorCopy.text("map.spectorUnavailable", locale: locale))
                    Button(SpectorCopy.text("common.retry", locale: locale)) { retry = UUID() }
                    MapHandoffButton(target: .browse, pending: $handoff)
                }.padding()
            } else { ProgressView() }
        }
        .mapHandoff($handoff)
        .toolbar {
            if let release {
                ToolbarItem(placement: .primaryAction) {
                    PassengerAppearanceMenu(release: release,
                        target: visibleArea ?? camera.map { .camera($0.center, $0.zoom) }, handoff: $handoff)
                }
            }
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

/// Both renderers observe exactly the same confirmed Spector data.
 /// Only the explicit map control can change the passenger basemap.
@MainActor
struct ConnectedPassengerMap: View {
    @ObservedObject var store: TripStore
    @ObservedObject var viewport: RideViewport
    @ObservedObject var location: LocationProvider
    let release: SpectorMapRelease
    var traffic: SpectorTrafficOverlay? = nil
    let viewportInsets: UIEdgeInsets
    @Binding var handoff: MapHandoff?
    @Binding var memory: PassengerCameraMemory
    @Binding var provider: PassengerBasemap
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
        let camera = memory.camera(for: viewport.nativeCamera)
        let activeProvider = provider
        let observe: (GeoPoint, Double) -> Void = { point, zoom in
            guard activeProvider == provider, camera.revision == viewport.nativeCamera.revision,
                  point.isValid, zoom.isFinite else { return }
            let reference = viewport.nativeCamera
            memory.visible = .init(center: point, zoom: zoom, revision: reference.revision)
            let moved = abs(point.latitude - reference.center.latitude) > 0.0001 ||
                abs(point.longitude - reference.center.longitude) > 0.0001 || abs(zoom - reference.zoom) > 0.05
            if moved && !viewport.nativeMoved { viewport.nativeMoved = true }
        }
        Group {
            if provider == .apple {
                AppleRideMap(camera: camera, markers: markers, route: store.visibleRoute,
                             vehicle: store.visibleVehicle(), viewportInsets: viewportInsets, onVisibleRegion: observe)
            } else {
                SpectorMapSurface(release: release, camera: camera, markers: markers,
                                  route: store.visibleRoute, traffic: traffic, vehicle: store.visibleVehicle(),
                                  viewportInsets: viewportInsets, onVisibleRegion: observe, handoffHost: $handoff,
                                  switchToApple: { provider = .apple })
            }
        }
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
    private let scope: TaxiPinScope
    @State private var openingScope: TaxiPinScope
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
    @State private var appleRequest: MapHandoff?
    @State private var fixElapsed = false
    @State private var selection: PinSelection
    @State private var sessionElapsed = false
    @State private var fittingPreview: UUID?
    @AccessibilityFocusState private var reviewFocused: Bool

    init(connection: PassengerConnection, service: any PassengerMapService, pickup: Bool,
         start: GeoPoint, source: RidePlace?, initialFix: CLLocation? = nil, selectingStop: Bool = true,
         atlasHint: TaxiEntranceHint? = nil,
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
        let context = TaxiPinScope(connection, pickup: pickup, selectingStop: selectingStop,
                                   start: start, source: source, hint: atlasHint)
        scope = context
        _openingScope = State(initialValue: context)
        let seed = source?.passengerPin
        let requested = seed?.point ?? start
        let point = release.contains(requested) ? requested : release.center
        _camera = State(initialValue: .init(center: point, zoom: release.displayZoom(16), revision: UUID()))
        _selection = State(initialValue: PinSelection(pickup: pickup, gazetteer: release.manifest.gazetteer_sha256,
                                                     source: seed, directed: needsDirection, graph: release.manifest.graph_sha256,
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
    private var sameScope: Bool {
        guard openingScope == scope else { return false }
        if let source = scope.source { return scope.release.contains(source.passengerPin.point) }
        if let hint = scope.hint { return scope.release.contains(hint.point) && hint.point.represents(scope.start) }
        return initialFix == nil || scope.release.contains(scope.start)
    }
    private var usable: Bool {
        enabled && sameScope && !sessionElapsed && connection.expires > Date()
            && scene == .active && loaded && !mapMoving && !expiredFix
    }
    private var entrance: TaxiEntranceHint? {
        guard let hint = scope.hint, let point = selection.request?.point, hint.matches(point) else { return nil }
        return hint
    }
    private var entranceLabel: String? {
        guard let entrance else { return nil }
        let title = "\u{2068}" + entrance.title + "\u{2069}"
        guard let number = entrance.number else { return title }
        return title + " · " + text("atlas.entrance") + " " + number.formatted(.number.locale(locale))
    }
    private var reviewing: Bool { selection.reviewingPin || selection.preview != nil }
    private var preview: RidePlace? { selection.preview?.place }
    private var markers: [SpectorMapMarker] {
        guard let preview else { return [] }
        let side = preview.directedStop.map { " · " + text($0.sideKey) } ?? ""
        return [.init(point: preview.point, title: candidateTitle(preview) + side, kind: pickup ? .pickup : .destination)]
    }
    private func text(_ key: String) -> String { SpectorCopy.text(key, locale: locale) }

    var body: some View {
        let work = selection.request
        let previewWork = selection.preview
        NavigationStack {
            GeometryReader { bounds in
                let inlineAction = type.isAccessibilitySize || bounds.size.height < 400
                VStack(spacing: 0) {
                    // Keep the map frame stable when either endpoint completes.
                    map.frame(height: bounds.size.height * (inlineAction ? 0.38 : 0.53))
                    ScrollView {
                        VStack(alignment: .leading, spacing: 10) {
                            if reviewing, usable, let work, !selection.optionsFailed, !selection.restricted {
                                review(work)
                            } else {
                                summary
                                if let work { suggestions(work) }
                            }
                            if inlineAction { confirmation(work) }
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.horizontal, 16).padding(.vertical, 12)
                    }
                    .id(previewWork?.id ?? selection.review?.id ?? work?.id)
                    .scrollBounceBehavior(.basedOnSize)
                    if !inlineAction {
                        confirmation(work)
                            .padding(.horizontal, 16).padding(.vertical, 8)
                    }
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
            .task(id: connection.expires) {
                let deadline = connection.expires
                sessionElapsed = false
                while deadline > Date() {
                    do { try await Task.sleep(for: .seconds(min(3600, max(0.1, deadline.timeIntervalSinceNow)))) }
                    catch { return }
                }
                guard !Task.isCancelled else { return }
                sessionElapsed = true
                clear()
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
            .mapHandoff($appleRequest)
            .onAppear { settle() }
            .onChange(of: scope) { _, _ in clear(); settle() }
            .onChange(of: language) { _, _ in clear(); settle() }
            .onChange(of: enabled) { _, _ in clear(); settle() }
            .onChange(of: scene) { _, _ in clear(); settle() }
            .onDisappear { clear() }
            .navigationTitle(text(scope.selectingStop ? (pickup ? "address.pickup" : "pin.dropoffTitle") : "address.mapPick"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .primaryAction) { PassengerAppearanceMenu(release: connection.release, target: .pin(preview?.point ?? center ?? camera.center), handoff: $appleRequest) }
                ToolbarItem(placement: .cancellationAction) {
                    Button(text("common.close")) { clear(); dismiss() }
                }
            }
        }
    }

    private var map: some View {
        SpectorMapSurface(release: connection.release, camera: camera, markers: markers,
            approach: usable ? selection.approach : nil, pinMonitor: monitor,
            onCenter: { point in
                // Keep a verified curb across style-only reloads. Confirmation
                // still requires a live, settled renderer at the same pin.
                if center?.represents(point) != true { clear(); center = point }
                settle()
            }, onMoving: { moving in
                mapMoving = moving
                if moving {
                    if fittingPreview == nil || fittingPreview != selection.preview?.id { clear() }
                } else {
                    fittingPreview = nil
                    settle()
                }
            }, onAvailability: { value in
                loaded = value
                if value { settle() }
                else { mapMoving = false }
            }, onVisibleRegion: { _, _ in
                fittingPreview = nil
            }, handoffHost: $appleRequest)
        .overlay {
            if loaded {
                ZStack {
                    Circle().fill(.black).frame(width: 8, height: 8)
                        .overlay(Circle().strokeBorder(.white, lineWidth: 1.5))
                    if preview == nil {
                        Image(systemName: "mappin.circle.fill").font(.system(size: 40))
                            .foregroundStyle(.black).background(.white, in: Circle())
                            .offset(y: mapMoving && !reduceMotion ? -29 : -23)
                            .animation(reduceMotion ? nil : .easeOut(duration: 0.14), value: mapMoving)
                    }
                }
                .allowsHitTesting(false).accessibilityHidden(true)
            }
        }
    }

    @ViewBuilder private var summary: some View {
        if !sameScope {
            Text(verbatim: text("pin.contextChanged"))
        } else if !enabled || sessionElapsed || selection.sessionDenied || connection.expires <= Date() {
            Text(verbatim: text("backend.pairingExpired"))
        } else if expiredFix && !mapMoving {
            Text(verbatim: text("pin.fixExpired")).accessibilityIdentifier("pin.expired")
        } else if selection.outside {
            Text(verbatim: text("map.outsideCoverage")).accessibilityIdentifier("pin.outside")
        } else if !loaded || mapMoving || selection.request == nil {
            Text(verbatim: text("address.mapInstruction")).foregroundStyle(.secondary)
        } else {
            if let entranceLabel {
                Label {
                    Text(verbatim: entranceLabel).font(.headline)
                } icon: {
                    Image(systemName: entrance?.number == nil ? "mappin" : "door.left.hand.open")
                }
                .accessibilityIdentifier("pin.originalEntrance")
            }
            if let fix = fixAtCenter {
                Text(verbatim: String(format: text("pin.accuracy"), locale: locale, max(1, ceil(fix.horizontalAccuracy))))
                    .font(.footnote).foregroundStyle(.secondary)
            }
            if let place = selection.address {
                VStack(alignment: .leading, spacing: 5) {
                    Text(verbatim: place.name).font(entranceLabel == nil ? .headline : .subheadline)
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
                .accessibilityAddTraits(.isHeader)
            ForEach(selection.choices) { candidate in
                let blocked = directed && candidate.directedStop?.confirmable != true
                Button {
                    guard usable, selection.request?.id == work.id,
                          monitor.isSettled(at: work.point) else { return }
                    selection.togglePreview(candidate, requestID: work.id)
                    guard let item = selection.preview, item.place == candidate else { return }
                    if let zoom = monitor.zoomToReveal(candidate.point, centeredAt: work.point, release: scope.release) {
                        fittingPreview = item.id
                        camera = .init(center: work.point, zoom: zoom, revision: UUID())
                    }
                    RideFeedback.changed()
                } label: {
                    SpectorPlaceRow(icon: blocked ? "exclamationmark.circle" : "mappin.circle",
                                    title: candidateTitle(candidate), detail: candidateDetail(candidate), chevron: !blocked)
                }
                .buttonStyle(SpectorPressStyle())
                .disabled(blocked)
                .accessibilityHint(Text(verbatim: text(blocked ? "pin.reviewNeeded" : "pin.reviewHint")))
                .accessibilityIdentifier("pin.candidate")
            }
            if selection.options?.truncated == true {
                Text(verbatim: text("pin.partial")).font(.footnote).foregroundStyle(.secondary)
            }
        }
    }

    @ViewBuilder private func review(_ work: PinSelection.Request) -> some View {
        Text(verbatim: text(pickup ? "pin.reviewPickup" : "pin.reviewDropoff"))
            .font(.headline).accessibilityAddTraits(.isHeader)
            .accessibilityFocused($reviewFocused).onAppear { reviewFocused = true }
        if let item = selection.preview {
            VStack(alignment: .leading, spacing: 6) {
                Text(verbatim: candidateTitle(item.place)).font(.body.weight(.medium))
                if let stop = item.place.directedStop {
                    Text(verbatim: text(stop.sideKey)).font(.body.weight(.semibold))
                        .accessibilityIdentifier("pin.roadSide")
                }
                if let approach = selection.approach {
                    if let bearing = approach.bearing {
                        Label(text("pin.heading") + " · " + bearing.formatted(.number.locale(locale)) + "°",
                              systemImage: "arrow.up.circle")
                            .font(.subheadline.weight(.medium))
                    }
                    if !approach.walk.isEmpty {
                        Label(text("pin.walkPart"), systemImage: "figure.walk")
                            .font(.footnote).foregroundStyle(.secondary)
                    }
                }
                Text(verbatim: candidateDetail(item.place, includeSide: false))
                    .font(.subheadline).foregroundStyle(.secondary)
            }
            .accessibilityElement(children: .combine)
            .accessibilityAddTraits(.isSelected)
            .accessibilityIdentifier("pin.stopDetails")
            previewNotice(item)
        } else if selection.busy {
            HStack {
                ProgressView().controlSize(.small)
                Text(verbatim: text(checkingKey)).font(.subheadline)
            }
        } else if pickup && selection.options?.policy == .airport {
            Text(verbatim: text("pin.airport")).font(.subheadline.weight(.medium))
        }
        if selection.review != nil {
            Text(verbatim: text(selection.reviewNoticeKey))
                .font(.subheadline).fixedSize(horizontal: false, vertical: true)
                .accessibilityIdentifier("pin.stopNotice")
        }
        if let fix = fixAtCenter {
            Text(verbatim: String(format: text("pin.accuracy"), locale: locale, max(1, ceil(fix.horizontalAccuracy))))
                .font(.footnote).foregroundStyle(.secondary)
        }
        let role = preview == nil ? "pin.atMarker" : "pin.originalPoint"
        let label = entranceLabel ?? selection.address?.name ?? coordinates(work.point)
        VStack(alignment: .leading, spacing: 3) {
            Text(verbatim: text(role)).font(.footnote).foregroundStyle(.secondary)
            Text(verbatim: label).font(.subheadline.weight(.medium))
            if label != coordinates(work.point) {
                Text(verbatim: coordinates(work.point)).font(.footnote).foregroundStyle(.secondary)
            }
        }.accessibilityElement(children: .combine)
        Button(text("pin.changeStop")) {
            guard selection.request?.id == work.id else { return }
            fittingPreview = nil
            selection.cancelReview()
            RideFeedback.changed()
        }.frame(minHeight: 44).accessibilityIdentifier("pin.changeStop")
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
        let viewed = selection.review
        let startReview = scope.selectingStop && !reviewing
        let allowed = usable && (viewed != nil || selection.canConfirm && !reviewing)
        let title: String
        if !scope.selectingStop { title = "address.confirmPin" }
        else if startReview && !directed { title = pickup ? "pin.reviewManualPickup" : "pin.reviewDropoff" }
        else { title = directed ? "pin.directedConfirm" : (pickup ? "pin.confirmPickup" : "pin.confirmDropoff") }
        let localTitle = entranceLabel
        let originalName = localTitle ?? (directed ? selection.address?.name : nil)
        let address = selection.address
        return SpectorPrimaryButton(title: title, enabled: allowed) {
            guard usable, let work, selection.request?.id == work.id,
                  monitor.isSettled(at: work.point) else { return }
            if startReview {
                guard !directed, selection.canConfirm else { return }
                selection.reviewPin(work.id)
                RideFeedback.changed()
                return
            }
            if !scope.selectingStop {
                guard let address, let saved = selection.confirm(address, requestID: work.id, language: language,
                    isSettled: { monitor.isSettled(at: $0) }) else { return }
                onPick(saved)
                return
            }
            guard let viewed, let point = selection.confirmReview(viewed, language: language,
                isSettled: { monitor.isSettled(at: $0) }) else { return }
            if let info = point.pickupInfo {
                let coords = coordinates(point.point)
                let detail = point.directedStop.map { text($0.sideKey) + " · " + coords } ?? coords
                var road = RidePlace(id: point.id, name: originalName ?? candidateTitle(point), detail: detail, point: point.point)
                road.directedStop = point.directedStop
                road.sourceID = point.sourceID
                road.sourceGazetteer = point.sourceGazetteer
                road.pickupInfo = info
                road.addressVerified = false
                onPick(road)
            } else if let localTitle {
                // Keep the passenger's entrance visible, without promoting a
                // local label to a server site ID or a verified address.
                var pin = RidePlace(id: point.id, name: localTitle, detail: coordinates(point.point), point: point.point)
                pin.addressVerified = false
                onPick(pin)
            } else {
                onPick(point)
            }
        }.accessibilityIdentifier("address.confirmPin")
    }

    private func coordinates(_ point: GeoPoint) -> String {
        String(format: "\u{2066}%.5f, %.5f\u{2069}", point.latitude, point.longitude)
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

    private func candidateDetail(_ place: RidePlace, includeSide: Bool = true) -> String {
        guard let info = place.pickupInfo else { return place.name }
        var lines: [String] = []
        if let stop = place.directedStop {
            if let warning = stop.warningKey, warning != stop.sideKey { lines.append(text(warning)) }
            if includeSide { lines.append(text(stop.sideKey)) }
        } else if info.fallback_required || !info.hasMappedWalk {
            lines.append(text("pin.approximate"))
        }
        lines.append(String(format: text("mobile.offset"), locale: locale, info.passenger_offset_m))
        if info.hasMappedWalk, let meters = info.walking.distance_m {
            lines.append(String(format: text("pin.pathSegment"), locale: locale, meters))
        }
        if !includeSide, info.hasMappedWalk {
            if let gap = info.walking.passenger_gap_m, gap > 0 {
                lines.append(String(format: text("pin.unmappedPin"), locale: locale, ceil(gap)))
            }
            if let gap = info.walking.road_gap_m, gap > 0 {
                lines.append(String(format: text("pin.unmappedRoad"), locale: locale, ceil(gap)))
            }
        }
        lines.append(coordinates(place.point))
        return lines.joined(separator: " · ")
    }

    private func clear() {
        fittingPreview = nil
        selection.invalidate()
    }
    private func settle() {
        guard usable, let center else { return }
        selection.settle(at: center, language: language, accuracy: directed ? fixAtCenter?.horizontalAccuracy : nil)
    }
}

private extension SpectorPinMonitor {
    /// Never move the passenger pin to fit a vehicle marker. Use the renderer's
    /// projection so rotated maps and very short landscape frames also work.
    @MainActor
    func zoomToReveal(_ road: GeoPoint, centeredAt pin: GeoPoint, release: SpectorMapRelease) -> Double? {
        guard isSettled(at: pin), let view, release.contains(road),
              view.bounds.width > 0, view.bounds.height > 0 else { return nil }
        let pixel = view.convert(road.coordinate, toPointTo: view)
        let x = abs(pixel.x - view.bounds.midX) / max(8, view.bounds.width / 2 - 28)
        let y = abs(pixel.y - view.bounds.midY) / max(8, view.bounds.height / 2 - 54)
        let factor = Double(max(x, y))
        guard factor.isFinite, factor > 1 else { return nil }
        let zoom = release.displayZoom(view.zoomLevel - log2(factor) - 0.1)
        return zoom < view.zoomLevel ? zoom : nil
    }
}
