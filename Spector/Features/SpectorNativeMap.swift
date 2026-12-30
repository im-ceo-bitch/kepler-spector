import SwiftUI
import UIKit
import CoreLocation
import MapLibre
import QuartzCore

@MainActor
enum AtlasPalette {
    // The two city packs share these sprite identifiers and their 24 pt canvas.
    // Keep the layout engine's collision boxes aligned with the rendered discs.
    private static let symbols = [
        "hotel": "bed.double.fill", "hospital": "cross.fill", "pharmacy": "cross.fill",
        "restaurant": "fork.knife", "cafe": "cup.and.saucer.fill", "transport": "bus.fill",
        "airport": "airplane", "worship": "moon.stars.fill", "shopping": "bag.fill",
        "park": "leaf.fill", "fuel": "fuelpump.fill", "mapped_taxi_stand": "car.fill"
    ]
    private static let discs: NSCache<NSString, UIImage> = {
        let result = NSCache<NSString, UIImage>()
        result.countLimit = 128
        result.totalCostLimit = 3 * 1_024 * 1_024
        return result
    }()

    static func releaseImages() { discs.removeAllObjects() }

    private static func cache(_ image: UIImage, for key: NSString) {
        let bytes = image.cgImage.map { $0.bytesPerRow * $0.height } ?? 0
        discs.setObject(image, forKey: key, cost: bytes)
    }

    // Match the city background until the first tile arrives.
    static func canvasColor(dark: Bool) -> UIColor {
        dark ? UIColor(red: 30/255, green: 35/255, blue: 43/255, alpha: 1)
             : UIColor(red: 240/255, green: 236/255, blue: 229/255, alpha: 1)
    }

    // The same fill supports white numbered search results and category symbols.
    static func tint(_ symbol: String) -> UIColor {
        let rgb: UInt32
        switch symbol {
        case "cross.fill", "pills.fill", "flame.fill": rgb = 0xCD284D
        case "fork.knife", "cup.and.saucer.fill": rgb = 0xC34F09
        case "bed.double.fill", "moon.stars.fill": rgb = 0x8951C7
        case "bus.fill", "airplane", "car.fill", "fuelpump.fill", "shield.fill", "parkingsign": rgb = 0x176ED8
        case "bag.fill", "cart.fill", "scissors", "desktopcomputer": rgb = 0xC92379
        case "leaf.fill", "dumbbell.fill": rgb = 0x117947
        case "graduationcap.fill", "books.vertical.fill", "building.columns.fill": rgb = 0x785747
        case "building.2.fill", "building.fill", "banknote.fill", "house.fill", "road.lanes": rgb = 0x666D79
        default: rgb = 0x5F57CC
        }
        return UIColor(red: CGFloat((rgb >> 16) & 255) / 255, green: CGFloat((rgb >> 8) & 255) / 255,
                       blue: CGFloat(rgb & 255) / 255, alpha: 1)
    }

    static func disc(_ symbol: String, size: CGFloat) -> UIImage {
        let traits = UITraitCollection.current
        let key = "\(symbol)-\(size)-\(traits.displayScale)-\(traits.userInterfaceStyle.rawValue)-\(traits.accessibilityContrast.rawValue)" as NSString
        if let image = discs.object(forKey: key) { return image }
        let rect = CGRect(x: 0, y: 0, width: size, height: size)
        let image = UIGraphicsImageRenderer(size: rect.size).image { _ in
            UIColor.white.setFill()
            UIBezierPath(ovalIn: rect).fill()
            let ring = size * 0.056
            tint(symbol).setFill()
            UIBezierPath(ovalIn: rect.insetBy(dx: ring, dy: ring)).fill()
            let config = UIImage.SymbolConfiguration(pointSize: size * 0.42, weight: .semibold)
            if let icon = UIImage(systemName: symbol, withConfiguration: config)?.withTintColor(.white, renderingMode: .alwaysOriginal) {
                let fit = min(1, (size * 0.57) / max(1, max(icon.size.width, icon.size.height)))
                let width = icon.size.width * fit, height = icon.size.height * fit
                icon.draw(in: CGRect(x: (size - width) / 2, y: (size - height) / 2, width: width, height: height))
            }
        }
        cache(image, for: key)
        return image
    }

    // Keyed by the same symbol used by search, saved places and the selected card.
    // A vector template and an SF fallback share one optical box.
    private static let glyphs = [
        "cup.and.saucer.fill": "Cafe", "fork.knife": "Dining", "bed.double.fill": "Hotel",
        "moon.stars.fill": "Mosque", "graduationcap.fill": "School", "building.columns.fill": "Museum",
        "banknote.fill": "Bank", "bag.fill": "Store", "bus.fill": "Transit",
        "building.2.fill": "Tower", "house.fill": "Home", "building.fill": "Office",
        "cross.fill": "Clinic", "pills.fill": "Pharmacy", "fuelpump.fill": "Fuel",
        "dumbbell.fill": "Gym", "leaf.fill": "Park", "desktopcomputer": "Tech",
        "books.vertical.fill": "Library", "cart.fill": "Mall",
        "scissors": "Hair", "parkingsign": "Parking", "airplane": "Airport", "car.fill": "Taxi"
    ]

    private static func gradient(_ symbol: String) -> (UInt32, UInt32) {
        switch symbol {
        case "fork.knife", "cup.and.saucer.fill": return (0xFF9D38, 0xE6510C)
        case "cross.fill", "pills.fill", "flame.fill": return (0xFF6171, 0xCE214D)
        case "bus.fill", "airplane", "car.fill", "fuelpump.fill", "shield.fill", "parkingsign": return (0x479EFF, 0x1763D8)
        case "bag.fill", "cart.fill", "scissors", "desktopcomputer": return (0xEE62AE, 0xC91F7B)
        case "leaf.fill", "dumbbell.fill": return (0x46C773, 0x0B814F)
        case "bed.double.fill", "moon.stars.fill": return (0xB489F5, 0x7640C6)
        case "graduationcap.fill", "books.vertical.fill", "building.columns.fill": return (0xAF8971, 0x785747)
        case "banknote.fill", "building.2.fill", "building.fill", "house.fill", "road.lanes": return (0x8795A7, 0x505D73)
        default: return (0x8978FF, 0x574AD0)
        }
    }

    private static func color(_ rgb: UInt32) -> UIColor {
        UIColor(red: CGFloat(rgb >> 16) / 255, green: CGFloat((rgb >> 8) & 255) / 255,
                blue: CGFloat(rgb & 255) / 255, alpha: 1)
    }

    static func gem(_ symbol: String, size: CGFloat, dark: Bool) -> UIImage {
        let traits = UITraitCollection.current
        let highContrast = traits.accessibilityContrast == .high || UIAccessibility.isDarkerSystemColorsEnabled
        let key = "nav4-\(symbol)-\(size)-\(traits.displayScale)-\(dark)-\(highContrast)" as NSString
        if let cached = discs.object(forKey: key) { return cached }
        let rect = CGRect(x: 0, y: 0, width: size, height: size)
        let large = size >= 48
        let image = UIGraphicsImageRenderer(size: rect.size).image { output in
            let rim = large || !dark || highContrast ? UIColor.white : UIColor(white: 0.14, alpha: 1)
            rim.setFill()
            UIBezierPath(ovalIn: rect).fill()
            let edge = size * (highContrast ? 0.065 : (large ? 0.048 : 0.044))
            let circle = UIBezierPath(ovalIn: rect.insetBy(dx: edge, dy: edge))
            let (top, bottom) = gradient(symbol)
            let context = output.cgContext
            context.saveGState()
            circle.addClip()
            let colors = [color(top).cgColor, color(bottom).cgColor] as CFArray
            if !highContrast, let blend = CGGradient(colorsSpace: CGColorSpaceCreateDeviceRGB(), colors: colors, locations: nil) {
                context.drawLinearGradient(blend, start: CGPoint(x: rect.midX, y: 0),
                                           end: CGPoint(x: rect.midX, y: size), options: [])
            } else {
                tint(symbol).setFill()
                circle.fill()
            }
            context.restoreGState()
            let image = glyphs[symbol].flatMap { UIImage(named: "NavGlyph" + $0) }
            let config = UIImage.SymbolConfiguration(pointSize: size * 0.46, weight: .semibold)
            let shape = image ?? UIImage(systemName: symbol, withConfiguration: config)
                ?? UIImage(systemName: "mappin", withConfiguration: config)
            if let icon = shape?.withTintColor(.white, renderingMode: .alwaysOriginal) {
                let extent = size * (large ? 0.51 : 0.59)
                let scale = extent / max(1, max(icon.size.width, icon.size.height))
                let width = icon.size.width * scale, height = icon.size.height * scale
                icon.draw(in: CGRect(x: (size - width) / 2, y: (size - height) / 2, width: width, height: height))
            }
        }
        cache(image, for: key)
        return image
    }

    // The extra glyphs are requested only by the Navigator's derived style.
    private static let additional = ["bank", "school", "museum", "clinic", "electronics", "library",
                                     "hairdresser", "gym", "mall", "parking", "office"]

    // Install once per loaded city style. Keep all zoom thresholds, road classes,
    // feature IDs and source attribution intact.
    static func apply(to style: MLNStyle, dark: Bool, navigatorCartography: Bool) {
        if navigatorCartography {
            let names = Array(symbols.keys) + (style.layer(withIdentifier: "overture-labels") != nil ? additional : ["mall"])
            for name in names {
                let symbol = AtlasPlace.mapSymbol(name)
                style.setImage(gem(symbol, size: 24, dark: dark), forName: name)
            }
            return
        }
        for (name, symbol) in symbols {
            style.setImage(disc(symbol, size: 24), forName: name)
        }
        for name in ["destination-labels", "local-hotel-labels", "landmark-labels", "overture-labels"] {
            guard let text = style.layer(withIdentifier: name) as? MLNSymbolStyleLayer else { continue }
            text.textHaloWidth = NSExpression(forConstantValue: dark ? 1.45 : 1.25)
        }
        guard !dark else { return }
        let outline = UIColor(red: 0.84, green: 0.83, blue: 0.81, alpha: 1)
        for name in ["estimated-footprints", "buildings", "spector-footprints-v1"] {
            guard let layer = style.layer(withIdentifier: name) as? MLNFillStyleLayer else { continue }
            layer.fillOutlineColor = NSExpression(forConstantValue: outline)
            if name == "estimated-footprints" {
                layer.fillColor = NSExpression(forConstantValue: UIColor(red: 0.91, green: 0.90, blue: 0.88, alpha: 1))
            }
        }
        if let roads = style.layer(withIdentifier: "road-labels") as? MLNSymbolStyleLayer {
            roads.textColor = NSExpression(forConstantValue: UIColor(red: 0.36, green: 0.36, blue: 0.38, alpha: 1))
            roads.textHaloWidth = NSExpression(forConstantValue: 1.15)
        }
    }
}

