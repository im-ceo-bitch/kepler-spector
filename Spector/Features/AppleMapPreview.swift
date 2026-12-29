import SwiftUI
import MapKit

/// An explicitly requested, read-only copy of the visible area or stops.
/// No passenger store, live position, pin monitor or booking callbacks here.
@MainActor
struct AppleMapPreview: View {
    let target: MapHandoff
    @Environment(\.dismiss) private var dismiss
    @Environment(\.openURL) private var openURL
    @Environment(\.locale) private var locale
    @State private var position: MapCameraPosition
    @State private var route: MKRoute?
    @State private var directions: MKDirections?
    @State private var unavailable = false
    @State private var failed = false
    @State private var attempt = 0
    private var appearance = MapAppearance()

    init(target: MapHandoff) {
        self.target = target
        let initial: MapCameraPosition
        switch target {
        case .browse:
            initial = Self.frame(GeoPoint(latitude: 24.69065, longitude: 46.67533), zoom: 11)
        case let .camera(center, zoom):
            initial = Self.frame(center, zoom: zoom)
        case let .pin(point), let .directions(nil, point):
            initial = Self.frame(point, zoom: 17)
        case .directions:
            initial = .automatic
        }
        _position = State(initialValue: initial)
    }

    private static func frame(_ point: GeoPoint, zoom: Double) -> MapCameraPosition {
        let degrees = MapHandoff.span(zoom: zoom)
        return .region(MKCoordinateRegion(center: point.coordinate,
            span: MKCoordinateSpan(latitudeDelta: degrees, longitudeDelta: degrees)))
    }

    private func copy(_ key: String) -> String { SpectorCopy.text(key, locale: locale) }

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                Map(position: $position) {
                    if case let .pin(point) = target {
                        Marker(copy("atlas.pin"), coordinate: point.coordinate)
                    }
                    if case let .directions(start, end) = target {
                        if let route {
                            MapPolyline(route.polyline).stroke(.blue, lineWidth: 5)
                        }
                        if let start {
                            Marker(copy("address.pickup"), systemImage: "circle.fill", coordinate: start.coordinate)
                                .tint(.green)
                        }
                        Marker(copy("address.destination"), systemImage: "flag.fill", coordinate: end.coordinate)
                    }
                }
                .mapControls {
                    MapCompass()
                    MapScaleView()
                }
                .environment(\.colorScheme, appearance.dark ? .dark : .light)
                .accessibilityIdentifier("apple.map")
                // Keep attribution and the system's legal links unobstructed.
                VStack(spacing: 10) {
                    if unavailable {
                        Text(verbatim: copy("handoff.noRoute")).font(.subheadline)
                        Button(copy("common.retry")) { attempt += 1 }
                    } else if directions != nil {
                        ProgressView(copy("handoff.loading"))
                    } else if route != nil {
                        Text(verbatim: copy("handoff.independent")).font(.subheadline)
                    }
                    Button {
                        guard let link = target.url else { failed = true; return }
                        openURL(link) { accepted in if !accepted { failed = true } }
                    } label: {
                        Label(copy("handoff.continue"), systemImage: "arrow.up.forward.app")
                            .frame(maxWidth: .infinity, minHeight: 33)
                    }
                    .buttonStyle(.borderedProminent)
                    .accessibilityIdentifier("apple.launch")
                }
                .multilineTextAlignment(.center)
                .padding()
            }
            .navigationTitle(copy("handoff.open"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button { dismiss() } label: {
                        Label("Spector", systemImage: "chevron.backward").labelStyle(.titleAndIcon)
                    }
                    .accessibilityIdentifier("apple.return")
                }
            }
            .alert(copy("handoff.failed"), isPresented: $failed) {
                Button(copy("common.ok"), role: .cancel) {}
            }
        }
        .task(id: attempt) { await calculate() }
        .onDisappear { directions?.cancel(); directions = nil }
    }

    private func item(_ point: GeoPoint) -> MKMapItem {
        #if compiler(>=6.2)
        if #available(iOS 26.0, *) {
            return MKMapItem(location: CLLocation(latitude: point.latitude, longitude: point.longitude), address: nil)
        }
        #endif
        return MKMapItem(placemark: MKPlacemark(coordinate: point.coordinate))
    }

    private func calculate() async {
        guard case let .directions(start?, end) = target, route == nil else { return }
        let request = MKDirections.Request()
        request.source = item(start)
        request.destination = item(end)
        request.transportType = .automobile
        let worker = MKDirections(request: request)
        directions = worker
        unavailable = false
        let result = try? await worker.calculate()
        guard !Task.isCancelled, directions === worker else { return }
        directions = nil
        guard let path = result?.routes.first, path.polyline.pointCount >= 2 else {
            // Endpoints stay visible. Never suggest a straight line is drivable.
            unavailable = true
            return
        }
        route = path
        if !position.positionedByUser { position = .automatic }
    }
}
