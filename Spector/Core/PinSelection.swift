import Foundation
import Observation

/// Display-only context from the local atlas. There is intentionally no site ID,
/// vehicle point or operator policy here. Never encode it as a stop request.
struct TaxiEntranceHint: Equatable, Sendable {
    let point: GeoPoint
    let title: String
    let number: Int?

    func matches(_ pin: GeoPoint) -> Bool {
        point.represents(pin) && (number.map { $0 > 0 } ?? true)
            && !title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            && title.count <= 400 && title.rangeOfCharacter(from: .newlines) == nil
    }
}

/// SwiftUI can retain the picker state while its parent changes sessions,
/// endpoints or map releases. An old review must never cross that boundary.
struct TaxiPinScope: Equatable {
    let origin: URL
    let session: UUID
    let release: SpectorMapRelease
    let accessHash: String?
    let directed: Bool
    let pickup: Bool
    let selectingStop: Bool
    let start: GeoPoint
    let source: RidePlace?
    let hint: TaxiEntranceHint?

    init(_ connection: PassengerConnection, pickup: Bool, selectingStop: Bool, start: GeoPoint,
         source: RidePlace?, hint: TaxiEntranceHint?) {
        origin = connection.origin.url
        session = connection.sessionID
        release = connection.release
        accessHash = connection.accessHash
        directed = connection.maps06Enabled
        self.pickup = pickup
        self.selectingStop = selectingStop
        self.start = start
        self.source = source
        self.hint = hint
    }
}

/// Transient map annotations. Never copied to a draft, quote or journal.
/// Each part must agree in two independent responses for the same stop.
struct PassengerApproach: Equatable, Sendable {
    let bearing: Int?
    let walk: [GeoPoint]

    func repeated(_ other: PassengerApproach?) -> PassengerApproach? {
        guard let other else { return nil }
        let direction = bearing == other.bearing ? bearing : nil
        let points = walk == other.walk ? walk : []
        guard direction != nil || !points.isEmpty else { return nil }
        return Self(bearing: direction, walk: points)
    }
}

/// Keep operator restrictions even when the server deliberately returns no candidates.
struct PickupOptions: Sendable {
    enum Policy: String, Sendable {
        case general = "no_applicable_operator_zone"
        case airport = "sandbox_airport_zone_limited"
        case staging = "sandbox_staging_not_passenger_pickup"
        case ambiguous = "ambiguous_sandbox_airport_policy"
        case unknown

        var permitsSelection: Bool { self == .general || self == .airport }
    }
    let policy: Policy
    let siteStatus: String
    let fallbackRequired: Bool
    let truncated: Bool
    let candidates: [RidePlace]
    var approaches: [String: PassengerApproach] = [:]
}

/// A rejection before dispatch is safe to correct immediately. There is
/// no ambiguous booking to recover and no permission to move the pin.
enum PickupSubmissionFailure: Error, Equatable {
    case staging, restricted, unavailable, unauthorized

    var titleKey: String {
        switch self {
        case .staging: return "pin.staging"
        case .restricted: return "pin.zoneUnknown"
        case .unavailable: return "pin.pickupUnavailable"
        case .unauthorized: return "backend.pairingExpired"
        }
    }
}

@MainActor
protocol PassengerPinService {
    func reverse(_ point: GeoPoint, language: String) async throws -> RidePlace
    func pickupOptions(_ point: GeoPoint, siteID: String?) async throws -> PickupOptions
}

/// An immutable directed selection. The passenger pin and the point at which
/// the vehicle stops are not interchangeable. Only the request and selection
/// identifier may be submitted as Rust StopSelection. The server revalidates
/// both stops and derives the road geometry under the current policy.
struct DirectedStop: Codable, Hashable, Sendable {
    struct Request: Codable, Hashable, Sendable {
        let role: String
        let coordinate: PassengerPoint
        let site_id: String?
        let horizontal_accuracy_m: Double?
        let radius_m: Double
        let limit: Int

        init(role: String, coordinate: PassengerPoint, site_id: String?, horizontal_accuracy_m: Double?,
             radius_m: Double = 200, limit: Int = 12) {
            self.role = role
            self.coordinate = coordinate
            self.site_id = site_id
            self.horizontal_accuracy_m = horizontal_accuracy_m
            self.radius_m = radius_m
            self.limit = limit
        }
        var isValid: Bool {
            guard role == "pickup" || role == "dropoff", coordinate.point.isValid,
                  radius_m.isFinite, radius_m > 0, radius_m <= 500, (1...12).contains(limit),
                  horizontal_accuracy_m.map({ $0.isFinite && $0 >= 0 }) ?? true else { return false }
            if let site_id {
                return (1...160).contains(site_id.utf8.count)
                    && site_id.trimmingCharacters(in: .whitespacesAndNewlines) == site_id
                    && site_id.rangeOfCharacter(from: .controlCharacters) == nil
            }
            return true
        }
    }

