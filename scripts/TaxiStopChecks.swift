import Foundation

/// Synthetic responses only, through the same decoder and picker state as iOS.
@MainActor private final class StopFixture: DirectedPinService {
    typealias Fields = [String: Any]
    var sent: [DirectedStop.Request] = []
    var pins: [GeoPoint] = []
    var policy: PickupOptions.Policy = .general
    var fields: Fields = [:]
    var row: Fields = [:]
    var legacy: [RidePlace] = []
    var pause: (() async -> Void)?
    var deny = false
    var directedFailure = false
    let release: SpectorMapRelease

    init(_ release: SpectorMapRelease) { self.release = release }

    func reverse(_ point: GeoPoint, language: String) async throws -> RidePlace {
        RidePlace(name: language, point: point)
    }

    func pickupOptions(_ point: GeoPoint, siteID: String?) async throws -> PickupOptions {
        pins.append(point)
        if deny { throw RideError.unauthorized }
        return PickupOptions(policy: policy, siteStatus: "not_requested", fallbackRequired: true,
                             truncated: false, candidates: legacy)
    }

    func directedOptions(_ request: DirectedStop.Request) async throws -> PickupOptions {
        sent.append(request)
        if let pause { await pause() }
        if directedFailure { throw RideError.serviceUnavailable }
        if deny { throw RideError.unauthorized }
        let pin = request.coordinate
        let code = String(repeating: request.role == "pickup" ? "c" : "d", count: 64)
        var candidate: Fields = [
            "selection_id": code, "road": ["coordinate": ["lat": pin.lat + 0.0001, "lon": pin.lon]],
            "geometric_side": "right", "fallback_reasons": [], "evidence": "nearby_mapped_entrance",
            "confidence": "mapped_evidence_with_path", "requires_local_confirmation": true,
            "site_match": request.site_id == nil ? "not_requested" : "linked_entrance",
            "linked_site_ids": ["node:42"], "passenger_offset_m": 11.1,
            "walking": ["status": "mapped_path", "distance_m": 18, "passenger_gap_m": 1, "road_gap_m": 2]
        ]
        candidate.merge(row) { _, replacement in replacement }
        var opposite = candidate
        opposite["selection_id"] = String(repeating: "e", count: 64)
        opposite["geometric_side"] = "left"
        opposite["fallback_reasons"] = ["approach_unconfirmed", "opposite_side"]
        var envelope: Fields = [
            "endpoint_version": "directed-endpoint-v1", "role": request.role, "policy_status": policy.rawValue,
            "requested_coordinate": ["lat": pin.lat, "lon": pin.lon],
            "driving_side": "right", "approach_origin_ambiguous": false,
            "graph_sha256": release.manifest.graph_sha256, "gazetteer_sha256": release.manifest.gazetteer_sha256,
            "access_sha256": String(repeating: "f", count: 64), "candidate_search_truncated": false,
            "stopping_permission_verified": false, "pedestrian_access_verified": false, "curb_side_verified": false,
            "fallback_required": false, "fallback_reasons": [], "candidates": [candidate, opposite]
        ]
        envelope["requested_site_id"] = request.site_id
        envelope["horizontal_accuracy_m"] = request.horizontal_accuracy_m
        envelope.merge(fields) { _, replacement in replacement }
        let data = try JSONSerialization.data(withJSONObject: envelope)
        let response = try JSONDecoder().decode(DirectedEndpointResponse.self, from: data)
        return try response.options(for: request, release: release)
    }
}

@main @MainActor
struct TaxiStopChecks {
    enum Failure: Error { case mismatch(String) }
    private static var count = 0
    static func check(_ value: Bool, _ description: String) throws {
        guard value else { throw Failure.mismatch(description) }
        count += 1
    }

