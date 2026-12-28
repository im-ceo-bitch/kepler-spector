import Foundation
import XCTest
@testable import Spector

// The service deliberately ignores task cancellation. A result must still belong
// to the visible request when the service returns, regardless of callback order.
@MainActor
private final class PinGate {
    private var continuation: CheckedContinuation<Void, Never>?
    private var opened = false

    func pause() async {
        if opened { return }
        await withCheckedContinuation { continuation = $0 }
    }

    func waitUntilPaused() async {
        let deadline = ContinuousClock.now.advanced(by: .seconds(3))
        while continuation == nil && ContinuousClock.now < deadline {
            await Task.yield()
        }
        if continuation == nil {
            open()
            XCTFail("The request never reached the expected service call")
        }
    }

    func open() {
        opened = true
        let waiter = continuation
        continuation = nil
        waiter?.resume()
    }
}

@MainActor
private final class PinService: DirectedPinService {
    var directed: [DirectedStop.Request] = []
    func directedOptions(_ request: DirectedStop.Request) async throws -> PickupOptions {
        directed.append(request)
        return try await suggestions()
    }

    var addresses: [(GeoPoint, String)] = []
    var pickups: [(GeoPoint, String?)] = []
    var lookup: (GeoPoint, String) async throws -> RidePlace = { point, language in
        RidePlace(name: language, point: point)
    }
    var suggestions: () async throws -> PickupOptions = {
        PickupOptions(policy: .general, siteStatus: "not_requested", fallbackRequired: true,
                      truncated: false, candidates: [])
    }

    func reverse(_ point: GeoPoint, language: String) async throws -> RidePlace {
        addresses.append((point, language))
        return try await lookup(point, language)
    }

    func pickupOptions(_ point: GeoPoint, siteID: String?) async throws -> PickupOptions {
        pickups.append((point, siteID))
        return try await suggestions()
    }
}

final class PinSelectionTests: XCTestCase {
    private let a = GeoPoint(latitude: 24.70, longitude: 46.68)
    private let b = GeoPoint(latitude: 24.71, longitude: 46.68)
    private let far = GeoPoint(latitude: 24.72, longitude: 48.02)

    @MainActor
    private func selection(pickup: Bool = true, source: RidePlace? = nil) -> PinSelection {
        PinSelection(pickup: pickup, gazetteer: "dataset-1", source: source) {
            (24...25).contains($0.latitude) && (46...47).contains($0.longitude)
        }
    }

    private func candidate(_ point: GeoPoint, policy: PickupOptions.Policy = .general,
                           requiresConfirmation: Bool = true) -> RidePlace {
        var place = RidePlace(name: "Road point", point: point)
        place.pickupInfo = PickupInfo(
            evidence: "nearby_mapped_entrance", confidence: "mapped_evidence",
            entry_kind: "entrance", linked_site_ids: ["node:42"], passenger_offset_m: 18,
            walking: .init(status: "unavailable", distance_m: nil, passenger_gap_m: nil, road_gap_m: nil),
            requires_local_confirmation: requiresConfirmation, fallback_required: true,
            site_status: "linked_entrances", policy_status: policy.rawValue,
            stopping_permission_verified: false, pedestrian_access_verified: false, curb_side_verified: false)
        return place
    }

    private func endpointRelease() throws -> SpectorMapRelease {
        let url = try XCTUnwrap(URL(string: "https://sandbox.invalid/test"))
        return SpectorMapRelease(version: String(repeating: "d", count: 64),
            manifest: .init(schema_version: 1, graph_sha256: String(repeating: "a", count: 64),
                gazetteer_sha256: String(repeating: "b", count: 64), bounds: [46, 24, 47, 25],
                min_zoom: 6, max_zoom: 18, source: .init(attribution: "Synthetic test")),
            tilejson: url, style_ar: url, style_en: url, labels_available: false)
    }

