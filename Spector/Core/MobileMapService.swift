import Foundation

/// The server's search coverage and ambiguity apply to the answer as a whole.
/// Keep separate OSM objects at the same coordinate (e.g. a terminal and entrance).
struct PassengerSearchResult: Sendable {
    enum Status: String, Decodable, Sendable {
        case ok
        case officialShortAddressUnavailable = "official_short_address_unavailable"
    }

    struct Metadata: Decodable, Sendable {
        let status: Status
        let ambiguous: Bool
        let shortlist_truncated: Bool
    }

    let places: [RidePlace]
    let metadata: Metadata?

    var noticeKeys: [String] {
        guard let metadata else { return [] } // Local demo has no Spector geocoder evidence.
        if metadata.status == .officialShortAddressUnavailable { return ["address.shortAddressUnavailable"] }
        var result: [String] = []
        if metadata.ambiguous { result.append("address.ambiguousMatches") }
        if metadata.shortlist_truncated { result.append("address.incompleteMatches") }
        return result
    }
}

@MainActor
protocol PassengerMapService: PassengerPinService {
    func search(_ query: String, nearby point: GeoPoint, language: String, airport: Bool) async throws -> PassengerSearchResult
    func route(for draft: TripDraft) async throws -> RouteSummary
}

@MainActor
final class MobileMapService: PassengerMapService {
    private struct SearchBody: Encodable {
        let query: String; let language: String; let near: PassengerPoint; let category: String?
    }
    struct SearchResult: Decodable {
        struct Hit: Decodable {
            struct Address: Decodable { let building_number: String?; let full: String?; let street: String?; let district: String?; let city: String? }
            let id: String; let address_verified: Bool; let distance_m: Double?
            let label: String; let coordinate: PassengerPoint; let address: Address?
        }
        let graph_sha256, gazetteer_sha256: String; let hits: [Hit]
        let metadata: PassengerSearchResult.Metadata
        private enum CodingKeys: String, CodingKey { case graph_sha256, gazetteer_sha256, hits }
        init(from decoder: Decoder) throws {
            let fields = try decoder.container(keyedBy: CodingKeys.self)
            graph_sha256 = try fields.decode(String.self, forKey: .graph_sha256)
            gazetteer_sha256 = try fields.decode(String.self, forKey: .gazetteer_sha256)
            hits = try fields.decode([Hit].self, forKey: .hits)
            metadata = try PassengerSearchResult.Metadata(from: decoder)
        }
    }
    private struct RouteResult: Decodable {
        let plan_id: String?
        let estimate_basis: String?
        let geometry: [PassengerPoint]; let distance_m: Double; let driving_seconds: Double; let graph_sha256: String
    }
    private struct ReverseBody: Encodable { let coordinate: PassengerPoint; let language: String }
    private struct ReverseResult: Decodable { let nearby_distance_m: Double?; let coordinate: PassengerPoint; let label: String?; let graph_sha256: String; let address_verified: Bool }
    private struct PickupResult: Decodable {
        struct Candidate: Decodable {
            let evidence: String; let coordinate: PassengerPoint; let passenger_offset_m: Double
            let confidence: String
            let entry_kind: String?
            let linked_site_ids: [String]
            let walking: PickupInfo.Walking
            let requires_local_confirmation: Bool
        }
        let gazetteer_sha256, site_status, policy_status: String
        let candidate_search_truncated: Bool
        let stopping_permission_verified, pedestrian_access_verified, curb_side_verified, fallback_required: Bool
        let graph_sha256: String; let candidates: [Candidate]
    }
    private let connection: PassengerConnection
    private let http: PassengerHTTP
    init(connection: PassengerConnection) {
        self.connection = connection
        http = PassengerHTTP(origin: connection.origin, code: connection.code, expires: connection.expires)
    }
    private func graph(_ sha: String) throws {
        guard sha == connection.release.manifest.graph_sha256 else { throw RideError.serviceUnavailable }
    }
    func search(_ query: String, nearby point: GeoPoint, language: String, airport: Bool) async throws -> PassengerSearchResult {
        guard point.isValid, !query.isEmpty, query.count <= 160, query.utf8.count <= 256,
              query.rangeOfCharacter(from: .controlCharacters) == nil else { throw RideError.invalidRoute }
        let result: SearchResult = try await http.post("/v1/mobile/search", SearchBody(query: query,
            language: connection.release.language(language), near: .init(point), category: airport ? "airport" : nil))
        return try Self.checkedSearch(result, release: connection.release)
    }

