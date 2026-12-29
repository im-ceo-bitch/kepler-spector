import Foundation

/// Synthetic orders follow PassengerRideDTO, including the operator's
/// state strings and revisions. No claim of live dispatch or map coverage.
@main
struct TaxiStatusChecks {
    enum Failure: Error { case mismatch(String) }
    static func check(_ condition: Bool, _ label: String) throws {
        if !condition { throw Failure.mismatch(label) }
    }

    static func main() throws {
        let graph = String(repeating: "a", count: 64)
        let origin = try PassengerOrigin("https://passenger.invalid")
        let release = SpectorMapRelease(version: graph,
            manifest: .init(schema_version: 1, graph_sha256: graph, gazetteer_sha256: graph,
                            bounds: [46.60, 24.60, 46.80, 24.80], min_zoom: 0, max_zoom: 16,
                            source: .init(attribution: "Local fixture")),
            tilejson: origin.endpoint("/tilejson"), style_ar: origin.endpoint("/ar"),
            style_en: origin.endpoint("/en"), labels_available: false)
        func road(_ pickup: Bool, side: String = "right") -> RidePlace {
            let point = pickup ? RidePlace.olaya.point : RidePlace.kingdom.point
            let pin = GeoPoint(latitude: point.latitude + 0.0001, longitude: point.longitude)
            let request = DirectedStop.Request(role: pickup ? "pickup" : "dropoff", coordinate: .init(pin),
                                               site_id: nil, horizontal_accuracy_m: nil)
            let policy = PickupOptions.Policy.general.rawValue
            var place = RidePlace(name: pickup ? "A" : "B", detail: "Wrong side in cached label", point: point)
            place.sourceGazetteer = graph
            place.directedStop = DirectedStop(selection_id: String(repeating: pickup ? "b" : "c", count: 64),
                request: request, road: point, graph_sha256: graph, gazetteer_sha256: graph, access_sha256: nil,
                geometric_side: side, driving_side: "right", fallback_reasons: [])
            place.pickupInfo = PickupInfo(evidence: pickup ? "nearby_mapped_entrance" : "mapped_taxi_stand",
                confidence: "mapped_evidence_with_path", entry_kind: pickup ? "main_entrance" : nil,
                linked_site_ids: [], passenger_offset_m: 11.12,
                walking: .init(status: "mapped_path", distance_m: 15, passenger_gap_m: 1, road_gap_m: 2),
                requires_local_confirmation: true, fallback_required: false,
                site_status: "not_requested", policy_status: policy, selectedPolicy: policy,
                stopping_permission_verified: false, pedestrian_access_verified: false, curb_side_verified: false)
            return place
        }
        let id = UUID()
        let key = UUID()
        let draft = TripDraft(pickup: road(true), destination: road(false))
        let time: Int64 = 1_800_000_000_000
        let now = Date(timeIntervalSince1970: Double(time) / 1000 + 60)
        let quote = PassengerQuoteDTO(id: UUID(), service_class: "economy", total_halalas: 1_245,
            currency: "SAR", expires_at_ms: time + 30_000, distance_m: 4_128, driving_seconds: 451,
            plan_id: String(repeating: "d", count: 64))
        func request(_ selected: TripDraft) throws -> BookingRequest {
            .init(idempotencyKey: key, draft: selected, quote: try quote.fare(), payment: .cash, preferences: [])
        }
        func state(_ name: String, revision: Int, selected: TripDraft? = nil) throws -> Ride {
            let dto = PassengerRideDTO(id: id, booking_id: key, pickup: .init(RidePlace.olaya.point),
                dropoff: .init(RidePlace.kingdom.point), state: name, revision: revision,
                created_at_ms: time, updated_at_ms: time + Int64(revision) * 1000, quote: quote, telemetry: nil)
            return try dto.ride(request: selected.map(request))
        }

        var previous: Ride?
        for (index, entry) in [("requested", RidePhase.searching), ("assigned", .assigned),
           ("accepted", .assigned), ("arrived", .arrived), ("in_progress", .inProgress), ("completed", .completed)].enumerated() {
            let ride = try state(entry.0, revision: index + 1, selected: draft)
            try check(ride.phase == entry.1 && ride.assignment == nil, "state without invented driver")
            try check(previous?.accepts(ride) != false, "forward revision")
            if let previous { try check(!ride.accepts(previous), "reject delayed status") }
            let cue = RideStopCue(ride, freshness: .current, release: release)
            let event = ride.statusEvent(at: now)
            switch ride.phase {
            case .searching, .assigned, .arrived:
                try check(cue?.place == draft.pickup && cue?.sideKey == "pin.sideRight", "pickup and side")
                try check(cue?.landmarkKey == "pin.nearMain" && cue?.mappedWalk == 15, "mapped segment")
                if ride.phase == .arrived { try check(event?.date == ride.phaseChangedAt, "arrival timestamp") }
                if ride.phase == .searching { try check(event?.date == ride.createdAt, "booking timestamp") }
            case .inProgress:
                try check(cue?.place == draft.destination && cue?.landmarkKey == "mobile.stand", "drop-off")
                try check(event == nil && !ride.phase.canCancel, "aboard")
            case .completed:
                try check(cue == nil && event?.titleKey == "active.closedTime", "terminal")
            case .cancelled: throw Failure.mismatch("unexpected cancellation")
            }
            try check(RideStopCue(ride, freshness: .stale, release: release) == nil, "no stale instruction")
            try check(ride.statusEvent(at: ride.createdAt.addingTimeInterval(-1)) == nil, "no future events")
            try check(ride.remoteArrival(decision: nil, at: now) == nil, "no time from quoted duration")
            previous = ride
        }

        let assigned = try state("assigned", revision: 2, selected: draft)
        let recovered = try state("assigned", revision: 2)
        let recoveredCue = RideStopCue(recovered, freshness: .current, release: release)
        try check(recoveredCue?.place.point == draft.pickup.point && recoveredCue?.sideKey == nil, "recovery")
        var invalid = draft
        invalid.destination = road(false, side: "left")
        var blocked = try state("assigned", revision: 2, selected: invalid)
        try check(RideStopCue(blocked, freshness: .current, release: release)?.sideKey == nil, "opposite side")
        invalid = draft
        invalid.pickup.pickupInfo?.selectedPolicy = nil
        blocked = try state("assigned", revision: 2, selected: invalid)
        try check(RideStopCue(blocked, freshness: .current, release: release)?.sideKey == nil, "unconfirmed")
        let intent = RideCancellationIntent(assigned)
        func review(_ ride: Ride?, _ status: RideStatusFreshness, _ read: Date?) -> RideCancellationReview {
            .init(intent: intent, ride: ride, freshness: status, confirmedAt: read, openedAt: now)
        }
        try check(review(assigned, .current, now.addingTimeInterval(-1)) == .verify, "read predates opening")
        try check(review(assigned, .stale, now) == .verify, "lost reply needs GET")
        try check(review(assigned, .current, now) == .ready, "confirmed same revision")
        let released = try state("requested", revision: 3, selected: draft)
        try check(assigned.accepts(released) && review(released, .current, now) == .changed, "vehicle released")
        let boarded = try state("in_progress", revision: 5, selected: draft)
        try check(review(boarded, .current, now) == .unavailable, "boarding during confirmation")
        try check(review(nil, .current, now) == .unavailable, "order dismissed")
        for name in ["cancelled", "aborted"] {
            let closed = try state(name, revision: 6, selected: draft)
            try check(closed.phase == .cancelled && !closed.accepts(assigned), "terminal stays closed")
            try check(RideStopCue(closed, freshness: .current, release: release) == nil, "no terminal guidance")
            try check(review(closed, .current, now) == .unavailable, "no duplicate cancellation")
        }
        var local = assigned
        local.serverRevision = nil
        let demo = RideCancellationReview(intent: .init(local), ride: local, freshness: .local, confirmedAt: nil, openedAt: now)
        try check(demo == .ready, "local mode has no network dependency")
        print("PASS taxi status: 8 server states, pickup/drop-off evidence, recovery, freshness and cancellation races")
    }
}