    /// Opposite directed edges can project to the same point. Policy is
    /// deliberately separate from the geocoder and must be explicitly supplied.
    private func endpoints(_ request: DirectedStop.Request, _ release: SpectorMapRelease,
                           policy: String? = PickupOptions.Policy.general.rawValue,
                           id: String = String(repeating: "c", count: 64)) throws -> DirectedEndpointResponse {
        let road: [String: Any] = ["coordinate": ["lat": a.latitude + 0.0001, "lon": a.longitude]]
        let primary: [String: Any] = [
            "selection_id": id, "road": road, "geometric_side": "right", "fallback_reasons": [],
            "evidence": "nearby_mapped_entrance", "confidence": "mapped_evidence_with_path",
            "site_match": "linked_entrance", "linked_site_ids": ["node:42"], "passenger_offset_m": 11.1,
            "requires_local_confirmation": true, "walking": ["status": "mapped_path", "distance_m": 15.2]
        ]
        var blocked = primary
        blocked["geometric_side"] = "left"
        blocked["selection_id"] = String(repeating: "e", count: 64)
        blocked["fallback_reasons"] = ["opposite_side"]
        var data: [String: Any] = [
            "endpoint_version": "directed-endpoint-v1", "role": request.role, "requested_site_id": "node:42",
            "requested_coordinate": ["lat": a.latitude, "lon": a.longitude], "horizontal_accuracy_m": 3.5,
            "driving_side": "right", "approach_origin_ambiguous": false,
            "graph_sha256": release.manifest.graph_sha256, "gazetteer_sha256": release.manifest.gazetteer_sha256,
            "access_sha256": String(repeating: "f", count: 64), "candidate_search_truncated": false,
            "stopping_permission_verified": false, "pedestrian_access_verified": false, "curb_side_verified": false,
            "fallback_required": false, "fallback_reasons": [], "candidates": [primary, blocked]
        ]
        data["policy_status"] = policy
        return try JSONDecoder().decode(DirectedEndpointResponse.self, from: JSONSerialization.data(withJSONObject: data))
    }

    @MainActor
    func testDirectedSelectionsKeepOriginalPinAndDistinctSidesForBothRoles() async throws {
        let release = try endpointRelease()
        for pickup in [true, false] {
            var source = RidePlace(name: "Terminal", point: a)
            source.sourceID = "node:42"
            source.sourceGazetteer = release.manifest.gazetteer_sha256
            let pin = PinSelection(pickup: pickup, gazetteer: release.manifest.gazetteer_sha256,
                                   source: source, directed: true, covers: release.contains)
            let service = PinService()
            let query = DirectedStop.Request(role: pickup ? "pickup" : "dropoff", coordinate: .init(a),
                                             site_id: source.sourceID, horizontal_accuracy_m: 3.5)
            let response = try endpoints(query, release)
            service.suggestions = { try response.options(for: query, release: release) }
            pin.settle(at: a, language: "ar", accuracy: 3.5)
            let work = try XCTUnwrap(pin.request)
            await pin.resolve(work, service: service, debounce: .zero)
            XCTAssertEqual(service.directed, [query])
            XCTAssertTrue(service.pickups.isEmpty)
            XCTAssertEqual(pin.address?.name, source.name)
            XCTAssertFalse(pin.canConfirm)
            XCTAssertEqual(pin.choices.count, 2)
            let good = try XCTUnwrap(pin.choices.first)
            let blocked = try XCTUnwrap(pin.choices.last)
            XCTAssertEqual(good.point, blocked.point)
            XCTAssertNotEqual(good.directedStop?.selection_id, blocked.directedStop?.selection_id)
            XCTAssertEqual(blocked.directedStop?.warningKey, "pin.wrongSide")
            pin.togglePreview(blocked, requestID: work.id)
            XCTAssertNil(pin.preview)
            pin.togglePreview(good, requestID: work.id)
            let preview = try XCTUnwrap(pin.preview)
            XCTAssertFalse(pin.canConfirmPreview)
            let changed = try endpoints(query, release, id: String(repeating: "1", count: 64))
            service.suggestions = { try changed.options(for: query, release: release) }
            await pin.checkPreview(preview, service: service)
            XCTAssertFalse(pin.canConfirmPreview)
            XCTAssertEqual(pin.previewStatus, .failed)
            pin.retryPreview(preview.id)
            let current = try XCTUnwrap(pin.preview)
            service.suggestions = { try response.options(for: query, release: release) }
            await pin.checkPreview(current, service: service)
            XCTAssertEqual(service.directed, [query, query, query])
            let choice = try XCTUnwrap(pin.confirm(good, requestID: work.id, language: "ar",
                                                    previewID: current.id) { $0 == self.a })
            let persisted = try JSONDecoder().decode(RidePlace.self, from: JSONEncoder().encode(choice))
            let stop = try XCTUnwrap(persisted.directedStop)
            XCTAssertEqual(stop.requested, a)
            XCTAssertEqual(stop.siteID, source.sourceID)
            XCTAssertNotEqual(stop.road, stop.requested)
            let bookmark = persisted.passengerPin
            XCTAssertEqual(bookmark.point, a)
            XCTAssertEqual(bookmark.sourceID, source.sourceID)
            XCTAssertEqual(bookmark.sourceGazetteer, source.sourceGazetteer)
            XCTAssertNil(bookmark.directedStop)
            XCTAssertNil(bookmark.pickupInfo)
            XCTAssertEqual(bookmark.passengerPin, bookmark)
            try stop.validated(pickup: pickup, point: choice.point, release: release)
            XCTAssertThrowsError(try stop.validated(pickup: !pickup, point: choice.point, release: release))
            XCTAssertThrowsError(try stop.validated(pickup: pickup, point: a, release: release))
            let body = try JSONSerialization.jsonObject(with: JSONEncoder().encode(stop.wire))
            XCTAssertEqual(Set(try XCTUnwrap(body as? [String: Any]).keys), ["selection_id", "request"])
        }
    }