    static func checkedSearch(_ result: SearchResult, release: SpectorMapRelease) throws -> PassengerSearchResult {
        guard result.graph_sha256 == release.manifest.graph_sha256 else { throw RideError.serviceUnavailable }
        guard result.gazetteer_sha256 == release.manifest.gazetteer_sha256 else { throw RideError.conflict }
        if result.metadata.status == .officialShortAddressUnavailable {
            guard result.hits.isEmpty else { throw RideError.conflict }
            return PassengerSearchResult(places: [], metadata: result.metadata)
        }
        var seen = Set<String>()
        let places = Array(result.hits.prefix(100).compactMap { item -> RidePlace? in
            let point = item.coordinate.point
            let label = item.label.trimmingCharacters(in: .whitespacesAndNewlines)
            guard release.contains(point), !label.isEmpty, label.count <= 512,
                  item.distance_m.map({ $0.isFinite && $0 >= 0 }) ?? true,
                  !item.id.isEmpty, item.id.utf8.count <= 160, item.id.rangeOfCharacter(from: .controlCharacters) == nil,
                  seen.insert(item.id).inserted else { return nil }
            let address = item.address
            let detail = address?.full ?? [address?.building_number, address?.street, address?.district, address?.city].compactMap { $0 }.joined(separator: ", ")
            var place = RidePlace(name: label, detail: String(detail.prefix(1024)), point: point)
            place.sourceID = item.id
            place.sourceGazetteer = result.gazetteer_sha256
            place.addressVerified = item.address_verified
            place.nearbyDistance = item.distance_m
            return place
        }.prefix(30))
        return PassengerSearchResult(places: places, metadata: result.metadata)
    }
    func route(for draft: TripDraft) async throws -> RouteSummary {
        let payload = try PassengerJourney(draft, release: connection.release, directed: connection.maps06Enabled)
        let result: RouteResult = try await http.post("/v1/mobile/route", payload)
        try graph(result.graph_sha256)
        let points = result.geometry.map(\.point)
        guard connection.maps06Enabled == (result.plan_id != nil) else { throw RideError.conflict }
        if let plan = result.plan_id {
            guard SpectorMapRelease.fingerprint(plan), points.allSatisfy(connection.release.contains),
                  points.first?.represents(payload.pickup.point) == true,
                  points.last?.represents(payload.dropoff.point) == true else { throw RideError.invalidRoute }
        }
        if result.estimate_basis == "no_road_travel" || (result.distance_m == 0 && result.driving_seconds == 0) {
            throw RideError.noRoadTravel
        }
        guard (2...50_000).contains(points.count), points.allSatisfy(\.isValid),
              result.distance_m.isFinite, result.distance_m > 0,
              result.driving_seconds.isFinite, result.driving_seconds > 0, result.driving_seconds <= 604800 else {
            throw RideError.invalidRoute
        }
        return .init(coordinates: points, distanceMeters: result.distance_m, durationSeconds: result.driving_seconds, estimateBasis: result.estimate_basis, planID: result.plan_id)
    }
    func reverse(_ point: GeoPoint, language: String) async throws -> RidePlace {
        guard connection.release.contains(point) else { throw RideError.invalidRoute }
        let value: ReverseResult = try await http.post("/v1/mobile/reverse",
            ReverseBody(coordinate: .init(point), language: connection.release.language(language)))
        try graph(value.graph_sha256)
        guard value.coordinate.point.represents(point),
              value.nearby_distance_m.map({ $0.isFinite && $0 >= 0 }) ?? true else { throw RideError.conflict }
        let coords = String(format: "%.5f, %.5f", point.latitude, point.longitude)
        let label = value.label?.trimmingCharacters(in: .whitespacesAndNewlines)
        let resolved = label.flatMap { $0.isEmpty || $0.count > 512 ? nil : $0 }
        var place = RidePlace(name: resolved ?? coords, detail: resolved == nil ? "" : coords, point: point)
        place.addressVerified = value.address_verified
        place.nearbyDistance = value.nearby_distance_m
        return place
    }
    func pickupOptions(_ point: GeoPoint, siteID: String?) async throws -> PickupOptions {
        guard connection.release.contains(point) else { throw RideError.invalidRoute }
        let value: PickupResult = try await http.post("/v1/mobile/pickup", PassengerPickupQuery(coordinate: .init(point), site_id: siteID))
        try graph(value.graph_sha256)
        guard value.gazetteer_sha256 == connection.release.manifest.gazetteer_sha256 else { throw RideError.conflict }
        // No automatic snapping or stopping-permission assertions.
        var seen = Set<GeoPoint>()
        let places = value.candidates.prefix(100).filter {
            $0.requires_local_confirmation && $0.passenger_offset_m.isFinite && $0.passenger_offset_m >= 0
                && connection.release.contains($0.coordinate.point) && seen.insert($0.coordinate.point).inserted
        }.prefix(12).map {
            let coords = String(format: "%.5f, %.5f", $0.coordinate.lat, $0.coordinate.lon)
            var place = RidePlace(name: coords, point: $0.coordinate.point)
            place.pickupInfo = PickupInfo(evidence: $0.evidence, confidence: $0.confidence,
                entry_kind: $0.entry_kind, linked_site_ids: $0.linked_site_ids,
                passenger_offset_m: $0.passenger_offset_m, walking: $0.walking,
                requires_local_confirmation: $0.requires_local_confirmation,
                fallback_required: value.fallback_required, site_status: value.site_status, policy_status: value.policy_status,
                stopping_permission_verified: value.stopping_permission_verified,
                pedestrian_access_verified: value.pedestrian_access_verified, curb_side_verified: value.curb_side_verified)
            return place
        }
        return PickupOptions(policy: .init(rawValue: value.policy_status) ?? .unknown,
                             siteStatus: value.site_status, fallbackRequired: value.fallback_required,
                             truncated: value.candidate_search_truncated, candidates: places)
    }
}