    struct Wire: Codable, Hashable, Sendable {
        let request: Request
        let selection_id: String
    }

    let selection_id: String
    let request: Request
    let road: GeoPoint
    let graph_sha256: String
    let gazetteer_sha256: String
    let access_sha256: String?
    let geometric_side: String
    let driving_side: String
    let fallback_reasons: [String]

    var role: String { request.role }
    var requested: GeoPoint { request.coordinate.point }
    var siteID: String? { request.site_id }
    var horizontalAccuracy: Double? { request.horizontal_accuracy_m }
    var wire: Wire { .init(request: request, selection_id: selection_id) }
    var sideKey: String {
        switch geometric_side {
        case "left": return "pin.sideLeft"
        case "right": return "pin.sideRight"
        default: return "pin.sideUnknown"
        }
    }
    var warningKey: String? {
        if fallback_reasons.contains("opposite_side") { return "pin.wrongSide" }
        if fallback_reasons.contains("requested_site_unmatched") { return "pin.siteMismatch" }
        switch fallback_reasons.first {
        case "side_undetermined": return "pin.sideUnknown"
        case "access_path_unconfirmed": return "pin.pathUnknown"
        case "approach_unconfirmed", "ambiguous_approach_origin": return "pin.approachUnknown"
        case nil: return nil
        default: return "pin.reviewNeeded"
        }
    }
    /// A consistency bound on the response, never a path or a curb estimate.
    private var offset: Double {
        let dx = (road.longitude - requested.longitude) * cos((road.latitude + requested.latitude) * .pi / 360)
        return hypot(dx, road.latitude - requested.latitude) * 111_195
    }
    var confirmable: Bool {
        request.isValid && road.isValid && offset <= request.radius_m * 1.01 + 1
            && fallback_reasons.isEmpty && ["left", "right"].contains(driving_side)
            && geometric_side == driving_side && SpectorMapRelease.fingerprint(selection_id)
    }

    func matches(_ place: RidePlace, info: PickupInfo, query: Request, gazetteer: String,
                 graph: String?) -> Bool {
        guard request == query, query.isValid, road == place.point,
              gazetteer_sha256 == gazetteer, place.sourceGazetteer == gazetteer,
              graph == nil || graph == graph_sha256, place.sourceID == siteID,
              SpectorMapRelease.fingerprint(graph_sha256), SpectorMapRelease.fingerprint(gazetteer_sha256),
              access_sha256.map(SpectorMapRelease.fingerprint) ?? true,
              SpectorMapRelease.fingerprint(selection_id),
              abs(offset - info.passenger_offset_m) <= 1 + offset * 0.01,
              info.fallback_required == !fallback_reasons.isEmpty else { return false }
        // Blocked choices are useful explanations, never selectable alternatives.
        if info.fallback_required { return true }
        guard confirmable, info.hasMappedWalk else { return false }
        guard let siteID else { return info.site_status == "not_requested" }
        return info.site_status == "exact_point"
            || (info.site_status == "linked_entrance" && info.linked_site_ids.contains(siteID))
    }

    func validated(pickup: Bool, point: GeoPoint, release: SpectorMapRelease) throws {
        guard confirmable, request.isValid, role == (pickup ? "pickup" : "dropoff"),
              road.represents(point), release.contains(road), release.contains(requested),
              graph_sha256 == release.manifest.graph_sha256,
              gazetteer_sha256 == release.manifest.gazetteer_sha256,
              access_sha256.map(SpectorMapRelease.fingerprint) ?? true
        else { throw RideError.conflict }
    }
}

extension PickupInfo {
    var hasMappedWalk: Bool {
        ["mapped_taxi_stand", "nearby_mapped_entrance"].contains(evidence)
            && confidence == "mapped_evidence_with_path" && walking.status == "mapped_path"
            && (walking.distance_m ?? 0) > 0 && walking.distance_m?.isFinite == true
    }

    fileprivate var validSuggestion: Bool {
        requires_local_confirmation && selectedPolicy == nil
            && !stopping_permission_verified && !pedestrian_access_verified && !curb_side_verified
            && passenger_offset_m.isFinite && passenger_offset_m >= 0
            && [walking.distance_m, walking.passenger_gap_m, walking.road_gap_m]
                .compactMap { $0 }.allSatisfy { $0.isFinite && $0 >= 0 }
    }
}