    static func main() async throws {
        let graph = String(repeating: "a", count: 64)
        let gazetteer = String(repeating: "b", count: 64)
        let origin = try PassengerOrigin("https://passenger.invalid")
        let release = SpectorMapRelease(version: graph, manifest: .init(schema_version: 1,
            graph_sha256: graph, gazetteer_sha256: gazetteer, bounds: [46.5, 24.5, 47, 25],
            min_zoom: 6, max_zoom: 18, source: .init(attribution: "Synthetic fixture")),
            tilejson: origin.endpoint("/tilejson"), style_ar: origin.endpoint("/ar"),
            style_en: origin.endpoint("/en"), labels_available: false)
        let a = GeoPoint(latitude: 24.70, longitude: 46.68)
        let b = GeoPoint(latitude: 24.9576, longitude: 46.6987)
        let outside = GeoPoint(latitude: 41.3, longitude: 69.27)
        let service = StopFixture(release)
        let hint = TaxiEntranceHint(point: a, title: "المدخل", number: 2)
        try check(hint.matches(a) && !hint.matches(b), "hint bound to the passenger pin")
        try check(!TaxiEntranceHint(point: a, title: " ", number: nil).matches(a), "empty title")
        func scope(_ session: UUID, _ pickup: Bool = true, directed: Bool = true) -> TaxiPinScope {
            let connection = PassengerConnection(origin: origin, code: graph, sessionID: session,
                expires: .distantFuture, fares: [.standard], driverSimulationEnabled: false,
                release: release, maps06: directed ? PassengerConnection.directedVersion : nil)
            return TaxiPinScope(connection, pickup: pickup, selectingStop: true, start: a, source: nil, hint: hint)
        }
        let session = UUID()
        try check(scope(session) == scope(session), "same picker identity")
        try check(scope(session) != scope(UUID()) && scope(session) != scope(session, false)
                  && scope(session) != scope(session, directed: false), "replaced session, role and capability")

        func pin(_ pickup: Bool, directed: Bool = true, source: RidePlace? = nil, digest: String? = nil) -> PinSelection {
            PinSelection(pickup: pickup, gazetteer: gazetteer, source: source,
                         directed: directed, graph: digest ?? graph, covers: release.contains)
        }
        func resolve(_ state: PinSelection, at point: GeoPoint = a) async throws -> UUID {
            state.settle(at: point, language: "ar")
            guard let work = state.request else { throw Failure.mismatch("no request") }
            await state.resolve(work, service: service, debounce: .zero)
            return work.id
        }
        var chosen: [RidePlace] = []
        for pickup in [true, false] {
            let point = pickup ? a : b
            var source = RidePlace(name: "Server hit", point: point)
            source.sourceID = "node:42"
            source.sourceGazetteer = pickup ? gazetteer : graph
            service.policy = pickup ? .general : .airport
            let state = pin(pickup, source: source)
            let id = try await resolve(state, at: point)
            try check(service.sent.last?.site_id == (pickup ? "node:42" : nil), "discard stale source")
            try check(service.sent.last?.role == (pickup ? "pickup" : "dropoff"), "wire role")
            try check(!state.canConfirm && state.review == nil && state.choices.count == 2, "no automatic selection")
            let first = state.choices[0], blocked = state.choices[1]
            try check(first.point == blocked.point && blocked.directedStop?.warningKey == "pin.wrongSide", "coincident sides")
            state.togglePreview(blocked, requestID: id)
            try check(state.preview == nil, "opposite side rejected")
            state.togglePreview(first, requestID: id)
            guard let preview = state.preview else { throw Failure.mismatch("preview") }
            try check(state.review == nil, "not available before fresh check")
            await state.checkPreview(preview, service: service)
            guard let review = state.review else { throw Failure.mismatch("checked review") }
            try check(state.reviewNoticeKey == "pin.checkCurb", "road policy not legal permission")
            try check(state.confirmReview(review, language: "ru") { _ in true } == nil, "locale")
            try check(state.confirmReview(review, language: "ar") { $0 == first.point } == nil, "renderer at vehicle")
            guard let confirmed = state.confirmReview(review, language: "ar", isSettled: { $0 == point }) else {
                throw Failure.mismatch("explicit review")
            }
            try check(confirmed.passengerPin.point == point && confirmed.directedStop?.road == first.point, "two distinct points")
            try check(confirmed.pickupInfo?.selectedPolicy == service.policy.rawValue, "fresh policy persisted")
            try check(state.confirmReview(review, language: "ar") { _ in true } == nil, "single commit")
            chosen.append(confirmed)
        }
        let journey = try PassengerJourney(TripDraft(pickup: chosen[0], destination: chosen[1]), release: release, directed: true)
        let serialized = try JSONEncoder().encode(journey)
        let wire = try JSONSerialization.jsonObject(with: serialized) as? [String: Any]
        let body = wire?["pickup_stop"] as? [String: Any]
        try check(Set(body?.keys.map { $0 } ?? []) == ["request", "selection_id"], "only a selection ID and a request")
        try check(!String(decoding: serialized, as: UTF8.self).contains(hint.title), "local title never sent")
        do {
            _ = try PassengerJourney(TripDraft(pickup: chosen[1], destination: chosen[0]), release: release, directed: true)
            throw Failure.mismatch("reversed roles")
        } catch RideError.conflict { count += 1 }

        service.policy = .general
        let failed = pin(true)
        service.directedFailure = true
        _ = try await resolve(failed)
        try check(failed.optionsFailed && failed.review == nil && service.pins.isEmpty, "no legacy downgrade")
        service.directedFailure = false
        let outdated = pin(true, digest: gazetteer)
        _ = try await resolve(outdated)
        try check(outdated.optionsFailed && outdated.choices.isEmpty, "old graph")
        let otherRegion = pin(false)
        otherRegion.settle(at: outside, language: "ru")
        try check(otherRegion.request == nil && otherRegion.outside, "outside release")
        for fields: [String: Any] in [
            ["role": "dropoff"], ["requested_site_id": "local-id"], ["gazetteer_sha256": graph],
            ["graph_sha256": gazetteer], ["curb_side_verified": true], ["approach_origin_ambiguous": true],
            ["requested_coordinate": ["lat": b.latitude, "lon": b.longitude]]
        ] {
            service.fields = fields
            let state = pin(true)
            _ = try await resolve(state)
            try check(state.choices.isEmpty && state.optionsFailed, "untrusted envelope \(fields.keys)")
        }
        service.fields = [:]
        for row: [String: Any] in [
            ["passenger_offset_m": 100], ["requires_local_confirmation": false],
            ["selection_id": String(repeating: "e", count: 64)], ["geometric_side": "undetermined"],
            ["road": ["coordinate": ["lat": 24.71, "lon": 46.68]], "passenger_offset_m": 1112],
            ["road": ["coordinate": ["lat": outside.latitude, "lon": outside.longitude]]],
            ["walking": ["status": "unavailable"]]
        ] {
            service.row = row
            let state = pin(true)
            _ = try await resolve(state)
            try check(state.choices.isEmpty && state.optionsFailed, "untrusted candidate \(row.keys)")
        }
        service.row = [:]
        let stale = pin(false)
        let id = try await resolve(stale)
        let first = stale.choices[0]
        stale.togglePreview(first, requestID: id)
        guard let old = stale.preview else { throw Failure.mismatch("stale preview") }
        service.pause = { stale.cancelReview() }
        await stale.checkPreview(old, service: service)
        service.pause = nil
        try check(stale.review == nil && stale.previewStatus == .idle, "late callback")
        stale.togglePreview(first, requestID: id)
        guard let current = stale.preview else { throw Failure.mismatch("new preview") }
        service.row = ["selection_id": graph]
        await stale.checkPreview(current, service: service)
        try check(stale.previewStatus == .failed && stale.review == nil, "changed ID")
        service.row = [:]

        for policy in [PickupOptions.Policy.staging, .ambiguous, .unknown] {
            service.policy = policy
            for directed in [false, true] {
                let restricted = pin(true, directed: directed)
                _ = try await resolve(restricted)
                try check(restricted.restricted && !restricted.canConfirm && restricted.choices.isEmpty, "restricted zone")
            }
        }
        service.policy = .general
        let manual = pin(true, directed: false)
        let mid = try await resolve(manual)
        let requestsBeforeReview = service.pins.count
        manual.reviewPin(mid)
        try check(manual.review == nil && manual.busy, "recheck original policy")
        guard let reload = manual.request else { throw Failure.mismatch("manual reload") }
        await manual.resolve(reload, service: service, debounce: .zero)
        guard let seen = manual.review else { throw Failure.mismatch("manual review") }
        try check(service.pins.count == requestsBeforeReview + 1 && manual.reviewNoticeKey == "pin.manualPickup", "manual warning")
        manual.cancelReview()
        try check(manual.confirmReview(seen, language: "ar") { _ in true } == nil, "discarded manual review")
        manual.reviewPin(reload.id)
        service.policy = .staging
        guard let changed = manual.request else { throw Failure.mismatch("policy reload") }
        await manual.resolve(changed, service: service, debounce: .zero)
        try check(manual.restricted && manual.review == nil, "zone changed after first check")
        service.policy = .general
        let drop = pin(false, directed: false)
        let did = try await resolve(drop, at: b)
        drop.reviewPin(did)
        guard let prior = drop.review else { throw Failure.mismatch("manual dropoff review") }
        drop.cancelReview()
        drop.reviewPin(did)
        try check(drop.confirmReview(prior, language: "ar") { _ in true } == nil, "previous dropoff review")
        try check(drop.reviewNoticeKey == "pin.manualDropoff" && drop.review != nil, "unverified dropoff")

        func legacy(_ fields: [String: Any] = [:], candidate: [String: Any] = [:]) throws -> PickupOptions {
            var row: [String: Any] = [
                "coordinate": ["lat": 24.7001, "lon": 46.68], "passenger_offset_m": 11.12,
                "evidence": "approximate_road", "confidence": "approximate_road", "linked_site_ids": [],
                "walking": ["status": "unavailable"], "requires_local_confirmation": true
            ]
            row.merge(candidate) { _, new in new }
            var data: [String: Any] = [
                "candidates": [row, row], "site_status": "not_requested", "policy_status": service.policy.rawValue,
                "candidate_search_truncated": false, "fallback_required": true, "graph_sha256": graph,
                "gazetteer_sha256": gazetteer, "stopping_permission_verified": false,
                "pedestrian_access_verified": false, "curb_side_verified": false
            ]
            data.merge(fields) { _, new in new }
            let response = try JSONDecoder().decode(MobileMapService.PickupResult.self,
                from: JSONSerialization.data(withJSONObject: data))
            return try MobileMapService.checkedPickup(response, at: a, release: release)
        }
        for flag in ["curb_side_verified", "pedestrian_access_verified", "stopping_permission_verified"] {
            do {
                _ = try legacy([flag: true])
                throw Failure.mismatch("unsupported v1 claim")
            } catch RideError.conflict { count += 1 }
        }
        for row: [String: Any] in [
            ["passenger_offset_m": 1.5], ["requires_local_confirmation": false],
            ["coordinate": ["lat": 24.71, "lon": 46.68], "passenger_offset_m": 1112.0],
            ["walking": ["status": "mapped_path", "distance_m": -3]]
        ] {
            do {
                _ = try legacy(candidate: row)
                throw Failure.mismatch("invalid legacy candidate")
            } catch RideError.conflict { count += 1 }
        }
        let unknown = try legacy(["policy_status": "unknown_zone"])
        try check(unknown.candidates.isEmpty && !unknown.policy.permitsSelection, "unsafe v1 zone")
        let zone = try legacy(["policy_status": PickupOptions.Policy.airport.rawValue])
        try check(zone.policy == .airport && zone.candidates.count == 1, "legacy airport, duplicate candidate")
        guard let road = try legacy().candidates.first else { throw Failure.mismatch("v1 road") }
        service.legacy = [road]
        let fallback = pin(true, directed: false)
        let fid = try await resolve(fallback)
        fallback.togglePreview(road, requestID: fid)
        guard let preview = fallback.preview else { throw Failure.mismatch("legacy choice") }
        await fallback.checkPreview(preview, service: service)
        try check(service.pins.last == road.point && fallback.reviewNoticeKey == "pin.approximateCurb", "road-specific policy and warning")
        fallback.cancelReview()
        fallback.togglePreview(road, requestID: fid)
        guard let recheck = fallback.preview else { throw Failure.mismatch("legacy recheck") }
        service.deny = true
        await fallback.checkPreview(recheck, service: service)
        try check(fallback.sessionDenied && fallback.review == nil && fallback.choices.isEmpty, "expired credentials")
        print("PASS \(count) synthetic taxi stop checks — sides, selection, role, graph, release, policy, retries and manual review")
    }
}