@MainActor
struct AtlasCategoryBadge: View {
    let symbol: String
    @Environment(\.colorScheme) private var theme
    @Environment(\.colorSchemeContrast) private var contrast

    var body: some View {
        Image(uiImage: AtlasPalette.gem(symbol, size: 34, dark: theme == .dark))
            .resizable().scaledToFit()
            .id(contrast == .increased)
            .accessibilityHidden(true)
    }
}

struct SpectorMapMarker: Hashable {
    enum Kind: String, Hashable { case pickup, destination, vehicle, location, rawFix, matchedFix, navigator, selection }
    let point: GeoPoint
    let title: String
    var kind: Kind = .pickup
    var category: String? = nil
    var featureID: String? = nil
    var buildingID: String? = nil
}

private final class SpectorDiscoveryAnnotation: MLNPointAnnotation {
    var number = 0
    var extra = 0
    var symbol = "mappin"
}

private final class SpectorDoorAnnotation: MLNPointAnnotation {
    var badge: AtlasDoorBadge?
}

private final class SpectorPointAnnotation: MLNPointAnnotation {
    var kind: SpectorMapMarker.Kind = .pickup
    var category: String?
    var approachAngle: Int?
    var animateEntrance = false
    var featureID: String?
    var retiring = false
    weak var artwork: AtlasSelectionArtwork?
    weak var positionView: AtlasPositionView?
    weak var arrowView: AtlasGuideArrow?
}

// The visible badge belongs to the atlas interaction, not MapLibre's callout.
@MainActor
private final class AtlasSelectionView: MLNAnnotationView {
    var openCard: (() -> Bool)?
    override var accessibilityTraits: UIAccessibilityTraits {
        get { [.button, .selected] }
        set { super.accessibilityTraits = newValue }
    }
    override func accessibilityActivate() -> Bool { openCard?() ?? false }
}

/// The annotation never moves relative to its coordinate. All animation runs
/// on child layers so projection, rotation and pitch stay with MapLibre.
@MainActor
private final class AtlasSelectionArtwork: UIView {
    static let diameter: CGFloat = 60
    static let lift: CGFloat = 45
    static let groundY = diameter / 2 + lift
    static let canvas = CGRect(x: 0, y: 0, width: diameter, height: groundY + 6)
    private let head = UIImageView(frame: CGRect(x: 0, y: 0, width: AtlasSelectionArtwork.diameter, height: AtlasSelectionArtwork.diameter))
    private let dot = UIView()
    private let tip = CAShapeLayer()
    weak var owner: SpectorPointAnnotation?

    private func configure() {
        isUserInteractionEnabled = false
        dot.frame = CGRect(x: Self.canvas.midX - 5, y: Self.groundY - 5, width: 10, height: 10)
        dot.layer.cornerRadius = 5
        dot.layer.borderColor = UIColor.white.cgColor
        dot.layer.borderWidth = 1.8
        dot.layer.shadowOpacity = 0.14
        dot.layer.shadowRadius = 1.5
        dot.layer.shadowOffset = CGSize(width: 0, height: 1)
        addSubview(dot)

        // The pointer grows out of the rim and stops short of the ground dot.
        let path = UIBezierPath()
        path.move(to: CGPoint(x: 20, y: 57))
        path.addCurve(to: CGPoint(x: 29, y: 65.5), controlPoint1: CGPoint(x: 26, y: 59),
                      controlPoint2: CGPoint(x: 27.5, y: 62))
        path.addQuadCurve(to: CGPoint(x: 31, y: 65.5), controlPoint: CGPoint(x: 30, y: 67.5))
        path.addCurve(to: CGPoint(x: 40, y: 57), controlPoint1: CGPoint(x: 32.5, y: 62),
                      controlPoint2: CGPoint(x: 34, y: 59))
        path.close()
        tip.path = path.cgPath
        tip.fillColor = UIColor.white.cgColor
        tip.frame = head.bounds
        head.layer.addSublayer(tip)
        head.layer.shadowColor = UIColor.black.cgColor
        head.layer.shadowOpacity = 0.20
        head.layer.shadowOffset = CGSize(width: 0, height: 3)
        head.layer.shadowRadius = 4.5
        head.layer.shadowPath = UIBezierPath(ovalIn: head.bounds).cgPath
        addSubview(head)
    }

    func display(_ item: SpectorPointAnnotation, symbol: String, dark: Bool, animated: Bool) {
        if head.superview == nil { configure() }
        owner?.artwork = nil
        owner = item
        item.artwork = self
        head.layer.removeAllAnimations()
        dot.layer.removeAllAnimations()
        tip.removeAllAnimations()
        head.transform = .identity
        head.alpha = 1
        dot.alpha = 1
        isHidden = item.retiring
        head.image = AtlasPalette.gem(symbol, size: Self.diameter, dark: dark)
        dot.backgroundColor = AtlasPalette.tint(symbol)
        guard animated, !item.retiring else { return }

        // Vertical travel and scale settle together. Rotation trails the lift.
        let frames: [(time: Double, y: CGFloat, scale: CGFloat, angle: CGFloat)] = [
            (0, 45, 0.35, 0), (0.045, 45, 0.31, 0), (0.115, 34, 0.55, -2.0),
            (0.20, 12, 0.90, -4.0), (0.275, -1.8, 1.055, -3.0),
            (0.365, 0.5, 0.99, 1.5), (0.47, 0, 1, -0.55), (0.59, 0, 1, 0)
        ]
        let lift = CAKeyframeAnimation(keyPath: "transform")
        lift.duration = 0.59
        lift.keyTimes = frames.map { NSNumber(value: $0.time / lift.duration) }
        lift.values = frames.map { frame in
            let shift = CATransform3DMakeTranslation(0, frame.y, 0)
            let spin = CATransform3DRotate(shift, frame.angle * .pi / 180, 0, 0, 1)
            return NSValue(caTransform3D: CATransform3DScale(spin, frame.scale, frame.scale, 1))
        }
        lift.calculationMode = .cubic
        head.layer.add(lift, forKey: "atlas.lift")
        for (layer, delay) in [(tip as CALayer, 0.11), (dot.layer, 0.17)] {
            let fade = CABasicAnimation(keyPath: "opacity")
            fade.fromValue = 0
            fade.toValue = 1
            fade.duration = 0.12
            fade.beginTime = layer.convertTime(CACurrentMediaTime(), from: nil) + delay
            fade.fillMode = .backwards
            layer.add(fade, forKey: "atlas.show")
        }
    }

    // Hit the animated disc, including the first frames of an interrupted lift.
    func containsHead(_ offset: CGPoint) -> Bool {
        let rect = (head.layer.presentation() ?? head.layer).frame
        let dx = offset.x + Self.canvas.midX - rect.midX
        let dy = offset.y + Self.groundY - rect.midY
        return hypot(dx, dy) <= max(22, rect.width / 2)
    }

    func settle() {
        guard owner?.retiring == false else { return }
        head.layer.removeAnimation(forKey: "atlas.lift")
        head.layer.removeAnimation(forKey: "atlas.ack")
        tip.removeAnimation(forKey: "atlas.show")
        dot.layer.removeAnimation(forKey: "atlas.show")
    }

    func acknowledge() {
        guard head.layer.animation(forKey: "atlas.lift") == nil else { return }
        let pulse = CAKeyframeAnimation(keyPath: "transform.scale")
        pulse.values = [1, 0.92, 1.025, 1]
        pulse.keyTimes = [0, 0.28, 0.72, 1]
        pulse.duration = 0.26
        pulse.calculationMode = .cubic
        head.layer.add(pulse, forKey: "atlas.ack")
    }

    func withdraw(completion: @escaping () -> Void) {
        // Start precisely at the displayed scale if another tap beat the spring.
        let visible = (head.layer.presentation() ?? head.layer).affineTransform()
        let alpha = (dot.layer.presentation() ?? dot.layer).opacity
        head.layer.removeAllAnimations()
        dot.layer.removeAllAnimations()
        head.transform = visible
        dot.alpha = CGFloat(alpha)
        UIView.animate(withDuration: 0.16, delay: 0, options: [.curveEaseIn, .allowUserInteraction]) {
            self.head.transform = CGAffineTransform(translationX: 0, y: Self.lift).scaledBy(x: 0.31, y: 0.31)
            self.head.alpha = 0
            self.dot.alpha = 0
        } completion: { _ in completion() }
    }
}

/// This recognizer only paints the touch-down state. It never claims the
/// underlying tap, double tap, pan, rotation or zoom from MapLibre.
private final class AtlasPressObserver: UILongPressGestureRecognizer {
    override func canPrevent(_ other: UIGestureRecognizer) -> Bool { false }
    override func canBePrevented(by other: UIGestureRecognizer) -> Bool { false }
}

/// The selected sprite is replaced by the moving head, not painted twice.
/// No layout or source changes on pan. The base label remains selectable.
@MainActor
private final class AtlasMapEmphasis {
    private var hiddenSprites = Set<String>()
    private var footprint: String?
    private var highlights: [MLNFillStyleLayer] = []