extension RidePlace {
    /// A bookmark or a new selection starts at the original passenger pin.
    /// Never carry a former trip's curb, direction or policy into the next choice.
    var passengerPin: RidePlace {
        guard let stop = directedStop else { return self }
        var pin = RidePlace(id: id, name: name, point: stop.requested)
        pin.sourceID = stop.siteID
        pin.sourceGazetteer = stop.gazetteer_sha256
        pin.addressVerified = false
        return pin
    }
}

@MainActor
protocol DirectedPinService: PassengerPinService {
    func directedOptions(_ request: DirectedStop.Request) async throws -> PickupOptions
}

/// Owns one visible pin. No requests, draft edits or automatic snapping during a gesture.
/// All mutations, including publication after suspension, run on the main actor.
@Observable @MainActor
final class PinSelection {
    struct Request: Equatable, Sendable {
        let id = UUID()
        let point: GeoPoint
        let language: String
        let retry: Bool
        let accuracy: Double?
    }

    struct Preview: Equatable, Sendable {
        let id = UUID()
        let requestID: UUID
        let place: RidePlace
    }
    enum PreviewStatus: Equatable {
        case idle, checking, failed, checked(PickupOptions.Policy)
    }
    private(set) var preview: Preview?
    private(set) var previewStatus: PreviewStatus = .idle
    private var previewNeedsFallback = false
    private var repeatedApproach: PassengerApproach?
    var approach: PassengerApproach? {
        guard canConfirmPreview, directed else { return nil }
        return repeatedApproach
    }
    var canConfirmPreview: Bool {
        guard !busy, !committed, !sessionDenied, let preview, request?.id == preview.requestID,
              case let .checked(policy) = previewStatus else { return false }
        return policy.permitsSelection && choices.contains(preview.place)
            && (!directed || preview.place.directedStop?.confirmable == true)
    }

    private let pickup: Bool
    private let directed: Bool
    private let gazetteer: String
    private let graph: String?
    private let source: RidePlace?
    private let covers: (GeoPoint) -> Bool
    private(set) var request: Request?
    private(set) var address: RidePlace?
    private(set) var options: PickupOptions?
    private(set) var addressFailed = false
    private(set) var optionsFailed = false
    private(set) var sessionDenied = false
    private(set) var busy = false
    private(set) var outside = false
    private(set) var committed = false

    init(pickup: Bool, gazetteer: String, source: RidePlace?, directed: Bool = false, graph: String? = nil,
         covers: @escaping (GeoPoint) -> Bool) {
        self.pickup = pickup
        self.directed = directed
        self.gazetteer = gazetteer
        self.graph = graph
        self.source = source
        self.covers = covers
    }

    var restricted: Bool { options?.policy.permitsSelection == false }
    var choices: [RidePlace] {
        guard pickup || directed, !restricted, !sessionDenied, !committed else { return [] }
        return options?.candidates ?? []
    }
    var canConfirm: Bool {
        guard !directed, preview == nil, !busy, !committed, !sessionDenied, let request, address?.point == request.point else { return false }
        return !pickup || options?.policy.permitsSelection == true
    }

    /// The taxi picker shows one exact, checked choice before committing it.
    /// A saved address uses the existing one-step pin flow instead.
    struct Review: Equatable {
        let id: UUID
        let requestID: UUID
        let previewID: UUID?
        let place: RidePlace
    }
    private var manualReviewID: UUID?
    var reviewingPin: Bool { manualReviewID != nil && request != nil }
    var review: Review? {
        guard let request else { return nil }
        if canConfirmPreview, let preview {
            return Review(id: preview.id, requestID: request.id, previewID: preview.id, place: preview.place)
        }
        guard let manualReviewID, canConfirm, let address else { return nil }
        return Review(id: manualReviewID, requestID: request.id, previewID: nil, place: address)
    }

    var reviewNoticeKey: String {
        if directed { return "pin.checkCurb" }
        if !pickup { return "pin.manualDropoff" }
        guard let info = preview?.place.pickupInfo else { return "pin.manualPickup" }
        return previewNeedsFallback || info.fallback_required || !info.hasMappedWalk
            ? "pin.approximateCurb" : "pin.noSide"
    }