    @MainActor
    func testDirectedEndpointsFailClosedForUntrustedOrMissingPolicyAndStaleResults() async throws {
        let release = try endpointRelease()
        let query = DirectedStop.Request(role: "dropoff", coordinate: .init(a), site_id: "node:42", horizontal_accuracy_m: 3.5)
        XCTAssertThrowsError(try endpoints(query, release, policy: nil))
        for policy in ["future_policy", PickupOptions.Policy.staging.rawValue] {
            let answer = try endpoints(query, release, policy: policy).options(for: query, release: release)
            XCTAssertFalse(answer.policy.permitsSelection)
            XCTAssertTrue(answer.candidates.isEmpty)
        }
        XCTAssertThrowsError(try endpoints(query, release, id: String(repeating: "e", count: 64))
            .options(for: query, release: release))
        let stale = DirectedStop.Request(role: "pickup", coordinate: .init(a), site_id: "node:42", horizontal_accuracy_m: 3.5)
        XCTAssertThrowsError(try endpoints(stale, release).options(for: query, release: release))
        let pin = PinSelection(pickup: false, gazetteer: release.manifest.gazetteer_sha256,
                               source: nil, directed: true, covers: release.contains)
        let service = PinService()
        service.suggestions = { throw RideError.serviceUnavailable }
        pin.settle(at: a, language: "en")
        let work = try XCTUnwrap(pin.request)
        await pin.resolve(work, service: service, debounce: .zero)
        XCTAssertTrue(pin.optionsFailed)
        XCTAssertFalse(pin.canConfirm)
        XCTAssertTrue(service.pickups.isEmpty)
        XCTAssertNil(pin.confirm(try XCTUnwrap(pin.address), requestID: work.id, language: "en") { _ in true })
    }

    @MainActor
    func testOldAddressDoesNotWinAfterReturningToOriginalPoint() async throws {
        let pin = selection(), service = PinService(), gate = PinGate()
        service.lookup = { point, _ in
            await gate.pause()
            return RidePlace(name: "Old address", point: point)
        }
        pin.settle(at: a, language: "ar")
        let old = try XCTUnwrap(pin.request)
        let first = Task { await pin.resolve(old, service: service, debounce: .zero) }
        await gate.waitUntilPaused()
        pin.invalidate()
        pin.settle(at: b, language: "ar")
        pin.settle(at: a, language: "ar")
        let latest = try XCTUnwrap(pin.request)
        XCTAssertNotEqual(old.id, latest.id)
        service.lookup = { point, _ in RidePlace(name: "New address", point: point) }
        await pin.resolve(latest, service: service, debounce: .zero)
        gate.open()
        await first.value
        XCTAssertEqual(pin.address?.name, "New address")
        XCTAssertTrue(pin.canConfirm)
        XCTAssertEqual(service.addresses.count, 2)
        XCTAssertEqual(service.pickups.count, 1)
    }