/// Directed Endpoint v1 after operator filtering. A raw engine response is
/// deliberately insufficient: a mobile response also needs the zone decision.
struct DirectedEndpointResponse: Decodable {
    private struct Candidate: Decodable {
        struct Road: Decodable { let coordinate: PassengerPoint }
        let road: Road
        let selection_id, geometric_side, site_match, evidence, confidence: String
        let source_place_id, entry_kind: String?
        let linked_site_ids, fallback_reasons: [String]
        let walking: PickupInfo.Walking
        let passenger_offset_m: Double
        let requires_local_confirmation: Bool

        func matchesSite(_ site: String?) -> Bool {
            guard let site else { return site_match == "not_requested" }
            switch site_match {
            case "exact_point": return site == source_place_id
            case "linked_entrance": return linked_site_ids.contains(site)
            default: return false
            }
        }
    }

    private let endpoint_version, policy_status, role, graph_sha256, gazetteer_sha256, driving_side: String
    private let requested_coordinate: PassengerPoint
    private let requested_site_id, access_sha256: String?
    private let horizontal_accuracy_m: Double?
    private let approach_origin_ambiguous, fallback_required, candidate_search_truncated: Bool
    private let stopping_permission_verified, pedestrian_access_verified, curb_side_verified: Bool
    private let fallback_reasons: [String]
    private let candidates: [Candidate]