    func reviewPin(_ id: UUID) {
        guard canConfirm, !reviewingPin, let work = request, work.id == id else { return }
        if pickup {
            // Query the original coordinate again even if the user spent a
            // long time comparing alternatives. Do not silently snap it.
            options = nil
            request = Request(point: work.point, language: work.language, retry: true, accuracy: work.accuracy)
            busy = true
        }
        manualReviewID = UUID()
    }

    func cancelReview() {
        manualReviewID = nil
        resetPreview()
    }

    func confirmReview(_ viewed: Review, language: String, isSettled: (GeoPoint) -> Bool) -> RidePlace? {
        guard review == viewed else { return nil }
        return confirm(viewed.place, requestID: viewed.requestID, language: language,
                       previewID: viewed.previewID, isSettled: isSettled)
    }

    private func resetPreview() {
        preview = nil
        repeatedApproach = nil
        previewNeedsFallback = false
        previewStatus = .idle
    }

    func invalidate() {
        cancelReview()
        request = nil
        address = nil
        options = nil
        addressFailed = false
        optionsFailed = false
        sessionDenied = false
        busy = false
        outside = false
    }

    func settle(at point: GeoPoint, language: String, accuracy: Double? = nil) {
        guard !committed else { return }
        if request?.point == point && request?.language == language && request?.accuracy == accuracy { return }
        invalidate()
        guard point.isValid, covers(point), accuracy.map({ $0.isFinite && $0 >= 0 }) ?? true
        else { outside = true; return }
        request = Request(point: point, language: language, retry: false, accuracy: accuracy)
        busy = true
    }

    func retry(_ id: UUID) {
        guard !committed, !busy, !sessionDenied, let old = request, old.id == id,
              addressFailed || optionsFailed else { return }
        cancelReview()
        request = Request(point: old.point, language: old.language, retry: true, accuracy: old.accuracy)
        addressFailed = false
        optionsFailed = false
        busy = true
    }

    private func current(_ work: Request) -> Bool {
        !Task.isCancelled && !committed && busy && request == work
    }

    private func sourceFor(_ point: GeoPoint) -> RidePlace? {
        guard let source, (directed ? source.directedStop?.requested ?? source.point : source.point).represents(point),
              source.sourceGazetteer == gazetteer,
              let id = source.sourceID, (1...160).contains(id.utf8.count),
              id.rangeOfCharacter(from: .controlCharacters) == nil, id.trimmingCharacters(in: .whitespaces) == id
        else { return nil }
        return source
    }

    /// The geocoder and pickup engine share the same server permit pool.
    /// Publish the first answer immediately, then release the lane before the next call.
    func resolve(_ work: Request, service: any PassengerPinService,
                 debounce: Duration = .milliseconds(320)) async {
        guard current(work) else { return }
        if !work.retry {
            do { try await Task.sleep(for: debounce) } catch { return }
            guard current(work) else { return }
        }
        let origin = sourceFor(work.point)
        if address == nil {
            do {
                let place = try await service.reverse(work.point, language: work.language)
                guard current(work) else { return }
                guard place.point == work.point, place.directedStop == nil, place.pickupInfo == nil
                else { throw RideError.conflict }
                // A nearby label must not replace the identity of a selected search hit.
                if let origin {
                    var kept = RidePlace(id: origin.id, name: origin.name, detail: origin.detail, point: work.point)
                    kept.sourceID = origin.sourceID
                    kept.sourceGazetteer = origin.sourceGazetteer
                    kept.addressVerified = origin.addressVerified
                    address = kept
                } else {
                    address = place
                }
            } catch {
                guard current(work) else { return }
                if case RideError.unauthorized = error { sessionDenied = true; busy = false; return }
                addressFailed = true
            }
        }
        if (pickup || directed) && options == nil {
            do {
                let result: PickupOptions
                let query = DirectedStop.Request(role: pickup ? "pickup" : "dropoff", coordinate: .init(work.point),
                                                 site_id: origin?.sourceID, horizontal_accuracy_m: work.accuracy)
                if directed {
                    guard let endpoints = service as? any DirectedPinService else { throw RideError.serviceUnavailable }
                    result = try await endpoints.directedOptions(query)
                } else {
                    result = try await service.pickupOptions(work.point, siteID: origin?.sourceID)
                }
                guard current(work) else { return }
                var seen = Set<String>()
                var allowed: [RidePlace] = []
                for candidate in result.candidates where result.policy.permitsSelection {
                    guard candidate.point.isValid, covers(candidate.point), let info = candidate.pickupInfo,
                          info.validSuggestion, info.policy_status == result.policy.rawValue else { continue }
                    if directed {
                        guard let stop = candidate.directedStop, result.candidates.count <= query.limit,
                              stop.matches(candidate, info: info, query: query, gazetteer: gazetteer, graph: graph),
                              seen.insert(stop.selection_id).inserted else { throw RideError.conflict }
                    } else if candidate.directedStop != nil { continue }
                    allowed.append(candidate)
                }
                options = PickupOptions(policy: result.policy, siteStatus: result.siteStatus,
                                        fallbackRequired: result.fallbackRequired, truncated: result.truncated,
                                        candidates: result.policy.permitsSelection ? allowed : [],
                                        approaches: result.approaches.filter { seen.contains($0.key) })
            } catch {
                guard current(work) else { return }
                if case RideError.unauthorized = error { sessionDenied = true }
                else { optionsFailed = true }
            }
        }
        if current(work) { busy = false }
    }