    @MainActor
    func testDelayedPickupCannotReplaceNewerPolicyOrClearBusyState() async throws {
        let pin = selection(), service = PinService(), gate = PinGate()
        let road = candidate(b)
        service.suggestions = {
            await gate.pause()
            return PickupOptions(policy: .general, siteStatus: "linked_entrances",
                                 fallbackRequired: false, truncated: false, candidates: [road])
        }
        pin.settle(at: a, language: "en")
        let old = try XCTUnwrap(pin.request)
        let pending = Task { await pin.resolve(old, service: service, debounce: .zero) }
        await gate.waitUntilPaused()
        XCTAssertEqual(pin.address?.point, a)
        XCTAssertTrue(pin.busy)
        XCTAssertFalse(pin.canConfirm)
        pin.settle(at: b, language: "en")
        gate.open()
        await pending.value
        XCTAssertTrue(pin.busy)
        XCTAssertNil(pin.address)
        XCTAssertNil(pin.options)
        XCTAssertTrue(pin.choices.isEmpty)
        service.suggestions = {
            PickupOptions(policy: .staging, siteStatus: "not_requested",
                          fallbackRequired: true, truncated: true, candidates: [])
        }
        let latest = try XCTUnwrap(pin.request)
        await pin.resolve(latest, service: service, debounce: .zero)
        XCTAssertTrue(pin.restricted)
        XCTAssertTrue(pin.options?.truncated == true)
        XCTAssertFalse(pin.canConfirm)
    }

    @MainActor
    func testGesturesCoalesceAndCancelDebounceBeforeAnyRequest() async throws {
        let pin = selection(), service = PinService()
        pin.settle(at: a, language: "en")
        let work = try XCTUnwrap(pin.request)
        pin.settle(at: a, language: "en")
        XCTAssertEqual(pin.request, work)
        let pending = Task { await pin.resolve(work, service: service, debounce: .seconds(30)) }
        await Task.yield()
        pending.cancel()
        pin.invalidate()
        await pending.value
        XCTAssertFalse(pin.busy)
        XCTAssertNil(pin.request)
        XCTAssertTrue(service.addresses.isEmpty)
        XCTAssertTrue(service.pickups.isEmpty)
        pin.settle(at: a, language: "en")
        let next = try XCTUnwrap(pin.request)
        XCTAssertNotEqual(work.id, next.id)
        await pin.resolve(work, service: service, debounce: .zero)
        await pin.resolve(next, service: service, debounce: .zero)
        await pin.resolve(next, service: service, debounce: .zero)
        XCTAssertEqual(service.addresses.count, 1)
        XCTAssertEqual(service.pickups.count, 1)
    }

    @MainActor
    func testCancellationDiscardsLateSessionDenial() async throws {
        let pin = selection(), service = PinService(), gate = PinGate()
        service.lookup = { _, _ in
            await gate.pause()
            throw RideError.unauthorized
        }
        pin.settle(at: a, language: "en")
        let work = try XCTUnwrap(pin.request)
        let pending = Task { await pin.resolve(work, service: service, debounce: .zero) }
        await gate.waitUntilPaused()
        pending.cancel()
        gate.open()
        await pending.value
        XCTAssertFalse(pin.sessionDenied)
        XCTAssertFalse(pin.addressFailed)
        XCTAssertNil(pin.address)
        XCTAssertTrue(service.pickups.isEmpty)
        pin.invalidate()
        XCTAssertFalse(pin.busy)
    }

    @MainActor
    func testDestinationOnlyResolvesAddressAndConfirmsOnce() async throws {
        let pin = selection(pickup: false), service = PinService()
        pin.settle(at: a, language: "en")
        let old = try XCTUnwrap(pin.request)
        pin.settle(at: a, language: "ar")
        let current = try XCTUnwrap(pin.request)
        await pin.resolve(old, service: service, debounce: .zero)
        await pin.resolve(current, service: service, debounce: .zero)
        XCTAssertEqual(service.addresses.map { $0.1 }, ["ar"])
        XCTAssertTrue(service.pickups.isEmpty)
        XCTAssertTrue(pin.canConfirm)
        let address = try XCTUnwrap(pin.address)
        XCTAssertNil(pin.confirm(address, requestID: old.id, language: "ar") { _ in true })
        XCTAssertNil(pin.confirm(address, requestID: current.id, language: "en") { _ in true })
        XCTAssertNil(pin.confirm(address, requestID: current.id, language: "ar") { $0 == self.b })
        let forged = RidePlace(name: address.name, point: a)
        XCTAssertNil(pin.confirm(forged, requestID: current.id, language: "ar") { _ in true })
        XCTAssertEqual(pin.confirm(address, requestID: current.id, language: "ar") { $0 == self.a }, address)
        XCTAssertTrue(pin.committed)
        XCTAssertNil(pin.confirm(address, requestID: current.id, language: "ar") { _ in true })
        pin.settle(at: b, language: "ar")
        XCTAssertNil(pin.request)
    }