    func options(for request: DirectedStop.Request, release: SpectorMapRelease) throws -> PickupOptions {
        guard request.isValid, endpoint_version == "directed-endpoint-v1", role == request.role,
              requested_coordinate.point.represents(request.coordinate.point), release.contains(request.coordinate.point),
              requested_site_id == request.site_id, horizontal_accuracy_m == request.horizontal_accuracy_m,
              graph_sha256 == release.manifest.graph_sha256, gazetteer_sha256 == release.manifest.gazetteer_sha256,
              access_sha256.map(SpectorMapRelease.fingerprint) ?? true,
              ["right", "left"].contains(driving_side), candidates.count <= request.limit,
              !stopping_permission_verified, !pedestrian_access_verified, !curb_side_verified,
              fallback_required == !fallback_reasons.isEmpty,
              fallback_reasons == (candidates.first?.fallback_reasons ?? ["no_candidates"])
        else { throw RideError.conflict }

        let policy = PickupOptions.Policy(rawValue: policy_status) ?? .unknown
        var seen = Set<String>()
        var places: [RidePlace] = []
        // Two directions on the very same road can have identical coordinates.
        // Keep both and decide eligibility from each candidate's own evidence.
        for item in candidates where policy.permitsSelection {
            let road = item.road.coordinate.point
            guard release.contains(road), item.requires_local_confirmation,
                  item.passenger_offset_m.isFinite, item.passenger_offset_m >= 0,
                  SpectorMapRelease.fingerprint(item.selection_id), seen.insert(item.selection_id).inserted,
                  ["left", "right", "undetermined"].contains(item.geometric_side),
                  [item.walking.distance_m, item.walking.passenger_gap_m, item.walking.road_gap_m]
                    .compactMap({ $0 }).allSatisfy({ $0.isFinite && $0 >= 0 })
            else { throw RideError.conflict }
            let stop = DirectedStop(selection_id: item.selection_id, request: request, road: road,
                graph_sha256: graph_sha256, gazetteer_sha256: gazetteer_sha256, access_sha256: access_sha256,
                geometric_side: item.geometric_side, driving_side: driving_side, fallback_reasons: item.fallback_reasons)
            if item.fallback_reasons.isEmpty {
                guard stop.confirmable, !approach_origin_ambiguous, item.matchesSite(request.site_id),
                      ["mapped_taxi_stand", "nearby_mapped_entrance"].contains(item.evidence),
                      item.confidence == "mapped_evidence_with_path", item.walking.status == "mapped_path",
                      (item.walking.distance_m ?? 0) > 0 else { throw RideError.conflict }
            }
            let coords = String(format: "%.5f, %.5f", road.latitude, road.longitude)
            var place = RidePlace(name: coords, point: road)
            place.sourceID = request.site_id
            place.sourceGazetteer = gazetteer_sha256
            place.addressVerified = false
            place.directedStop = stop
            place.pickupInfo = PickupInfo(evidence: item.evidence, confidence: item.confidence,
                entry_kind: item.entry_kind, linked_site_ids: item.linked_site_ids,
                passenger_offset_m: item.passenger_offset_m, walking: item.walking,
                requires_local_confirmation: item.requires_local_confirmation,
                fallback_required: !item.fallback_reasons.isEmpty, site_status: item.site_match,
                policy_status: policy_status, stopping_permission_verified: stopping_permission_verified,
                pedestrian_access_verified: pedestrian_access_verified, curb_side_verified: curb_side_verified)
            places.append(place)
        }
        let site = candidates.first?.site_match ?? (requested_site_id == nil ? "not_requested" : "unmatched")
        return PickupOptions(policy: policy, siteStatus: site, fallbackRequired: fallback_required,
                             truncated: candidate_search_truncated, candidates: places)
    }
}

extension MobileMapService: DirectedPinService {
    func directedOptions(_ request: DirectedStop.Request) async throws -> PickupOptions {
        guard connection.maps06Enabled, request.isValid, connection.release.contains(request.coordinate.point)
        else { throw RideError.invalidRoute }
        let result: DirectedEndpointResponse = try await http.post("/v1/mobile/endpoints", request)
        return try result.options(for: request, release: connection.release)
    }
}