    func update(_ marker: SpectorMapMarker?, retiring: [ObjectIdentifier: String], in style: MLNStyle, dark: Bool) {
        var ids = Set(retiring.values)
        if let id = marker?.featureID, !id.isEmpty { ids.insert(id) }
        if ids != hiddenSprites {
            hiddenSprites = ids
            func opacity(_ key: String) -> NSExpression {
                guard !ids.isEmpty else { return NSExpression(forConstantValue: 1) }
                var rule: [Any] = ["case"]
                for id in ids.sorted() {
                    let comparison: [Any] = ["==", ["get", key], id]
                    rule.append(comparison)
                    rule.append(0)
                }
                rule.append(1)
                return NSExpression(mglJSONObject: rule)
            }
            let local = opacity("osm_id"), external = opacity("source_id")
            for name in ["landmark-icons", "local-hotel-labels", "destination-labels", "overture-labels"] {
                guard let layer = style.layer(withIdentifier: name) as? MLNSymbolStyleLayer else { continue }
                layer.iconOpacity = name == "landmark-icons" || name == "local-hotel-labels" ? local : external
            }
            if let dots = style.layer(withIdentifier: "place-dots") as? MLNCircleStyleLayer {
                dots.circleOpacity = local
                dots.circleStrokeOpacity = local
            }
        }

        guard footprint != marker?.buildingID else { return }
        footprint = marker?.buildingID
        for layer in highlights { style.removeLayer(layer) }
        highlights.removeAll(keepingCapacity: true)
        // A feature in the local GeoJSON supplement carries its ID on the
        // feature itself. The vector layer uses the osm_id attribute instead.
        guard let footprint, footprint.hasPrefix("way:") || footprint.hasPrefix("relation:") else { return }
        let tint = dark ? UIColor(red: 0.67, green: 0.62, blue: 1, alpha: 1) : AtlasPalette.tint("mappin")
        for name in ["buildings", "spector-footprints-v1"] {
            let vector = name == "buildings"
            guard let source = style.source(withIdentifier: vector ? "spector" : name),
                  let buildings = style.layer(withIdentifier: name) else { continue }
            let shape = MLNFillStyleLayer(identifier: "spector-navigator-highlight-" + name, source: source)
            if vector { shape.sourceLayerIdentifier = name }
            shape.minimumZoomLevel = buildings.minimumZoomLevel
            shape.predicate = vector ? NSPredicate(format: "osm_id == %@", footprint)
                                     : NSPredicate(format: "$featureIdentifier == %@", footprint)
            shape.fillColor = NSExpression(forConstantValue: tint.withAlphaComponent(dark ? 0.33 : 0.19))
            shape.fillOutlineColor = NSExpression(forConstantValue: tint.withAlphaComponent(0.85))
            style.insertLayer(shape, above: buildings)
            highlights.append(shape)
        }
    }
}

/// The casing and inner stroke share one immutable path. Keep street names
/// and markers above both strokes. Only a changed path updates the source.
@MainActor
private final class SpectorRouteLayers {
    private let source: MLNShapeSource
    private let casing, stroke: MLNLineStyleLayer
    var bottom: MLNStyleLayer { casing }
    private var dark: Bool?

    enum Role { case selected, other, section, walk, navigation, travelled }
    private let role: Role