    @MainActor
    func testInvalidOrUncoveredCentersCannotReuseLastAddress() async throws {
        let pin = selection(), service = PinService()
        pin.settle(at: a, language: "ru")
        let work = try XCTUnwrap(pin.request)
        await pin.resolve(work, service: service, debounce: .zero)
        let address = try XCTUnwrap(pin.address)
        for point in [far, GeoPoint(latitude: .nan, longitude: 46), GeoPoint(latitude: 91, longitude: 46)] {
            pin.settle(at: point, language: "ru")
            XCTAssertTrue(pin.outside)
            XCTAssertNil(pin.request)
            XCTAssertNil(pin.address)
            XCTAssertNil(pin.confirm(address, requestID: work.id, language: "ru") { _ in true })
        }
        pin.settle(at: b, language: "ru")
        XCTAssertFalse(pin.outside)
    }

    @MainActor
    func testDeniedSessionCannotConfirmOrRetryEitherEndpoint() async throws {
        for denyReverse in [true, false] {
            let pin = selection(), service = PinService()
            if denyReverse { service.lookup = { _, _ in throw RideError.unauthorized } }
            else { service.suggestions = { throw RideError.unauthorized } }
            pin.settle(at: a, language: "ar")
            let work = try XCTUnwrap(pin.request)
            await pin.resolve(work, service: service, debounce: .zero)
            XCTAssertTrue(pin.sessionDenied)
            XCTAssertFalse(pin.busy)
            XCTAssertFalse(pin.canConfirm)
            XCTAssertTrue(pin.choices.isEmpty)
            XCTAssertEqual(service.pickups.count, denyReverse ? 0 : 1)
            pin.retry(work.id)
            XCTAssertEqual(pin.request, work)
            if let address = pin.address {
                XCTAssertNil(pin.confirm(address, requestID: work.id, language: "ar") { _ in true })
            }
        }
    }

    @MainActor
    func testRestrictedOrUnknownPolicyRejectsEvenInjectedCandidates() async throws {
        for policy in [PickupOptions.Policy.staging, .ambiguous, .unknown] {
            let pin = selection(), service = PinService()
            let road = candidate(b, policy: policy)
            service.suggestions = {
                PickupOptions(policy: policy, siteStatus: "not_requested", fallbackRequired: true,
                              truncated: false, candidates: [road])
            }
            pin.settle(at: a, language: "ar")
            let work = try XCTUnwrap(pin.request)
            await pin.resolve(work, service: service, debounce: .zero)
            XCTAssertTrue(pin.restricted)
            XCTAssertTrue(pin.choices.isEmpty)
            XCTAssertFalse(pin.canConfirm)
            XCTAssertNil(pin.confirm(road, requestID: work.id, language: "ar") { _ in true })
            XCTAssertNil(pin.confirm(try XCTUnwrap(pin.address), requestID: work.id, language: "ar") { _ in true })
        }
    }

