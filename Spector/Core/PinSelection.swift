import Foundation
import Observation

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
        switch fallback_reasons.first {
        case "opposite_side": return "pin.wrongSide"
        case "side_undetermined": return "pin.sideUnknown"
        case "requested_site_unmatched": return "pin.siteMismatch"
        case "access_path_unconfirmed": return "pin.pathUnknown"
        case "approach_unconfirmed", "ambiguous_approach_origin": return "pin.approachUnknown"
        case nil: return nil
        default: return "pin.reviewNeeded"
        }
    }
    var confirmable: Bool {
        fallback_reasons.isEmpty && ["left", "right"].contains(driving_side)
            && geometric_side == driving_side && SpectorMapRelease.fingerprint(selection_id)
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
    var canConfirmPreview: Bool {
        guard !busy, !committed, !sessionDenied, let preview, request?.id == preview.requestID,
              case let .checked(policy) = previewStatus else { return false }
        return policy.permitsSelection && choices.contains(preview.place)
            && (!directed || preview.place.directedStop?.confirmable == true)
    }

    private let pickup: Bool
    private let directed: Bool
    private let gazetteer: String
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

    init(pickup: Bool, gazetteer: String, source: RidePlace?, directed: Bool = false, covers: @escaping (GeoPoint) -> Bool) {
        self.pickup = pickup
        self.directed = directed
        self.gazetteer = gazetteer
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

    private func resetPreview() {
        preview = nil
        previewStatus = .idle
    }

    func invalidate() {
        resetPreview()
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
        guard point.isValid, covers(point) else { outside = true; return }
        request = Request(point: point, language: language, retry: false, accuracy: accuracy)
        busy = true
    }

    func retry(_ id: UUID) {
        guard !committed, !busy, !sessionDenied, let old = request, old.id == id,
              addressFailed || optionsFailed else { return }
        resetPreview()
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
              id.rangeOfCharacter(from: .controlCharacters) == nil, !id.trimmingCharacters(in: .whitespaces).isEmpty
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
                guard place.point == work.point else { throw RideError.conflict }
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
                let allowed = result.candidates.filter {
                    $0.point.isValid && covers($0.point) && $0.pickupInfo?.requires_local_confirmation == true
                        && $0.pickupInfo?.policy_status == result.policy.rawValue
                        && (!directed || ($0.directedStop?.request == query && $0.directedStop?.road == $0.point))
                }
                options = PickupOptions(policy: result.policy, siteStatus: result.siteStatus,
                                        fallbackRequired: result.fallbackRequired, truncated: result.truncated,
                                        candidates: result.policy.permitsSelection ? allowed : [])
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
        guard !busy, request?.id == requestID, choices.contains(place),
              !directed || place.directedStop?.confirmable == true else { return }
        if preview?.place == place { resetPreview(); return }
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
                    guard result.policy == options?.policy,
                          result.candidates.contains(where: {
                              $0.directedStop == stop && $0.point == stop.road && $0.pickupInfo == item.place.pickupInfo
                          }) else { throw RideError.conflict }
                }
            } else {
                result = try await service.pickupOptions(item.place.point, siteID: nil)
            }
            guard !Task.isCancelled, preview == item, previewStatus == .checking else { return }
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
              isSettled(request.point), covers(place.point),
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