    /// A road suggestion may cross a policy boundary even when the pin is outside
    /// all airport zones. Recheck only the tapped coordinate, without a site filter.
    func togglePreview(_ place: RidePlace, requestID: UUID) {
        guard !busy, !reviewingPin, request?.id == requestID, choices.contains(place),
              !directed || place.directedStop?.confirmable == true else { return }
        if preview?.place == place { resetPreview(); return }
        repeatedApproach = nil
        preview = Preview(requestID: requestID, place: place)
        previewStatus = .checking
    }

    func retryPreview(_ id: UUID) {
        guard let old = preview, old.id == id, previewStatus == .failed, !sessionDenied else { return }
        preview = Preview(requestID: old.requestID, place: old.place)
        previewStatus = .checking
    }

    func checkPreview(_ item: Preview, service: any PassengerPinService) async {
        guard !Task.isCancelled, preview == item, previewStatus == .checking else { return }
        do {
            let result: PickupOptions
            if directed {
                guard let endpoints = service as? any DirectedPinService,
                      let stop = item.place.directedStop, stop.confirmable else { throw RideError.conflict }
                result = try await endpoints.directedOptions(stop.request)
                if result.policy.permitsSelection {
                    let sameID = result.candidates.filter { $0.directedStop?.selection_id == stop.selection_id }
                    guard result.policy == options?.policy, sameID.count == 1,
                          let fresh = sameID.first, fresh.directedStop == stop,
                          let info = fresh.pickupInfo, info == item.place.pickupInfo,
                          stop.matches(fresh, info: info, query: stop.request, gazetteer: gazetteer, graph: graph)
                    else { throw RideError.conflict }
                }
            } else {
                result = try await service.pickupOptions(item.place.point, siteID: nil)
            }
            guard !Task.isCancelled, preview == item, previewStatus == .checking else { return }
            if directed, let id = item.place.directedStop?.selection_id, result.policy.permitsSelection {
                repeatedApproach = options?.approaches[id]?.repeated(result.approaches[id])
            }
            previewNeedsFallback = result.fallbackRequired
            previewStatus = .checked(result.policy)
        } catch {
            guard !Task.isCancelled, preview == item, previewStatus == .checking else { return }
            if case RideError.unauthorized = error { sessionDenied = true; resetPreview() }
            else { previewStatus = .failed }
        }
    }

    /// A confirmation belongs to the exact generation the user saw. Recheck the
    /// actual renderer center at tap time, not just the last async camera callback.
    func confirm(_ place: RidePlace, requestID: UUID, language: String,
                 previewID: UUID? = nil, isSettled: (GeoPoint) -> Bool) -> RidePlace? {
        guard !committed, !busy, !sessionDenied, let request,
              request.id == requestID, request.language == language,
              isSettled(request.point), covers(request.point), covers(place.point),
              previewID == preview?.id,
              (canConfirm && place == address) || (canConfirmPreview && place == preview?.place) else { return nil }
        var confirmed = place
        if case let .checked(policy) = previewStatus {
            confirmed.pickupInfo?.selectedPolicy = policy.rawValue
            confirmed.sourceGazetteer = gazetteer
        } else if pickup, let source, source.pickupInfo != nil, source.sourceGazetteer == gazetteer,
                  source.point.represents(place.point),
                  let fresh = choices.first(where: { $0.point.represents(place.point) }) {
            // Reopening a road point must never reuse evidence from the previous query.
            confirmed.pickupInfo = fresh.pickupInfo
            confirmed.pickupInfo?.selectedPolicy = options?.policy.rawValue
            confirmed.sourceGazetteer = gazetteer
        }
        committed = true
        invalidate()
        return confirmed
    }
}