    init(style: MLNStyle, role: Role = .selected, continuationOf front: SpectorRouteLayers? = nil) {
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
            // Both borders go underneath both fills at the shared round cap.
            if let front { style.insertLayer(layer, below: front.stroke) }
            else if let label { style.insertLayer(layer, below: label) }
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
        case .navigation:
            // Keep traffic strokes, labels and destination symbols above this
            // continuous spine. Never animate geometry between different roads.
            casing.lineColor = color(dark ? 0x073673 : 0x114AA9)
            stroke.lineColor = color(dark ? 0x459AFF : 0x137CFF)
            let outside: [Any] = ["interpolate", ["linear"], ["zoom"], 8, 5, 12, 7, 15, 9.5, 18, 13, 20, 17]
            let inside: [Any] = ["interpolate", ["linear"], ["zoom"], 8, 3, 12, 5, 15, 7, 18, 10, 20, 14]
            casing.lineWidth = NSExpression(mglJSONObject: outside)
            stroke.lineWidth = NSExpression(mglJSONObject: inside)
            return
        case .travelled:
            casing.lineColor = color(dark ? 0x121821 : 0xffffff)
            stroke.lineColor = color(dark ? 0x58687D : 0xAEBCCA)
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

    func replace(with route: [GeoPoint]) { replace(segment: route[...]) }

    func replace(segment route: ArraySlice<GeoPoint>) {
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


/// Owned by one browser and observed only by the small, floating controls.
/// Gestures never publish a SwiftUI scene update on each frame.
@MainActor
final class AtlasCameraInstruments: ObservableObject {
    @Published private(set) var angle = 0.0
    @Published private(set) var ruler: AtlasViewportMath.Scale?
    var intent: UInt = 0
    private var lastZoom: Double?
    private weak var pendingView: MLNMapView?
    private var scheduled = false
    private var fade: Task<Void, Never>?
    private var lastScaleChange = 0.0

    func reset() {
        pendingView = nil
        fade?.cancel()
        fade = nil
        ruler = nil
        lastZoom = nil
    }

    fileprivate func sample(_ view: MLNMapView) {
        // Several delegate callbacks can describe one visible frame. Always
        // sample the newest pose and never retain a dismantled map.
        pendingView = view
        guard !scheduled else { return }
        scheduled = true
        DispatchQueue.main.async { [weak self] in self?.applySample() }
    }

    private func applySample() {
        scheduled = false
        guard let view = pendingView else { return }
        pendingView = nil
        let level = view.zoomLevel, direction = view.direction
        guard view.bounds.width > 0, level.isFinite, direction.isFinite else { return }
        let yaw = AtlasViewportMath.normalized(direction)
        if abs(AtlasViewportMath.delta(from: angle, to: yaw)) >= 0.2 { angle = yaw }
        guard let previous = lastZoom else { lastZoom = level; return }
        guard abs(previous - level) >= 0.004 else { return }
        let frame = view.bounds.inset(by: view.contentInset)
        let span = min(130.0, max(0, Double(frame.width) - 110))
        let a = GeoPoint(view.convert(CGPoint(x: frame.midX - 32, y: frame.midY), toCoordinateFrom: view))
        let b = GeoPoint(view.convert(CGPoint(x: frame.midX + 32, y: frame.midY), toCoordinateFrom: view))
        guard a.isValid, b.isValid else { return }
        let metres = a.atlasDistance(to: b) / 64
        guard metres > 0 else { return }
        lastZoom = level
        let next = AtlasViewportMath.scale(metersPerPoint: metres, availableWidth: span)
        if ruler != next { ruler = next }
        lastScaleChange = CACurrentMediaTime()
        guard fade == nil else { return }
        fade = Task { [weak self] in
            while !Task.isCancelled {
                guard let stamp = self?.lastScaleChange else { return }
                let remaining = 0.44 - (CACurrentMediaTime() - stamp)
                if remaining <= 0 { break }
                do { try await Task.sleep(for: .seconds(remaining)) } catch { return }
            }
            guard !Task.isCancelled else { return }
            self?.ruler = nil
            self?.fade = nil
        }
    }
}

struct AtlasMapFix: Equatable {
    let accuracy: Double
    let heading: Double?
    let timestamp: Date
}

@MainActor
private enum AtlasMarkerMotion {
    static func displayedOffset(layer: CALayer, key: String) -> CGPoint {
        guard layer.animation(forKey: key) != nil, let visible = layer.presentation() else { return .zero }
        return CGPoint(x: visible.position.x - layer.position.x, y: visible.position.y - layer.position.y)
    }

    // Keep the geographic anchor authoritative. Carry only the visible offset
    // of an in-flight additive animation, and never ease a discontinuity.
    static func offset(layer: CALayer, key: String, from start: CGPoint, to end: CGPoint,
                       distance: ClosedRange<CGFloat>) -> CGPoint? {
        var delta = CGPoint(x: start.x - end.x, y: start.y - end.y)
        guard distance.contains(hypot(delta.x, delta.y)) else { return nil }
        let carry = displayedOffset(layer: layer, key: key)
        delta.x += carry.x
        delta.y += carry.y
        return distance.contains(hypot(delta.x, delta.y)) ? delta : nil
    }
}

@MainActor
private final class AtlasPositionView: MLNAnnotationView {
    private let halo = CAShapeLayer()
    private let sector = CAGradientLayer()
    private let dot = CALayer()
    private var lastAngle: Double?
    private var lastRadius: CGFloat = 0
    var inspect: (() -> Bool)?

    var displayedOffset: CGPoint { AtlasMarkerMotion.displayedOffset(layer: dot, key: "fix.move") }

    func cancelMotion() {
        for part in [dot, sector, halo] { part.removeAnimation(forKey: "fix.move") }
        sector.removeAnimation(forKey: "compass")
    }

    func shift(from start: CGPoint, to end: CGPoint, animated: Bool) {
        let offset = AtlasMarkerMotion.offset(layer: dot, key: "fix.move", from: start, to: end,
                                              distance: 1...96)
        for part in [dot, sector, halo] {
            part.removeAnimation(forKey: "fix.move")
            guard animated, let offset else { continue }
            // The annotation is already on the measured point. Ease only
            // sublayers from the old projection, never a synthetic coordinate.
            let motion = CABasicAnimation(keyPath: "position")
            motion.isAdditive = true
            motion.fromValue = NSValue(cgPoint: offset)
            motion.toValue = NSValue(cgPoint: .zero)
            motion.duration = 0.19
            motion.timingFunction = CAMediaTimingFunction(controlPoints: 0.2, 0.74, 0.26, 1.0)
            part.add(motion, forKey: "fix.move")
        }
    }

    override var accessibilityTraits: UIAccessibilityTraits {
        get { .button }
        set { super.accessibilityTraits = newValue }
    }
    override func accessibilityActivate() -> Bool { inspect?() ?? false }

    func install() {
        bounds = CGRect(x: 0, y: 0, width: 44, height: 44)
        isEnabled = false
        isUserInteractionEnabled = false
        isAccessibilityElement = true
        accessibilityIdentifier = "atlas.myPosition"
        clipsToBounds = false
        for part in [dot, sector, halo] { part.removeAllAnimations() }
        lastAngle = nil
        guard dot.superlayer == nil else { return }
        let blue = UIColor(red: 0.035, green: 0.49, blue: 0.99, alpha: 1)
        halo.fillColor = blue.withAlphaComponent(0.09).cgColor
        halo.strokeColor = blue.withAlphaComponent(0.27).cgColor
        halo.lineWidth = 1
        layer.addSublayer(halo)
        sector.bounds = CGRect(x: 0, y: 0, width: 46, height: 49)
        sector.anchorPoint = CGPoint(x: 0.5, y: 1)
        sector.position = CGPoint(x: 22, y: 22)
        let path = UIBezierPath()
        path.move(to: CGPoint(x: 23, y: 49))
        path.addLine(to: CGPoint(x: 0, y: 6))
        path.addQuadCurve(to: CGPoint(x: 46, y: 6), controlPoint: CGPoint(x: 23, y: -6))
        path.close()
        let wedge = CAShapeLayer()
        wedge.path = path.cgPath
        sector.mask = wedge
        sector.colors = [blue.withAlphaComponent(0).cgColor, blue.withAlphaComponent(0.27).cgColor,
                         blue.withAlphaComponent(0.78).cgColor]
        sector.locations = [0, 0.53, 1]
        layer.addSublayer(sector)
        dot.frame = CGRect(x: 11.5, y: 11.5, width: 21, height: 21)
        dot.cornerRadius = 10.5
        dot.backgroundColor = blue.cgColor
        dot.borderWidth = 3.25
        dot.borderColor = UIColor.white.cgColor
        dot.shadowColor = UIColor.black.cgColor
        dot.shadowOpacity = 0.21
        dot.shadowRadius = 3
        dot.shadowOffset = CGSize(width: 0, height: 1)
        layer.addSublayer(dot)
    }

    func render(_ fix: AtlasMapFix, in view: MLNMapView, latitude: Double, animated: Bool) {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        defer { CATransaction.commit() }
        let resolution = 78271.51696 * cos(latitude * .pi / 180) / exp2(view.zoomLevel)
        let radius = CGFloat(fix.accuracy / resolution)
        // Never cap a large error radius to a misleadingly small disk.
        // The position sheet keeps the numeric reading at any pitch.
        let hidden = !radius.isFinite || radius < 13 || radius > 360 || view.camera.pitch > 1
        if halo.isHidden != hidden { halo.isHidden = hidden }
        if !halo.isHidden, abs(lastRadius - radius) > 0.35 {
            lastRadius = radius
            halo.path = UIBezierPath(ovalIn: CGRect(x: 22 - radius, y: 22 - radius,
                                                   width: 2 * radius, height: 2 * radius)).cgPath
        }
        guard let heading = fix.heading, heading.isFinite, view.direction.isFinite else {
            if !sector.isHidden {
                sector.removeAnimation(forKey: "compass")
                sector.isHidden = true
            }
            lastAngle = nil
            return
        }
        if sector.isHidden { sector.isHidden = false }
        let target = AtlasViewportMath.normalized(heading - view.direction)
        if lastAngle == target {
            if !animated && sector.animation(forKey: "compass") != nil { sector.removeAnimation(forKey: "compass") }
            return
        }
        // Heading samples can arrive faster than the 140 ms turn. Continue
        // from what was visible, including across north, not the old endpoint.
        var from = lastAngle ?? target
        if animated, sector.animation(forKey: "compass") != nil,
           let shown = sector.presentation()?.affineTransform() {
            from = atan2(Double(shown.b), Double(shown.a)) * 180 / .pi
        }
        let turn = AtlasViewportMath.delta(from: from, to: target)
        if animated && abs(turn) > 1 {
            let animation = CABasicAnimation(keyPath: "transform.rotation.z")
            animation.fromValue = (target - turn) * .pi / 180
            animation.toValue = target * .pi / 180
            animation.duration = 0.14
            animation.timingFunction = CAMediaTimingFunction(name: .easeOut)
            sector.add(animation, forKey: "compass")
        } else {
            sector.removeAnimation(forKey: "compass")
        }
        sector.setAffineTransform(CGAffineTransform(rotationAngle: CGFloat(target * .pi / 180)))
        lastAngle = target
    }
}

/// A style swap can interrupt a pan or inertia before the delegate publishes
/// its settled viewport. Sample once, immediately before replacing that view.
@MainActor
final class AtlasDriveViewport {
    fileprivate weak var view: MLNMapView?

    func capture(in region: AtlasCatalog.Region) -> SpectorMapCamera? {
        guard let view, view.bounds.width > 0, view.bounds.height > 0 else { return nil }
        let point = GeoPoint(view.centerCoordinate)
        let zoom = view.zoomLevel
        let bearing = view.direction
        let tilt = Double(view.camera.pitch)
        guard region.contains(point), zoom.isFinite, bearing.isFinite, tilt.isFinite else { return nil }
        return .init(center: point, zoom: zoom, revision: UUID(), bearing: bearing, pitch: tilt)
    }
}

/// A measured match is the annotation anchor. Only the small disc eases
/// from the previous projection, with the exact timing used by the camera.
@MainActor
private final class AtlasGuideArrow: MLNAnnotationView {
    private let disc = CALayer()

    func install() {
        bounds = CGRect(x: 0, y: 0, width: 44, height: 44)
        isEnabled = false
        isUserInteractionEnabled = false
        isAccessibilityElement = true
        accessibilityIdentifier = "drive.match"
        clipsToBounds = false
        cancelShift()
        guard disc.superlayer == nil else { return }
        disc.frame = bounds.insetBy(dx: 3, dy: 3)
        disc.cornerRadius = 19
        disc.borderWidth = 3
        disc.borderColor = UIColor.white.cgColor
        disc.backgroundColor = UIColor(red: 0.075, green: 0.49, blue: 1, alpha: 1).cgColor
        disc.shadowColor = UIColor.black.cgColor
        disc.shadowOpacity = 0.24
        disc.shadowOffset = CGSize(width: 0, height: 2)
        disc.shadowRadius = 3
        disc.shadowPath = UIBezierPath(ovalIn: disc.bounds).cgPath
        let glyph = CAShapeLayer()
        let path = UIBezierPath()
        path.move(to: CGPoint(x: 19, y: 8))
        path.addLine(to: CGPoint(x: 28, y: 27.5))
        path.addLine(to: CGPoint(x: 19, y: 23))
        path.addLine(to: CGPoint(x: 10, y: 27.5))
        path.close()
        glyph.path = path.cgPath
        glyph.fillColor = UIColor.white.cgColor
        disc.addSublayer(glyph)
        layer.addSublayer(disc)
    }

    func cancelShift() { disc.removeAnimation(forKey: "match") }

    func shift(from a: CGPoint, to b: CGPoint, duration: TimeInterval, curve: CAMediaTimingFunction) {
        let offset = AtlasMarkerMotion.offset(layer: disc, key: "match", from: a, to: b,
                                              distance: 0.5...106)
        cancelShift()
        guard duration > 0, let offset else { return }
        let motion = CABasicAnimation(keyPath: "position")
        motion.isAdditive = true
        motion.fromValue = NSValue(cgPoint: offset)
        motion.toValue = NSValue(cgPoint: .zero)
        motion.duration = duration
        motion.timingFunction = curve
        disc.add(motion, forKey: "match")
    }
}

struct SpectorMapCamera: Equatable {
    let center: GeoPoint
    let zoom: Double
    let revision: UUID
    var bearing: Double? = nil
    var pitch: Double? = nil
    var intent: UInt = 0
    var tracking = false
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
    var onSelectedMarkerTap: (() -> Void)? = nil
    var onAtlasPan: (() -> Void)? = nil
    var entranceBadges: [AtlasDoorBadge] = []
    var onEntranceTap: ((AtlasDoorBadge.Tap) -> Void)? = nil
    var discoveryMarkers: [AtlasDiscoveryMarker] = []
    var onDiscoveryTap: ((AtlasDiscoveryMarker.Tap) -> Void)? = nil
    var routeDark = false
    var navigatorCartography = false
    var instruments: AtlasCameraInstruments? = nil
    var explorerFix: AtlasMapFix? = nil
    var onExplorerPosition: ((Date) -> Void)? = nil
    var onExplorerPose: ((GeoPoint, Double, Double, Double) -> Void)? = nil
    var driveViewport: AtlasDriveViewport? = nil
    var onGuideGesture: (() -> Void)? = nil
    var onStatus: (Bool) -> Void
    @Environment(\.locale) private var locale
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.accessibilityDifferentiateWithoutColor) private var differentiate

    func makeCoordinator() -> Coordinator { Coordinator(parent: self) }
    func makeUIView(context: Context) -> MLNMapView {
        let view = MLNMapView(frame: .zero, styleURL: styleURL)
        if navigatorCartography {
            view.backgroundColor = AtlasPalette.canvasColor(dark: routeDark)
        } else {
            view.backgroundColor = routeDark ? UIColor(red: 0.06, green: 0.11, blue: 0.18, alpha: 1) : .systemGray6
        }
        pinMonitor?.attach(view)
        if viewportInsets != nil { view.automaticallyAdjustsContentInset = false }
        view.delegate = context.coordinator
        driveViewport?.view = view
        if onGuideGesture != nil {
            view.showsCompassView = false
            for gesture in view.gestureRecognizers ?? [] where gesture is UIPanGestureRecognizer ||
                gesture is UIPinchGestureRecognizer || gesture is UIRotationGestureRecognizer ||
                ((gesture as? UILongPressGestureRecognizer)?.numberOfTapsRequired ?? 0) > 0 ||
                gesture is UITapGestureRecognizer {
                gesture.addTarget(context.coordinator, action: #selector(Coordinator.guideGesture(_:)))
            }
            view.accessibilityIdentifier = "drive.map"
        }
        if instruments != nil { view.showsCompassView = false }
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
                for gesture in view.gestureRecognizers ?? [] {
                    if gesture is UIPanGestureRecognizer || gesture is UIPinchGestureRecognizer ||
                        (instruments != nil && (gesture is UIRotationGestureRecognizer ||
                            ((gesture as? UILongPressGestureRecognizer)?.numberOfTapsRequired ?? 0) > 0)) {
                        gesture.addTarget(context.coordinator, action: #selector(Coordinator.atlasGesture(_:)))
                    } else if instruments != nil, let zoom = gesture as? UITapGestureRecognizer,
                              zoom.numberOfTapsRequired > 1 || zoom.numberOfTouchesRequired > 1 {
                        zoom.addTarget(context.coordinator, action: #selector(Coordinator.atlasZoom(_:)))
                    }
                }
                if navigatorCartography {
                    let observer = AtlasPressObserver(target: context.coordinator, action: #selector(Coordinator.atlasPress(_:)))
                    observer.minimumPressDuration = 0.035
                    observer.allowableMovement = 8
                    observer.cancelsTouchesInView = false
                    observer.delaysTouchesBegan = false
                    observer.delaysTouchesEnded = false
                    view.addGestureRecognizer(observer)
                }
                let tap = UITapGestureRecognizer(target: context.coordinator, action: #selector(Coordinator.atlasTap(_:)))
                tap.cancelsTouchesInView = false
                tap.delegate = context.coordinator
                for case let other as UITapGestureRecognizer in view.gestureRecognizers ?? [] where other.numberOfTapsRequired > 1 {
                    tap.require(toFail: other)
                }
                if instruments != nil {
                    for case let zoom as UILongPressGestureRecognizer in view.gestureRecognizers ?? []
                        where zoom.numberOfTapsRequired > 0 {
                        tap.require(toFail: zoom)
                    }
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
            coordinator.endPress()
            coordinator.stopVehicle(view)
            coordinator.clearTraffic(view)
            coordinator.parent.pinMonitor?.detach(view)
            return
        }
        coordinator.parent = self
        coordinator.refreshAtlasInteraction()
        coordinator.refreshAtlasRate(view)
        coordinator.updateInsets(view)
        if coordinator.lastCamera != camera {
            coordinator.position(view, camera)
            coordinator.lastCamera = camera
        }
        coordinator.restoreExplorerPose(view)
        coordinator.updateOverlays(view)
    }

    static func dismantleUIView(_ uiView: MLNMapView, coordinator: Coordinator) {
        coordinator.active = false
        if coordinator.parent.driveViewport?.view === uiView { coordinator.parent.driveViewport?.view = nil }
        coordinator.endPress()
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
        // Rank and category are painted into the cached image. A renamed
        // place at the same rank keeps its MapLibre annotation.
        private struct DiscoveryKey: Hashable {
            let id: String
            let number: Int
            let extra: Int
            let symbol: String
        }
        private var discoveryAnnotations: [DiscoveryKey: SpectorDiscoveryAnnotation] = [:]
        private var shownPlaces: [AtlasDiscoveryMarker] = []
        private var discoveryStacks: [Int: [Int]] = [:]
        private var discoveryRevision: UInt = 0
        private var tappedRevision: UInt?
        private struct AtlasTouch {
            let coordinate: CLLocationCoordinate2D
            let selection: Bool
            let position: Bool
        }
        private var atlasTouch: AtlasTouch?
        private var motionSuppressed = false
        private var interactive = true
        private var walkLayers: SpectorRouteLayers?
        private var lastWalk: [GeoPoint] = []
        private var routeLayers: SpectorRouteLayers?
        private var tailLayers: SpectorRouteLayers?
        private var lastTail: ArraySlice<GeoPoint> = []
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
        private var lastSectionEnd: Int?
        private var styleLoaded = false
        private var rendered = false
        private var ready = false
        private var failed = false
        private var moving = false
        private var reportedMoving = false
        private var movement: UInt = 0
        private var previousCenter: GeoPoint?
        private var previousZoom: Double?
        private var previousBearing: Double?
        private var previousPitch: Double?
        private var atlasGestures = Set<ObjectIdentifier>()
        private var deferredAtlasInsets = false
        private var atlasPanInFlight = false

        init(parent: SpectorNativeMap) { self.parent = parent }

        fileprivate func refreshAtlasInteraction() {
            guard parent.instruments != nil || parent.onGuideGesture != nil else { return }
            let foreground = parent.scenePhase == .active
            if interactive && !foreground {
                // A system interruption may end a gesture before UIKit sends
                // the final touch. No deferred press may survive this scene.
                invalidateAtlasTouch()
                atlasGestures.removeAll()
                atlasPanInFlight = false
                deferredAtlasInsets = false
                animatingFocus = false
            }
            interactive = foreground
            let suppress = !foreground || parent.reduceMotion || UIAccessibility.isReduceMotionEnabled
            guard suppress != motionSuppressed else { return }
            motionSuppressed = suppress
            if suppress {
                endPress()
                annotations[.selection]?.artwork?.settle()
                annotations[.navigator]?.arrowView?.cancelShift()
                annotations[.location]?.positionView?.cancelMotion()
            }
        }

        private func invalidateAtlasTouch() {
            discoveryRevision &+= 1
            atlasTouch = nil
            endPress()
        }

        func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer, shouldReceive touch: UITouch) -> Bool {
            guard gestureRecognizer is UITapGestureRecognizer else { return true }
            tappedRevision = discoveryRevision
            guard parent.instruments != nil else { return true }
            guard active, ready, !failed, interactive, atlasGestures.isEmpty, !atlasPanInFlight,
                  let view = gestureRecognizer.view as? MLNMapView else { return false }
            // A single tap waits for double-tap zoom to fail. During that
            // interval the selected head can rise 45 points and the camera
            // can move. Remember what was underneath the finger at contact.
            let pixel = touch.location(in: view)
            atlasTouch = AtlasTouch(coordinate: view.convert(pixel, toCoordinateFrom: view),
                                    selection: touchesSelection(pixel, in: view),
                                    position: touchesPosition(pixel, in: view))
            return true
        }

        // MapLibre can also see a marker under the finger. Let the atlas
        // resolve crowded doors by distance, even above an existing A/B pin.
        func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer,
                               shouldRecognizeSimultaneouslyWith otherGestureRecognizer: UIGestureRecognizer) -> Bool {
            guard !shownBadges.isEmpty || !shownPlaces.isEmpty, let tap = otherGestureRecognizer as? UITapGestureRecognizer else { return false }
            return tap.numberOfTapsRequired == 1 && tap.numberOfTouchesRequired == 1
        }

        @objc fileprivate func guideGesture(_ gesture: UIGestureRecognizer) {
            guard active, ready, !failed else { return }
            if let zoom = gesture as? UITapGestureRecognizer {
                guard zoom.state == .ended, zoom.numberOfTapsRequired > 1 || zoom.numberOfTouchesRequired > 1 else { return }
                atlasZoom(zoom)
            } else { atlasGesture(gesture) }
        }

        private func beganManualMovement() {
            if parent.instruments != nil {
                invalidateAtlasTouch()
                annotations[.location]?.positionView?.cancelMotion()
            }
            if let manual = parent.onGuideGesture {
                annotations[.navigator]?.arrowView?.cancelShift()
                manual()
            } else { parent.onAtlasPan?() }
        }

        @objc fileprivate func atlasZoom(_ gesture: UITapGestureRecognizer) {
            guard active, !failed, gesture.state == .ended, let view = gesture.view as? MLNMapView else { return }
            endPress()
            animatingFocus = false
            atlasPanInFlight = true
            beganManualMovement()
            finishAtlasGestureIfSettled(view)
        }

        @objc fileprivate func atlasGesture(_ gesture: UIGestureRecognizer) {
            guard active, !failed, parent.onAtlasTap != nil || parent.onGuideGesture != nil,
                  let view = gesture.view as? MLNMapView else { return }
            let token = ObjectIdentifier(gesture)
            switch gesture.state {
            case .began:
                endPress()
                animatingFocus = false
                let first = atlasGestures.isEmpty
                atlasGestures.insert(token)
                atlasPanInFlight = true
                if first { beganManualMovement() }
            case .ended, .cancelled, .failed:
                atlasGestures.remove(token)
                finishAtlasGestureIfSettled(view)
            default: break
            }
        }

        private func finishAtlasGestureIfSettled(_ view: MLNMapView) {
            guard atlasPanInFlight, atlasGestures.isEmpty else { return }
            // The SDK can still begin inertial movement when UIKit reports .ended.
            // Recheck next run loop, outside MapLibre's camera-change callback.
            DispatchQueue.main.async { [weak self, weak view] in
                guard let self, let view, self.active, !self.failed, self.atlasPanInFlight,
                      self.atlasGestures.isEmpty, !self.moving else { return }
                self.atlasPanInFlight = false
                if self.deferredAtlasInsets {
                    self.deferredAtlasInsets = false
                    self.updateInsets(view, preservingMap: true)
                }
                self.publishViewport(view)
            }
        }

        // This request is scoped to the navigator. The operating system retains
        // control over the actual cadence. Leave the taxi vehicle clock alone.
        fileprivate func refreshAtlasRate(_ view: MLNMapView) {
            guard active, !failed, parent.onAtlasTap != nil || parent.onGuideGesture != nil,
                  let screen = view.window?.windowScene?.screen else { return }
            let device = ProcessInfo.processInfo
            let constrained = device.isLowPowerModeEnabled || device.thermalState == .serious ||
                device.thermalState == .critical || parent.scenePhase != .active
            let target = min(screen.maximumFramesPerSecond, constrained ? 60 : 120)
            if target > 0 && view.preferredFramesPerSecond.rawValue != target {
                view.preferredFramesPerSecond = MLNMapViewPreferredFramesPerSecond(rawValue: target)
            }
        }

        private var atlasMotion: Bool {
            ready && (parent.onAtlasTap != nil || parent.onGuideGesture != nil) && parent.scenePhase == .active &&
                !parent.reduceMotion && !UIAccessibility.isReduceMotionEnabled
        }

        fileprivate func position(_ view: MLNMapView, _ camera: SpectorMapCamera) {
            if parent.instruments != nil || parent.onGuideGesture != nil {
                moveExplorer(view, camera)
            } else {
                let focused = parent.markers.contains { $0.kind == .selection } ||
                    parent.entranceBadges.contains { $0.selected }
                animatingFocus = parent.navigatorCartography && atlasMotion && focused
                view.setCenter(camera.center.coordinate, zoomLevel: camera.zoom, animated: atlasMotion && focused)
            }
        }

        private var restorePitch = false
        private var arrowDuration: TimeInterval = 0
        private let driveCurve = CAMediaTimingFunction(controlPoints: 0.24, 0.43, 0.34, 1)

        /// One SDK transition owns position, scale, heading and pitch. No
        /// display link, SwiftUI interpolation or manually simulated inertia.
        private func moveExplorer(_ view: MLNMapView, _ command: SpectorMapCamera) {
            arrowDuration = 0
            guard let region = parent.atlasRegion, command.center.isValid, command.zoom.isFinite else { return }
            let level = AtlasViewportMath.clampedZoom(command.zoom, minimum: Double(region.minzoom),
                                                      overview: region.overview)
            let direction = AtlasViewportMath.normalized(command.bearing ?? view.direction)
            let tilt = region.overview ? 0 : min(60, max(0, command.pitch ?? Double(view.camera.pitch)))
            if view.bounds.height < 1 || view.bounds.width < 1 {
                restorePitch = tilt > 0
                view.setCenter(command.center.coordinate, zoomLevel: level, direction: direction, animated: false)
                return
            }
            restorePitch = false
            if let instruments = parent.instruments {
                guard !ready || (atlasGestures.isEmpty && command.intent == instruments.intent) else { return }
            }
            let altitude = MLNAltitudeForZoomLevel(level, CGFloat(tilt), command.center.latitude, view.bounds.size)
            guard altitude.isFinite, altitude > 0 else { return }
            let turn = AtlasViewportMath.delta(from: view.direction, to: direction)
            let viewpoint = view.camera
            var time = AtlasViewportMath.transition(from: GeoPoint(view.centerCoordinate), zoom: view.zoomLevel,
                to: command.center, targetZoom: level, rotation: turn, reduceMotion: !atlasMotion)
            if atlasMotion && abs(tilt - Double(viewpoint.pitch)) >= 0.5 { time = max(time, 0.29) }
            let driving = parent.onGuideGesture != nil
            if command.tracking && time > 0 {
                if driving {
                    // A discontinuity (reacquisition, teleport, new trip) is
                    // never presented as movement along an invented shortcut.
                    let gap = AtlasRoutePlan.separation(GeoPoint(view.centerCoordinate), command.center)
                    time = gap < 90 ? min(0.74, max(0.30, time * 1.85)) : 0
                    if gap < 45, abs(turn) < 35 { arrowDuration = time }
                } else { time = min(time, 0.19) }
            }
            viewpoint.centerCoordinate = command.center.coordinate
            viewpoint.heading = direction
            viewpoint.pitch = CGFloat(tilt)
            viewpoint.altitude = altitude
            animatingFocus = time > 0
            let curve = driving && command.tracking ? driveCurve :
                CAMediaTimingFunction(controlPoints: 0.2, 0.74, 0.26, 1.0)
            view.setCamera(viewpoint, withDuration: time, animationTimingFunction: curve, completionHandler: nil)
        }

        fileprivate func restoreExplorerPose(_ view: MLNMapView) {
            if restorePitch && !ready && (parent.instruments != nil || parent.onGuideGesture != nil) {
                moveExplorer(view, parent.camera)
            }
        }

        private func sampleExplorer(_ view: MLNMapView, animated: Bool = false) {
            guard active, !failed, let instruments = parent.instruments else { return }
            if ready { instruments.sample(view) }
            if let fix = parent.explorerFix, let item = annotations[.location] {
                item.positionView?.render(fix, in: view, latitude: item.coordinate.latitude, animated: animated)
            }
        }

        func mapViewRegionIsChanging(_ mapView: MLNMapView) {
            sampleExplorer(mapView)
        }

        private var pressMark: UIView?
        private var pressStart = CGPoint.zero
        private var animatingFocus = false
        private var emphasis: AtlasMapEmphasis?
        private var retiringSprites: [ObjectIdentifier: String] = [:]
        private static let pointLayers: Set<String> = [
            "destination-labels", "local-hotel-labels", "overture-labels", "landmark-icons", "place-dots"
        ]

        fileprivate func endPress() {
            pressMark?.removeFromSuperview()
            pressMark = nil
        }

        private func touchesPosition(_ location: CGPoint, in view: MLNMapView) -> Bool {
            guard parent.explorerFix != nil, let item = annotations[.location] else { return false }
            let p = view.convert(item.coordinate, toPointTo: view)
            let offset = item.positionView?.displayedOffset ?? .zero
            return hypot(p.x + offset.x - location.x, p.y + offset.y - location.y) <= 22
        }

        @objc fileprivate func atlasPress(_ gesture: AtlasPressObserver) {
            guard active, ready, !failed, parent.navigatorCartography, !moving,
                  let view = gesture.view as? MLNMapView else { endPress(); return }
            let finger = gesture.location(in: view)
            switch gesture.state {
            case .began:
                endPress()
                pressStart = finger
                guard atlasGestures.isEmpty, !atlasPanInFlight, shownBadges.isEmpty, shownPlaces.isEmpty,
                      !touchesSelection(finger, in: view), !touchesPosition(finger, in: view),
                      let feature = view.visibleFeatures(at: finger, styleLayerIdentifiers: Self.pointLayers).first,
                      let kind = feature.attributes["class"] as? String, kind != "mapped_entrance",
                      AtlasPlace.tileTitle(feature.attributes, language: parent.atlasLanguage ?? "en") != nil else { return }
                let position = view.convert(feature.coordinate, toPointTo: view)
                guard position.x.isFinite, position.y.isFinite, view.bounds.contains(position),
                      hypot(position.x - finger.x, position.y - finger.y) <= 22 else { return }
                let symbol = AtlasPlace.mapSymbol(kind)
                guard symbol != "mappin" else { return }
                let image = AtlasPalette.gem(symbol, size: 24, dark: parent.routeDark)
                let mark = UIImageView(image: image)
                mark.center = position
                mark.isUserInteractionEnabled = false
                mark.isAccessibilityElement = false
                mark.alpha = 0.92
                mark.backgroundColor = UIColor.white.withAlphaComponent(0.85)
                mark.layer.cornerRadius = 12
                view.addSubview(mark)
                pressMark = mark
                if atlasMotion {
                    UIView.animate(withDuration: 0.075, delay: 0, options: [.curveEaseOut, .allowUserInteraction]) {
                        mark.transform = CGAffineTransform(scaleX: 0.86, y: 0.86)
                        mark.alpha = 0.68
                    }
                }
            case .changed:
                if hypot(finger.x - pressStart.x, finger.y - pressStart.y) > 8 { endPress() }
            case .ended:
                // The tap recognizer must still defer to double-tap zoom. A long
                // hold without a tap must not leave an orphan overlay.
                guard let mark = pressMark else { return }
                UIView.animate(withDuration: atlasMotion ? 0.15 : 0, delay: 0, options: [.beginFromCurrentState]) {
                    mark.alpha = 0
                    mark.transform = .identity
                } completion: { [weak self] _ in
                    if self?.pressMark === mark { self?.endPress() }
                }
            default: endPress()
            }
        }

        private func touchesSelection(_ pixel: CGPoint, in view: MLNMapView) -> Bool {
            guard let item = annotations[.selection], item.category != nil else { return false }
            let base = view.convert(item.coordinate, toPointTo: view)
            let offset = CGPoint(x: pixel.x - base.x, y: pixel.y - base.y)
            if shownBadges.isEmpty && hypot(offset.x, offset.y) <= 14 { return true }
            if let art = item.artwork, art.owner === item { return art.containsHead(offset) }
            return hypot(offset.x, offset.y + AtlasSelectionArtwork.lift) <= AtlasSelectionArtwork.diameter / 2
        }

        private func retire(_ item: SpectorPointAnnotation, in view: MLNMapView) {
            if item.kind == .selection { invalidateAtlasTouch() }
            guard item.kind == .selection, atlasMotion, let art = item.artwork,
                  art.owner === item, art.window != nil else { view.removeAnnotation(item); return }
            item.retiring = true
            retiringSprites[ObjectIdentifier(item)] = item.featureID
            if let badge = art.superview as? AtlasSelectionView {
                badge.openCard = nil
                badge.isAccessibilityElement = false
                badge.accessibilityElementsHidden = true
            }
            // Remove only this instance. A new selection can already have the
            // same coordinates, symbol and even the same place identifier.
            art.withdraw { [weak view, weak self] in
                guard let self, self.active, let view else { return }
                view.removeAnnotation(item)
                self.retiringSprites.removeValue(forKey: ObjectIdentifier(item))
                self.updateEmphasis(view)
            }
        }

        private func updateEmphasis(_ view: MLNMapView) {
            guard parent.onAtlasTap != nil, parent.atlasRegion?.overview == false, !failed, let style = view.style else { return }
            let current = parent.markers.first { $0.kind == .selection }
            if current != nil && emphasis == nil { emphasis = AtlasMapEmphasis() }
            emphasis?.update(current, retiring: retiringSprites, in: style, dark: parent.routeDark)
        }

        @objc fileprivate func atlasTap(_ gesture: UITapGestureRecognizer) {
            endPress()
            guard active, rendered, styleLoaded, !failed, gesture.state == .ended,
                  !moving || (animatingFocus && atlasGestures.isEmpty && !atlasPanInFlight),
                  let view = gesture.view as? MLNMapView, let region = parent.atlasRegion else { return }
            // A retired marker or entrance must never fall through to a
            // different result, an underlying building or a free pin.
            if let tappedRevision, tappedRevision != discoveryRevision { return }
            let touch = atlasTouch
            atlasTouch = nil
            if parent.instruments != nil {
                guard interactive, touch != nil, atlasGestures.isEmpty, !atlasPanInFlight else { return }
            }
            let location = gesture.location(in: view)
            if let action = parent.onSelectedMarkerTap, touch?.selection ?? touchesSelection(location, in: view) {
                if atlasMotion { annotations[.selection]?.artwork?.acknowledge() }
                action()
                return
            }
            let coordinate = touch?.coordinate ?? view.convert(location, toCoordinateFrom: view)
            let point = GeoPoint(coordinate)
            guard region.contains(point) else { return }
            let pixel = touch == nil ? location : view.convert(coordinate, toPointTo: view)
            guard view.bounds.contains(pixel) else { return }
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
                let distances = shownPlaces.compactMap { marker -> (Int, Double)? in
                    guard discoveryStacks[marker.number] != nil else { return nil }
                    let p = view.convert(marker.place.point.coordinate, toPointTo: view)
                    return (marker.number, Double(hypot(p.x - pixel.x, p.y - pixel.y)))
                }
                let tap = AtlasDiscoveryMarker.hit(distances, stacks: discoveryStacks)
                if tap != .miss { action(tap); return }
            }

            if touch?.position ?? touchesPosition(pixel, in: view) {
                // A fix may have expired while waiting for the second tap.
                if let fix = parent.explorerFix, let open = parent.onExplorerPosition {
                    open(fix.timestamp)
                }
                return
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
                                    point: point, number: data["number"] as? String, source: source, height: height,
                                    tileClass: data["class"] as? String)
                }
                return nil
            }

            let building = region.overview ? nil :
                (hit("building", ["buildings", "building-measured-height", "spector-footprints-v1"])
                    ?? hit("estimate", ["estimated-footprints"]))
            var address = region.overview ? nil : hit("address", ["house-numbers"])
            if let building, building.id == address?.id {
                address?.height = building.height
                address?.tileClass = building.tileClass
            }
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

        private func updateDiscovery(_ view: MLNMapView, settled: Bool = false) {
            let markers = parent.discoveryMarkers
            let changed = shownPlaces != markers
            guard changed || (settled && !markers.isEmpty) else { return }
            let stacks = AtlasDiscoveryMarker.stacks(markers.map { marker in
                let point = view.convert(marker.place.point.coordinate, toPointTo: view)
                return (marker.number, Double(point.x), Double(point.y))
            })
            guard changed || stacks != discoveryStacks else { return }
            invalidateAtlasTouch()
            discoveryStacks = stacks
            shownPlaces = markers

            // Only the numbered prefix reaches the renderer. Retain matching
            // entries and add new markers in the original back-to-front order.
            var retired = discoveryAnnotations
            var next: [DiscoveryKey: SpectorDiscoveryAnnotation] = [:]
            var additions: [SpectorDiscoveryAnnotation] = []
            next.reserveCapacity(markers.count)
            for marker in markers.reversed() {
                guard let numbers = stacks[marker.number] else { continue }
                let key = DiscoveryKey(id: marker.place.id, number: marker.number, extra: numbers.count - 1,
                                       symbol: marker.place.categoryIcon)
                let title = String(marker.number) + " · " + marker.place.title
                if let item = retired.removeValue(forKey: key) {
                    if item.title != title { item.title = title }
                    if GeoPoint(item.coordinate) != marker.place.point {
                        item.coordinate = marker.place.point.coordinate
                    }
                    next[key] = item
                    continue
                }
                let item = SpectorDiscoveryAnnotation()
                item.coordinate = marker.place.point.coordinate
                item.number = marker.number
                item.extra = key.extra
                item.symbol = key.symbol
                item.title = title
                next[key] = item
                additions.append(item)
            }
            discoveryAnnotations = next
            for item in retired.values { view.removeAnnotation(item) }
            for item in additions { view.addAnnotation(item) }
        }

        private func discoveryImage(_ item: SpectorDiscoveryAnnotation, in view: MLNMapView) -> MLNAnnotationImage {
            let key = "spector-discovery-\(item.symbol)-\(item.number)-\(item.extra)"
            if let cached = view.dequeueReusableAnnotationImage(withIdentifier: key) { return cached }
            // A transparent margin keeps the 34 pt disc centered on its
            // coordinate and leaves room for a soft shadow outside the ring.
            let size = CGSize(width: 44, height: 44)
            let image = UIGraphicsImageRenderer(size: size).image { renderer in
                let rect = CGRect(origin: .zero, size: size).insetBy(dx: 5, dy: 5)
                let context = renderer.cgContext
                context.saveGState()
                context.setShadow(offset: CGSize(width: 0, height: 1), blur: 3,
                                  color: UIColor.black.withAlphaComponent(0.24).cgColor)
                UIColor.white.setFill()
                UIBezierPath(ovalIn: rect).fill()
                context.restoreGState()
                AtlasPalette.tint(item.symbol).setFill()
                UIBezierPath(ovalIn: rect.insetBy(dx: 2.5, dy: 2.5)).fill()
                let label = String(item.number) as NSString
                let attributes: [NSAttributedString.Key: Any] = [
                    .font: UIFont.monospacedDigitSystemFont(ofSize: 15, weight: .bold),
                    .foregroundColor: UIColor.white
                ]
                let box = label.size(withAttributes: attributes)
                label.draw(at: CGPoint(x: (size.width - box.width) / 2, y: (size.height - box.height) / 2),
                           withAttributes: attributes)
                if item.extra > 0 {
                    let badge = CGRect(x: item.extra > 9 ? 22 : 25, y: 0, width: item.extra > 9 ? 22 : 19, height: 17)
                    UIColor.white.setFill()
                    UIBezierPath(roundedRect: badge, cornerRadius: 8.5).fill()
                    UIColor(white: 0.12, alpha: 1).setFill()
                    UIBezierPath(roundedRect: badge.insetBy(dx: 1, dy: 1), cornerRadius: 7.5).fill()
                    let count = ("+" + String(item.extra)) as NSString
                    let style: [NSAttributedString.Key: Any] = [
                        .font: UIFont.systemFont(ofSize: item.extra > 9 ? 8 : 9, weight: .bold),
                        .foregroundColor: UIColor.white
                    ]
                    let bounds = count.size(withAttributes: style)
                    count.draw(at: CGPoint(x: badge.midX - bounds.width / 2, y: badge.midY - bounds.height / 2),
                               withAttributes: style)
                }
            }
            let marker = MLNAnnotationImage(image: image, reuseIdentifier: key)
            marker.isEnabled = false
            return marker
        }

        private func updateDoors(_ view: MLNMapView) {
            guard parent.entranceBadges != shownBadges else { return }
            if parent.instruments != nil { invalidateAtlasTouch() }
            shownBadges = parent.entranceBadges
            // Reuse unchanged entrances, including their hit targets. Only
            // the old/new selection or a changed badge needs a new image.
            let old = doorAnnotations
            doorAnnotations.removeAll(keepingCapacity: true)
            for annotation in old {
                if let badge = annotation.badge, shownBadges.contains(badge) { doorAnnotations.append(annotation) }
                else { view.removeAnnotation(annotation) }
            }
            for badge in shownBadges.sorted(by: { !$0.selected && $1.selected }) {
                guard !doorAnnotations.contains(where: { $0.badge == badge }) else { continue }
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

        fileprivate func updateInsets(_ view: MLNMapView, preservingMap: Bool = false) {
            guard active, !failed, var insets = parent.viewportInsets, view.bounds.height > 0 else { return }
            // Do not fit an almost fully covered map into a zero-height strip.
            insets.top = min(insets.top, max(0, view.bounds.height - 176))
            insets.bottom = min(insets.bottom, max(0, view.bounds.height - insets.top - 176))
            guard insets != view.contentInset else { return }
            guard parent.onAtlasTap != nil || parent.onGuideGesture != nil else { view.contentInset = insets; return }
            if atlasPanInFlight {
                deferredAtlasInsets = true
                return
            }
            if preservingMap {
                // Keep the street under the finger stationary when a drag lowered
                // the sheet. Translate the new viewport center before changing it.
                let frame = view.bounds.inset(by: insets)
                let center = view.convert(CGPoint(x: frame.midX, y: frame.midY), toCoordinateFrom: view)
                view.contentInset = insets
                if CLLocationCoordinate2DIsValid(center) {
                    view.setCenter(center, zoomLevel: view.zoomLevel, animated: false)
                }
            } else {
                // Commit the target padding first. A new camera revision in the
                // same update interpolates to that padding and the selected point.
                view.setContentInset(insets, animated: atlasMotion, completionHandler: nil)
            }
        }

        // Only for navigator surfaces. The passenger vehicle matcher, pickup
        // monitor, camera, insets and gesture callbacks always run independently.
        private struct OverlayInputs: Equatable {
            let markers: [SpectorMapMarker]
            let badges: [AtlasDoorBadge]
            let discovery: [AtlasDiscoveryMarker]
            let route, alternative: [GeoPoint]
            let section, sectionEnd: Int?
            let traffic: SpectorTrafficOverlay?
            let dark, differentiate, reduceMotion, guiding: Bool
            let phase: ScenePhase
            let locale: Locale
            let language, region: String?
            let insets: UIEdgeInsets?
            let hasFix: Bool
        }

        private var overlays: OverlayInputs?
        private var drawnFix: AtlasMapFix?

        func updateOverlays(_ view: MLNMapView) {
            guard active, styleLoaded, !failed else { return }
            if (parent.instruments != nil || parent.onGuideGesture != nil),
               parent.vehicle == nil, parent.pinMonitor == nil, parent.approach == nil {
                let next = OverlayInputs(markers: parent.markers, badges: parent.entranceBadges,
                    discovery: parent.discoveryMarkers, route: parent.route, alternative: parent.alternative,
                    section: parent.focusSection?.id, sectionEnd: parent.focusSection?.lastVertex,
                    traffic: parent.traffic, dark: parent.routeDark, differentiate: parent.differentiate,
                    reduceMotion: parent.reduceMotion, guiding: parent.onGuideGesture != nil,
                    phase: parent.scenePhase, locale: parent.locale, language: parent.atlasLanguage,
                    region: parent.atlasRegion?.id, insets: parent.viewportInsets, hasFix: parent.explorerFix != nil)
                let fixChanged = drawnFix != parent.explorerFix
                drawnFix = parent.explorerFix
                if next == overlays {
                    // A heading-only update must not rebuild the traffic labels
                    // or repeat the collision pass for numbered entrances.
                    if fixChanged { sampleExplorer(view, animated: atlasMotion && !moving) }
                    if let deadline = shownTraffic?.expiresAt, deadline <= Date() { clearTraffic(view) }
                    return
                }
                overlays = next
            } else {
                overlays = nil
                drawnFix = nil
            }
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
                if parent.onGuideGesture != nil, let head = routeLayers, let style = view.style {
                    let parts = AtlasRouteStroke(validated: lastRoute)
                    if tailLayers == nil && !parts.tail.isEmpty {
                        tailLayers = SpectorRouteLayers(style: style, role: .navigation, continuationOf: head)
                    }
                    if parts.replacesTail(lastTail) { tailLayers?.replace(segment: parts.tail) }
                    lastTail = parts.tail
                    head.replace(segment: parts.front)
                } else {
                    if !lastTail.isEmpty { tailLayers?.replace(segment: []); lastTail = [] }
                    routeLayers?.replace(with: lastRoute)
                }
            }
            routeLayers?.apply(dark: parent.routeDark)
            tailLayers?.apply(dark: parent.routeDark)
            if let sectionLayers {
                if changedRoute || lastSection != parent.focusSection?.id || lastSectionEnd != parent.focusSection?.lastVertex {
                    lastSection = parent.focusSection?.id
                    lastSectionEnd = parent.focusSection?.lastVertex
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
                if let old = annotations[marker.kind], old.approachAngle != angle || old.category != marker.category ||
                    (marker.kind == .selection && (old.featureID != marker.featureID || GeoPoint(old.coordinate) != marker.point)) {
                    annotations.removeValue(forKey: marker.kind)
                    retire(old, in: view)
                }
                if let annotation = annotations[marker.kind] {
                    if annotation.title != marker.title {
                        annotation.title = marker.title
                        if let art = annotation.artwork, art.owner === annotation {
                            (art.superview as? AtlasSelectionView)?.accessibilityLabel = marker.title
                        }
                        annotation.positionView?.accessibilityLabel = marker.title
                        annotation.arrowView?.accessibilityLabel = marker.title
                    }
                    if GeoPoint(annotation.coordinate) != marker.point {
                        if marker.kind == .navigator, let arrow = annotation.arrowView {
                            arrow.shift(from: view.convert(annotation.coordinate, toPointTo: view),
                                        to: view.convert(marker.point.coordinate, toPointTo: view),
                                        duration: atlasMotion && parent.camera.tracking && parent.camera.center == marker.point
                                            ? arrowDuration : 0, curve: driveCurve)
                        }
                        if marker.kind == .location, parent.explorerFix != nil, let dot = annotation.positionView {
                            dot.shift(from: view.convert(annotation.coordinate, toPointTo: view),
                                      to: view.convert(marker.point.coordinate, toPointTo: view), animated: atlasMotion)
                        }
                        annotation.coordinate = marker.point.coordinate
                    }
                    continue
                }
                let annotation = SpectorPointAnnotation()
                annotation.kind = marker.kind
                annotation.category = marker.category
                annotation.featureID = marker.featureID
                if marker.kind == .selection { invalidateAtlasTouch() }
                annotation.animateEntrance = marker.kind == .selection && atlasMotion
                annotation.approachAngle = angle
                annotation.coordinate = marker.point.coordinate
                annotation.title = marker.title
                annotations[marker.kind] = annotation
                view.addAnnotation(annotation)
            }
            for key in annotations.keys.filter({ !visible.contains($0) }) {
                if let previous = annotations.removeValue(forKey: key) { retire(previous, in: view) }
            }
            updateEmphasis(view)
            updateDoors(view)
            updateDiscovery(view)
            if parent.explorerFix != nil { sampleExplorer(view, animated: atlasMotion && !moving) }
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
            if parent.onAtlasTap != nil || parent.onGuideGesture != nil, parent.atlasRegion?.overview == false {
                refreshAtlasRate(mapView)
                AtlasPalette.apply(to: style, dark: parent.routeDark, navigatorCartography: parent.navigatorCartography)
                emphasis = nil
            }
            trafficLayers = nil
            clearTraffic(mapView)
            // Secondary line goes underneath the selected route and labels.
            // Never pass it to the vehicle matcher or a passenger surface.
            secondaryLayers = parent.onAtlasTap == nil && parent.onGuideGesture == nil
                ? nil : SpectorRouteLayers(style: style, role: parent.onGuideGesture == nil ? .other : .travelled)
            lastAlternative = []
            walkLayers = parent.pinMonitor == nil ? nil : SpectorRouteLayers(style: style, role: .walk)
            lastWalk = []
            let navigator = parent.onGuideGesture != nil || parent.instruments != nil
            routeLayers = SpectorRouteLayers(style: style, role: navigator ? .navigation : .selected)
            sectionLayers = parent.onAlternative == nil ? nil : SpectorRouteLayers(style: style, role: .section)
            lastSection = nil
            lastSectionEnd = nil
            lastRoute = []
            lastTail = []
            tailLayers = nil
            overlays = nil
            styleLoaded = true
            updateInsets(mapView)
            restoreExplorerPose(mapView)
            updateOverlays(mapView)
            if rendered && !moving { publishViewport(mapView) }
        }
        func mapViewDidFinishRenderingMap(_ mapView: MLNMapView, fullyRendered: Bool) {
            guard active, !failed, fullyRendered, !rendered else { return }
            updateInsets(mapView)
            restoreExplorerPose(mapView)
            rendered = true
            updateClosureSigns(mapView)
            if !moving { publishViewport(mapView) }
        }
        func mapViewDidFailLoadingMap(_ mapView: MLNMapView, withError error: Error) {
            guard active, !failed else { return }
            failed = true
            endPress()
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
            endPress()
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
            animatingFocus = false
            sampleExplorer(mapView)
            updateDiscovery(mapView, settled: true)
            if parent.approach != nil { updateOverlays(mapView) }
            updateClosureSigns(mapView)
            parent.pinMonitor?.setSettled(rendered && styleLoaded, for: mapView)
            if atlasPanInFlight {
                finishAtlasGestureIfSettled(mapView)
                return
            }
            publishViewport(mapView)
        }

        // Rendering can finish before the initial region change. Always give
        // the picker the *actual* center before unlocking address lookup.
        private func publishViewport(_ mapView: MLNMapView) {
            let revision = movement
            let command = parent.camera.revision
            DispatchQueue.main.async { [weak self, weak mapView] in
                guard let self, let mapView, self.active, !self.failed, !self.moving,
                      self.styleLoaded, self.rendered,
                      self.movement == revision else { return }
                if self.parent.instruments != nil || self.parent.onGuideGesture != nil {
                    guard !self.atlasPanInFlight, self.atlasGestures.isEmpty else { return }
                    if command != self.parent.camera.revision {
                        self.publishViewport(mapView)
                        return
                    }
                }
                let point = GeoPoint(mapView.centerCoordinate)
                let zoom = mapView.zoomLevel
                guard point.isValid, zoom.isFinite else { return }
                if !self.ready { self.updateDiscovery(mapView, settled: true) }
                self.parent.pinMonitor?.setSettled(true, for: mapView)
                let changed = self.previousCenter != point || self.previousZoom != zoom
                if let update = self.parent.onExplorerPose {
                    let bearing = AtlasViewportMath.normalized(mapView.direction)
                    let pitch = Double(mapView.camera.pitch)
                    if changed || self.previousBearing != bearing || self.previousPitch != pitch {
                        self.previousBearing = bearing
                        self.previousPitch = pitch
                        update(point, zoom, bearing, pitch)
                    }
                }
                if changed {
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
                    self.sampleExplorer(mapView)
                    self.parent.onStatus(true)
                }
            }
        }
        func mapView(_ mapView: MLNMapView, annotationCanShowCallout annotation: MLNAnnotation) -> Bool {
            if parent.instruments != nil, (annotation as? SpectorPointAnnotation)?.kind == .location { return false }
            return (annotation as? SpectorPointAnnotation)?.kind != .selection && !(annotation is SpectorDoorAnnotation) && !(annotation is SpectorDiscoveryAnnotation) && !(annotation is SpectorClosureAnnotation)
        }
        func mapView(_ mapView: MLNMapView, viewFor annotation: MLNAnnotation) -> MLNAnnotationView? {
            if let item = annotation as? SpectorPointAnnotation, item.kind == .navigator {
                let key = "atlas-guidance-arrow"
                let arrow = mapView.dequeueReusableAnnotationView(withIdentifier: key) as? AtlasGuideArrow
                    ?? AtlasGuideArrow(reuseIdentifier: key)
                arrow.install()
                arrow.accessibilityLabel = item.title
                item.arrowView = arrow
                return arrow
            }
            if let item = annotation as? SpectorPointAnnotation, item.kind == .location, let fix = parent.explorerFix {
                let key = "atlas-user-position"
                let dot = mapView.dequeueReusableAnnotationView(withIdentifier: key) as? AtlasPositionView
                    ?? AtlasPositionView(reuseIdentifier: key)
                dot.install()
                dot.accessibilityLabel = item.title
                dot.inspect = { [weak self, weak item] in
                    guard let self, let item, self.active, self.ready, self.interactive, !self.failed,
                          self.annotations[.location] === item,
                          let current = self.parent.explorerFix, let open = self.parent.onExplorerPosition else { return false }
                    open(current.timestamp)
                    return true
                }
                item.positionView = dot
                dot.render(fix, in: mapView, latitude: item.coordinate.latitude, animated: false)
                return dot
            }
            guard let item = annotation as? SpectorPointAnnotation, item.kind == .selection,
                  let symbol = item.category else { return nil }
            let key = "spector-selected-place"
            let marker = mapView.dequeueReusableAnnotationView(withIdentifier: key) as? AtlasSelectionView
                ?? AtlasSelectionView(reuseIdentifier: key)
            // The neutral center always coincides with the ground dot, including
            // after reusing the annotation during a rapid pan or rotation.
            marker.bounds = CGRect(x: 0, y: 0, width: AtlasSelectionArtwork.canvas.width,
                                   height: 2 * AtlasSelectionArtwork.groundY)
            marker.isEnabled = false
            marker.isUserInteractionEnabled = false
            let art = marker.subviews.compactMap { $0 as? AtlasSelectionArtwork }.first ??
                AtlasSelectionArtwork(frame: AtlasSelectionArtwork.canvas)
            if art.superview == nil { marker.addSubview(art) }
            art.display(item, symbol: symbol, dark: parent.routeDark, animated: item.animateEntrance && atlasMotion)
            marker.accessibilityIdentifier = "atlas.selectedMarker"
            marker.accessibilityLabel = item.title
            marker.isAccessibilityElement = !item.retiring
            marker.accessibilityElementsHidden = item.retiring
            marker.openCard = { [weak self, weak item] in
                guard let self, let item, self.active, self.ready, self.interactive, !self.failed,
                      !item.retiring, self.annotations[.selection] === item,
                      let action = self.parent.onSelectedMarkerTap else { return false }
                action()
                return true
            }
            item.animateEntrance = false
            return marker
        }

        func mapView(_ mapView: MLNMapView, imageFor annotation: MLNAnnotation) -> MLNAnnotationImage? {
            if annotation is SpectorClosureAnnotation { return closureImage(in: mapView) }
            if let item = annotation as? SpectorDiscoveryAnnotation { return discoveryImage(item, in: mapView) }
            if let badge = (annotation as? SpectorDoorAnnotation)?.badge { return doorImage(badge, in: mapView) }
            guard let marker = annotation as? SpectorPointAnnotation else { return nil }
            if marker.kind == .location && parent.instruments != nil { return nil }
            if marker.kind == .selection && marker.category != nil { return nil }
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
            if marker.kind == .navigator { return nil }
            if marker.kind == .rawFix || marker.kind == .matchedFix {
                // Concentric symbols keep both fixes legible at exactly the same point.
                let raw = marker.kind == .rawFix
                let size: CGFloat = raw ? 28 : (parent.onGuideGesture != nil ? 21 : 14)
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