    @MainActor
    func testMissingPolicyRetainsAddressAndRetriesOnlySuggestions() async throws {
        let pin = selection(), service = PinService()
        service.suggestions = { throw RideError.serviceUnavailable }
        pin.settle(at: a, language: "en")
        let work = try XCTUnwrap(pin.request)
        await pin.resolve(work, service: service, debounce: .zero)
        let address = try XCTUnwrap(pin.address)
        XCTAssertTrue(pin.optionsFailed)
        XCTAssertFalse(pin.addressFailed)
        XCTAssertFalse(pin.canConfirm)
        XCTAssertNil(pin.confirm(address, requestID: work.id, language: "en") { _ in true })
        pin.retry(UUID())
        XCTAssertEqual(pin.request, work)
        service.suggestions = {
            PickupOptions(policy: .general, siteStatus: "not_requested", fallbackRequired: true,
                          truncated: false, candidates: [])
        }
        pin.retry(work.id)
        let retry = try XCTUnwrap(pin.request)
        XCTAssertNotEqual(retry.id, work.id)
        XCTAssertTrue(retry.retry)
        XCTAssertFalse(pin.canConfirm)
        await pin.resolve(retry, service: service, debounce: .zero)
        XCTAssertEqual(pin.address, address)
        XCTAssertEqual(service.addresses.count, 1)
        XCTAssertEqual(service.pickups.count, 2)
        XCTAssertTrue(pin.canConfirm)
        XCTAssertNil(pin.confirm(address, requestID: work.id, language: "en") { _ in true })
        XCTAssertEqual(pin.confirm(address, requestID: retry.id, language: "en") { _ in true }, address)
    }

    @MainActor
    func testMismatchedAddressDoesNotEraseSuggestionsOrForceTheirRefetch() async throws {
        let pin = selection(), service = PinService()
        let road = candidate(b)
        service.lookup = { _, _ in road }
        service.suggestions = {
            PickupOptions(policy: .general, siteStatus: "linked_entrances", fallbackRequired: true,
                          truncated: false, candidates: [road])
        }
        pin.settle(at: a, language: "en")
        let work = try XCTUnwrap(pin.request)
        await pin.resolve(work, service: service, debounce: .zero)
        XCTAssertTrue(pin.addressFailed)
        XCTAssertFalse(pin.canConfirm)
        XCTAssertNil(pin.address)
        XCTAssertEqual(pin.choices, [road])
        pin.retry(work.id)
        service.lookup = { point, _ in RidePlace(name: "Address", point: point) }
        let retry = try XCTUnwrap(pin.request)
        await pin.resolve(retry, service: service, debounce: .zero)
        XCTAssertEqual(service.addresses.count, 2)
        XCTAssertEqual(service.pickups.count, 1)
        XCTAssertEqual(pin.address?.point, a)
        XCTAssertTrue(pin.canConfirm)
    }

    @MainActor
    func testOnlyConfirmedMatchingCandidatesCanBeSelectedAtOriginalPin() async throws {
        let pin = selection(), service = PinService()
        let good = candidate(b, policy: .airport)
        let invalid = [candidate(a), candidate(far, policy: .airport),
                       candidate(b, policy: .airport, requiresConfirmation: false), RidePlace(name: "Unknown", point: b)]
        service.suggestions = {
            PickupOptions(policy: .airport, siteStatus: "linked_entrances", fallbackRequired: true,
                          truncated: false, candidates: invalid + [good])
        }
        pin.settle(at: a, language: "ar")
        let work = try XCTUnwrap(pin.request)
        await pin.resolve(work, service: service, debounce: .zero)
        XCTAssertEqual(pin.choices, [good])
        XCTAssertEqual(pin.address?.point, a)
        XCTAssertFalse(pin.committed)
        for rejected in invalid {
            XCTAssertNil(pin.confirm(rejected, requestID: work.id, language: "ar") { _ in true })
        }
        XCTAssertNil(pin.confirm(good, requestID: work.id, language: "ar") { $0 == self.b })
        XCTAssertNil(pin.confirm(good, requestID: work.id, language: "ar") { _ in true })
        pin.togglePreview(good, requestID: work.id)
        let preview = try XCTUnwrap(pin.preview)
        XCTAssertFalse(pin.canConfirm)
        XCTAssertFalse(pin.canConfirmPreview)
        XCTAssertNil(pin.confirm(good, requestID: work.id, language: "ar", previewID: preview.id) { _ in true })
        await pin.checkPreview(preview, service: service)
        XCTAssertTrue(pin.canConfirmPreview)
        XCTAssertEqual(service.pickups.last?.0, b)
        XCTAssertNil(service.pickups.last?.1)
        XCTAssertNil(pin.confirm(good, requestID: work.id, language: "ar", previewID: preview.id) { $0 == self.b })
        let decision = try XCTUnwrap(pin.confirm(good, requestID: work.id, language: "ar", previewID: preview.id) { $0 == self.a })
        XCTAssertEqual(decision.id, good.id)
        XCTAssertEqual(decision.point, b)
        XCTAssertEqual(decision.pickupInfo?.selectedPolicy, PickupOptions.Policy.airport.rawValue)
        XCTAssertNil(pin.confirm(good, requestID: work.id, language: "ar") { _ in true })
    }

