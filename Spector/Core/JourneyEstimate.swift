import Foundation

/// A pre-booking snapshot. Only the connected factory can attach road geometry
/// to offers. Negotiated directed routes additionally bind a server plan.
struct JourneyEstimate: Sendable {
    let id: UUID
    let draft: TripDraft
    let route: RouteSummary?
    let offers: [FareQuote]

    private init(id: UUID, draft: TripDraft, route: RouteSummary?, offers: [FareQuote]) {
        self.id = id
        self.draft = draft
        self.route = route
        self.offers = offers
    }

    static func local(id: UUID, draft: TripDraft, offers: [FareQuote]) -> Self {
        Self(id: id, draft: draft, route: nil, offers: offers)
    }

    var deadline: Date? { offers.map(\.expiresAt).min() }

    func live(at date: Date) -> [FareQuote] {
        offers.filter { $0.expiresAt > date }
    }

    func removingExpired(at date: Date) -> Self? {
        let remaining = live(at: date)
        guard !remaining.isEmpty else { return nil }
        return Self(id: id, draft: draft, route: route, offers: remaining)
    }

    /// All entries in a mobile v1 batch are derived from ONE server-side
    /// estimate. Reject contradictory batches before considering a route retry.
    static func validate(_ offers: [FareQuote], supported: [FareClass]) throws {
        guard (1...4).contains(offers.count), let first = offers.first,
              Set(offers.map(\.fare)) == Set(supported),
              Set(offers.map(\.fare)).count == offers.count,
              Set(offers.map(\.id)).count == offers.count,
              let meters = first.serverDistanceMeters, let seconds = first.serverDrivingSeconds,
              (1...2_000_000).contains(meters), meters.rounded() == meters,
              (1...172_800).contains(seconds), seconds.rounded() == seconds,
              offers.allSatisfy({
                  $0.id.uuidString != "00000000-0000-0000-0000-000000000000"
                      && $0.total.currency == "SAR" && (0...100_000_000).contains($0.total.minorUnits)
                      && $0.pickupMinutes == 0 && $0.fare.serverCode != nil && $0.fare != .premium
                      && $0.planID == first.planID && $0.serverDistanceMeters == meters && $0.serverDrivingSeconds == seconds
                      && $0.expiresAt.timeIntervalSince1970.isFinite
              }) else { throw RideError.incorrectQuote }
    }

    /// Mobile ETA currently snaps to roads within 50 metres. A small margin
    /// accommodates projection differences. Never replace the requested pins
    /// with the road coordinates or infer a side of the road from this check.
    private static func near(_ road: GeoPoint, _ pin: GeoPoint) -> Bool {
        let latitude = (road.latitude + pin.latitude) * .pi / 360
        let x = (road.longitude - pin.longitude) * cos(latitude)
        let y = road.latitude - pin.latitude
        return hypot(x, y) * 111_195 <= 55
    }

    /// Apply the same endpoint checks to the read-only route after a restart.
    /// A route from another journey must not become the vehicle display path.
    static func connects(_ points: [GeoPoint], draft: TripDraft, metres: Double? = nil) -> Bool {
        guard SpectorRoadGeometry.accepts(points, metres: metres),
              let start = points.first, let end = points.last,
              let destination = draft.destination,
              near(start, draft.pickup.point), near(end, destination.point) else { return false }
        return points.contains { !$0.represents(start) }
    }

    struct RouteFailure: Error {
        let reason: RideError
    }

    @MainActor
    static func fetch(id: UUID, draft: TripDraft, supported: [FareClass],
                      isCurrent: () -> Bool, route: (TripDraft) async throws -> RouteSummary,
                      quotes: (TripDraft) async throws -> [FareQuote],
                      now: () -> Date = Date.init) async throws -> Self {
        func check() throws {
            guard !Task.isCancelled, isCurrent() else { throw CancellationError() }
        }
        func preview() async throws -> RouteSummary {
            try check()
            let result: RouteSummary
            do { result = try await route(draft) }
            catch {
                try check()
                throw RouteFailure(reason: (error as? RideError) ?? .serviceUnavailable)
            }
            try check()
            guard connects(result.coordinates, draft: draft, metres: result.distanceMeters),
                  result.distanceMeters > 0, result.distanceMeters <= 2_000_000,
                  (1...172_800).contains(result.durationSeconds),
                  result.durationSeconds.rounded() == result.durationSeconds else {
                throw RouteFailure(reason: .invalidRoute)
            }
            return result
        }
        guard draft.isValid, draft.stops.isEmpty else { throw RideError.invalidRoute }
        // Both operations compete for the same backend ETA permits. Fetching the
        // route first also avoids issuing persistent quotes for an unusable map.
        var geometry = try await preview()
        try check()
        let result = try await quotes(draft)
        try check()
        try validate(result, supported: supported)
        guard let reference = result.first, result.contains(where: { $0.expiresAt > now() }) else {
            throw RideError.expiredQuote
        }
        // Rust Evidence::from_eta rounds only the distance up to whole metres.
        func agrees(_ route: RouteSummary) -> Bool {
            route.planID == reference.planID && route.distanceMeters.rounded(.up) == reference.serverDistanceMeters
                && route.durationSeconds == reference.serverDrivingSeconds
        }
        if !agrees(geometry) {
            // Traffic may have advanced. One read-only reconciliation, never
            // another write to the server's finite list of outstanding offers.
            geometry = try await preview()
            guard agrees(geometry) else { throw RideError.incorrectQuote }
        }
        try check()
        let batch = Self(id: id, draft: draft, route: geometry, offers: result)
        guard let live = batch.removingExpired(at: now()) else { throw RideError.expiredQuote }
        return live
    }
}
