import Foundation

/// Only geographic hints and an optional class preference survive sign-in. This
/// type deliberately has no quote, route, service credential or persistence.
struct AtlasTaxiIntent: Equatable, Sendable {
    let origin: AtlasStop?
    let destination: AtlasStop

    let preferredFare: FareClass?

    init?(_ journey: AtlasJourney, preferredFare: FareClass? = nil) {
        guard let end = journey.end, end.regionID != "sa-national",
              journey.start.map({ $0.regionID == end.regionID && !$0.point.represents(end.point) }) ?? true
        else { return nil }
        origin = journey.start
        destination = end
        self.preferredFare = preferredFare
    }
}

extension RidePlace {
    /// An endpoint identifier alone can be copied from a search hit or
    /// a previous quote. Require the evidence accepted on the review screen.
    func requireTaxiReview(pickup: Bool, release: SpectorMapRelease) throws {
        guard let stop = directedStop, let info = pickupInfo,
              info.requires_local_confirmation, !info.fallback_required,
              info.selectedPolicy == info.policy_status,
              PickupOptions.Policy(rawValue: info.policy_status)?.permitsSelection == true,
              !info.stopping_permission_verified, !info.curb_side_verified, !info.pedestrian_access_verified,
              stop.matches(self, info: info, query: stop.request, gazetteer: release.manifest.gazetteer_sha256,
                           graph: release.manifest.graph_sha256) else { throw DraftEditError.invalidPoint }
        try stop.validated(pickup: pickup, point: point, release: release)
    }
}

/// A scratch draft scoped to one passenger session. Choosing a new pickup and
/// then cancelling the destination must leave the original draft unchanged.
struct AtlasTaxiTransfer: Identifiable, Sendable {
    let id = UUID()
    let intent: AtlasTaxiIntent
    let scope: AtlasPassengerScope
    let original: TripDraft
    let pickupWasConfirmed: Bool
    private(set) var pickup: RidePlace?
    private(set) var dropoff: RidePlace?

    init(intent: AtlasTaxiIntent, connection: PassengerConnection, draft: TripDraft, confirmed: Bool) {
        self.intent = intent
        scope = AtlasPassengerScope(connection)
        original = draft
        pickupWasConfirmed = confirmed
    }

    var insideRelease: Bool {
        let manifest = scope.release.manifest
        if let region = manifest.region_policy?.region_id ?? manifest.source.region,
           region != intent.destination.regionID { return false }
        return scope.accepts(intent.destination) && (intent.origin.map(scope.accepts) ?? true)
    }

    func current(_ connection: PassengerConnection?, draft: TripDraft, confirmed: Bool,
                 editable: Bool, now: Date = Date()) -> Bool {
        original == draft && original.destination == nil && original.stops.isEmpty &&
            pickupWasConfirmed == confirmed && scope.current(connection, ready: editable, now: now)
    }

    /// Validate before replacing a previously accepted stop. Keep both pins
    /// intact if the new side, graph or role fails verification.
    mutating func select(_ place: RidePlace, pickup isPickup: Bool) throws {
        guard insideRelease, PassengerLocalData.validPlace(place), scope.release.contains(place.point)
        else { throw DraftEditError.invalidPoint }
        if scope.directed {
            if let hash = scope.accessHash, place.directedStop?.access_sha256 != hash { throw DraftEditError.invalidPoint }
            try place.requireTaxiReview(pickup: isPickup, release: scope.release)
        } else if place.directedStop != nil { throw DraftEditError.invalidPoint }
        let other = isPickup ? dropoff : pickup
        if let other {
            guard !other.point.represents(place.point) else { throw DraftEditError.duplicatePoint }
            if let a = place.directedStop, let b = other.directedStop {
                guard a.selection_id != b.selection_id, a.access_sha256 == b.access_sha256
                else { throw DraftEditError.invalidPoint }
            }
        }
        if isPickup { pickup = place } else { dropoff = place }
    }

    func reviewed() throws -> TripDraft {
        guard insideRelease, let pickup, let dropoff else { throw DraftEditError.invalidPoint }
        let result = TripDraft(pickup: pickup, destination: dropoff)
        _ = try PassengerJourney(result, release: scope.release, directed: scope.directed, accessHash: scope.accessHash)
        return result
    }
}