    @MainActor
    func testSourceIdentityRequiresDatasetAndSubmillimetreRoundTrip() async throws {
        var source = RidePlace(name: "Terminal", detail: "Gate 2", point: a)
        source.sourceID = "node:42"
        source.sourceGazetteer = "dataset-1"
        let point = GeoPoint(latitude: a.latitude.nextUp, longitude: a.longitude.nextDown)
        let pin = selection(source: source), service = PinService()
        pin.settle(at: point, language: "en")
        let work = try XCTUnwrap(pin.request)
        await pin.resolve(work, service: service, debounce: .zero)
        XCTAssertEqual(service.pickups.first?.1, source.sourceID)
        let address = try XCTUnwrap(pin.address)
        XCTAssertEqual(address.point, point)
        XCTAssertEqual(address.id, source.id)
        XCTAssertEqual(address.name, source.name)
        XCTAssertEqual(address.detail, source.detail)
        XCTAssertEqual(address.sourceGazetteer, source.sourceGazetteer)
        let moved = GeoPoint(latitude: a.latitude + 1e-7, longitude: a.longitude)
        XCTAssertFalse(moved.represents(a))
        for (id, dataset, center) in [("node:42", "dataset-2", a), ("node:42", "dataset-1", moved),
                                      (" ", "dataset-1", a), ("n\n42", "dataset-1", a),
                                      (String(repeating: "س", count: 81), "dataset-1", a)] {
            source.sourceID = id
            source.sourceGazetteer = dataset
            let other = selection(source: source)
            other.settle(at: center, language: "ru")
            let next = try XCTUnwrap(other.request)
            await other.resolve(next, service: service, debounce: .zero)
            XCTAssertNil(service.pickups.last?.1)
            XCTAssertNil(other.address?.sourceID)
            XCTAssertEqual(other.address?.name, "ru")
        }
    }

    @MainActor
    func testCandidateAcrossZoneBoundaryMustFollowItsOwnPolicy() async throws {
        let pin = selection(), service = PinService(), road = candidate(b)
        service.suggestions = {
            PickupOptions(policy: .general, siteStatus: "not_requested", fallbackRequired: false,
                          truncated: false, candidates: [road])
        }
        pin.settle(at: a, language: "ar")
        let work = try XCTUnwrap(pin.request)
        await pin.resolve(work, service: service, debounce: .zero)
        for zone in [PickupOptions.Policy.staging, .ambiguous, .unknown] {
            service.suggestions = {
                PickupOptions(policy: zone, siteStatus: "not_requested", fallbackRequired: true,
                              truncated: false, candidates: [])
            }
            pin.togglePreview(road, requestID: work.id)
            let preview = try XCTUnwrap(pin.preview)
            await pin.checkPreview(preview, service: service)
            XCTAssertEqual(pin.previewStatus, .checked(zone))
            XCTAssertFalse(pin.canConfirmPreview)
            XCTAssertFalse(pin.canConfirm)
            XCTAssertNil(pin.confirm(road, requestID: work.id, language: "ar", previewID: preview.id) { _ in true })
            pin.togglePreview(road, requestID: work.id)
            XCTAssertTrue(pin.canConfirm)
        }
    }

    @MainActor
    func testPreviewRetryAndLateResponsesCannotCommitPreviousSelection() async throws {
        let pin = selection(), service = PinService(), road = candidate(b), gate = PinGate()
        let options = PickupOptions(policy: .general, siteStatus: "not_requested", fallbackRequired: true,
                                    truncated: false, candidates: [road])
        service.suggestions = { options }
        pin.settle(at: a, language: "en")
        let work = try XCTUnwrap(pin.request)
        await pin.resolve(work, service: service, debounce: .zero)
        pin.togglePreview(road, requestID: work.id)
        let old = try XCTUnwrap(pin.preview)
        service.suggestions = { await gate.pause(); return options }
        let pending = Task { await pin.checkPreview(old, service: service) }
        await gate.waitUntilPaused()
        pin.togglePreview(road, requestID: work.id)
        pin.togglePreview(road, requestID: work.id)
        let current = try XCTUnwrap(pin.preview)
        service.suggestions = { throw RideError.serviceUnavailable }
        await pin.checkPreview(current, service: service)
        gate.open()
        await pending.value
        XCTAssertEqual(pin.previewStatus, .failed)
        XCTAssertFalse(pin.canConfirmPreview)
        pin.retryPreview(current.id)
        let retry = try XCTUnwrap(pin.preview)
        XCTAssertNotEqual(retry.id, current.id)
        service.suggestions = { options }
        await pin.checkPreview(retry, service: service)
        XCTAssertTrue(pin.canConfirmPreview)
        XCTAssertEqual(service.addresses.count, 1)
        XCTAssertNil(pin.confirm(road, requestID: work.id, language: "en", previewID: old.id) { _ in true })
        XCTAssertNil(pin.confirm(road, requestID: work.id, language: "en", previewID: current.id) { _ in true })
        pin.invalidate()
        XCTAssertNil(pin.preview)
        XCTAssertFalse(pin.canConfirmPreview)
    }

    @MainActor
    func testDeniedPreviewAlsoDisablesOriginalPoint() async throws {
        let pin = selection(), service = PinService(), road = candidate(b)
        service.suggestions = {
            PickupOptions(policy: .general, siteStatus: "not_requested", fallbackRequired: false,
                          truncated: false, candidates: [road])
        }
        pin.settle(at: a, language: "en")
        let work = try XCTUnwrap(pin.request)
        await pin.resolve(work, service: service, debounce: .zero)
        pin.togglePreview(road, requestID: work.id)
        let preview = try XCTUnwrap(pin.preview)
        service.suggestions = { throw RideError.unauthorized }
        await pin.checkPreview(preview, service: service)
        XCTAssertTrue(pin.sessionDenied)
        XCTAssertNil(pin.preview)
        XCTAssertFalse(pin.canConfirm)
        XCTAssertFalse(pin.canConfirmPreview)
        XCTAssertTrue(pin.choices.isEmpty)
    }

    @MainActor
    func testConfirmedPolicyAndReopenedEvidenceAreFromSelectedPoint() async throws {
        let pin = selection(), service = PinService(), road = candidate(b)
        service.suggestions = {
            PickupOptions(policy: .general, siteStatus: "not_requested", fallbackRequired: false,
                          truncated: false, candidates: [road])
        }
        pin.settle(at: a, language: "en")
        let work = try XCTUnwrap(pin.request)
        await pin.resolve(work, service: service, debounce: .zero)
        pin.togglePreview(road, requestID: work.id)
        let preview = try XCTUnwrap(pin.preview)
        let fresh = candidate(b, policy: .airport)
        service.suggestions = {
            PickupOptions(policy: .airport, siteStatus: "not_requested", fallbackRequired: false,
                          truncated: false, candidates: [fresh])
        }
        await pin.checkPreview(preview, service: service)
        let confirmed = try XCTUnwrap(pin.confirm(road, requestID: work.id, language: "en", previewID: preview.id) { _ in true })
        XCTAssertEqual(confirmed.pickupInfo?.policy_status, PickupOptions.Policy.general.rawValue)
        XCTAssertEqual(confirmed.pickupInfo?.selectedPolicy, PickupOptions.Policy.airport.rawValue)
        let stored = try JSONDecoder().decode(RidePlace.self, from: JSONEncoder().encode(confirmed))
        XCTAssertEqual(confirmed, stored)
        for hasCurrentEvidence in [true, false] {
            let next = selection(source: stored)
            next.settle(at: b, language: "ar")
            let request = try XCTUnwrap(next.request)
            service.suggestions = {
                PickupOptions(policy: .airport, siteStatus: "not_requested", fallbackRequired: true,
                              truncated: false, candidates: hasCurrentEvidence ? [fresh] : [])
            }
            await next.resolve(request, service: service, debounce: .zero)
            let place = try XCTUnwrap(next.address)
            let new = try XCTUnwrap(next.confirm(place, requestID: request.id, language: "ar") { _ in true })
            XCTAssertEqual(new.pickupInfo?.policy_status, hasCurrentEvidence ? PickupOptions.Policy.airport.rawValue : nil)
        }
    }
}
