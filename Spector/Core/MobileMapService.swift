import Foundation

/// The passenger geocoder treats every supplied address component as a required
/// exact match. Keep this separate from free text, including the Saudi short-code path.
struct PassengerAddressFields: Encodable, Equatable, Sendable {
    var city = ""
    var district = ""
    var street = ""
    var buildingNumber = ""

    private enum CodingKeys: String, CodingKey {
        case city, district, street, buildingNumber = "building_number"
    }

    var trimmed: Self {
        func clean(_ value: String) -> String { value.trimmingCharacters(in: .whitespacesAndNewlines) }
        return Self(city: clean(city), district: clean(district),
                    street: clean(street), buildingNumber: clean(buildingNumber))
    }

    var parts: [String] { [city, district, street, buildingNumber].filter { !$0.isEmpty } }

    func encode(to encoder: Encoder) throws {
        var fields = encoder.container(keyedBy: CodingKeys.self)
        if !city.isEmpty { try fields.encode(city, forKey: .city) }
        if !district.isEmpty { try fields.encode(district, forKey: .district) }
        if !street.isEmpty { try fields.encode(street, forKey: .street) }
        if !buildingNumber.isEmpty { try fields.encode(buildingNumber, forKey: .buildingNumber) }
    }

    // Mirror the geocoder's search key only for comparisons. Never replace the
    // passenger's text, displayed name or OSM identity with a normalized value.
    static func key(_ value: String) -> String {
        var result = ""
        var separate = false
        for scalar in value.decomposedStringWithCompatibilityMapping.lowercased().unicodeScalars {
            switch scalar.properties.generalCategory {
            case .nonspacingMark, .spacingMark, .enclosingMark: continue
            default: break
            }
            let part: Unicode.Scalar
            switch scalar.value {
            case 0x0640, 0x200C...0x200F, 0x061C: continue
            case 0x0671: part = "ا"
            case 0x0649, 0x06CC: part = "ي"
            case 0x0629: part = "ه"
            case 0x06A9: part = "ك"
            case 0x0660...0x0669, 0x06F0...0x06F9: part = Unicode.Scalar(UInt8(48 + (scalar.value & 15)))
            case 0x02BB, 0x02BC: separate = true; continue
            default:
                guard CharacterSet.alphanumerics.contains(scalar) else { separate = true; continue }
                part = scalar
            }
            if separate && !result.isEmpty { result.append(" ") }
            separate = false
            result.unicodeScalars.append(part)
        }
        return result
    }

    func validationError(country: String?) -> String? {
        guard self == trimmed, !parts.isEmpty, parts.allSatisfy({
            $0.utf8.count <= 256 && $0.rangeOfCharacter(from: .controlCharacters) == nil && !Self.key($0).isEmpty
        }) else { return "address.fieldInvalid" }
        if !buildingNumber.isEmpty {
            let number = Self.key(buildingNumber)
            let suffix = country == "UZ"
            let grammar = suffix ? #"^[0-9]+[a-zа-яғқҳ]?$"# : #"^[0-9]+$"#
            guard buildingNumber.allSatisfy({ $0.isLetter || $0.isNumber }), number.count <= 16,
                  number.range(of: grammar, options: .regularExpression) != nil else {
                return suffix ? "address.fieldInvalid" : "address.houseDigits"
            }
        }
        return nil
    }
}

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
    // Per-hit presentation belongs to this response. Don't persist localized
    // search badges in booking records or reuse the search bias as a pin offset.
    var contextKeys: [UUID: String] = [:]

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
protocol PassengerStructuredSearch: PassengerMapService {
    func search(address: PassengerAddressFields, nearby point: GeoPoint, language: String) async throws -> PassengerSearchResult
}

@MainActor
final class MobileMapService: PassengerStructuredSearch {
    struct SearchBody: Encodable {
        let query: String; let language: String; let near: PassengerPoint; let category: String?
        var structured_address: PassengerAddressFields?
        var fuzzy: Bool?

        static func exact(_ address: PassengerAddressFields, near point: GeoPoint, language: String,
                          release: SpectorMapRelease) throws -> Self {
            let fields = address.trimmed
            guard release.contains(point), fields.validationError(country: release.manifest.region_policy?.country_iso) == nil
            else { throw RideError.invalidRoute }
            return Self(query: "", language: release.language(language), near: .init(point), category: nil,
                        structured_address: fields, fuzzy: false)
        }
    }
    struct SearchResult: Decodable {
        struct Hit: Decodable {
            struct Address: Decodable {
                let building_number, full, street, district, city, postcode: String?

                func matches(_ fields: PassengerAddressFields) -> Bool {
                    for (requested, returned) in [(fields.city, city), (fields.district, district),
                                                  (fields.street, street), (fields.buildingNumber, building_number)]
                    where !requested.isEmpty {
                        guard let returned, PassengerAddressFields.key(requested) == PassengerAddressFields.key(returned)
                        else { return false }
                    }
                    if !fields.buildingNumber.isEmpty {
                        // In particular "29/" must never be accepted as "29".
                        guard let number = building_number?.trimmingCharacters(in: .whitespacesAndNewlines),
                              number.allSatisfy({ $0.isLetter || $0.isNumber }) else { return false }
                    }
                    return true
                }

                func detail(label: String, language: String) -> String {
                    let separator = language.hasPrefix("ar") ? "، " : ", "
                    let parts = language.hasPrefix("ru")
                        ? [city, district, street, building_number, postcode]
                        : [building_number, street, district, city, postcode]
                    let fullText = Hit.clean(full)
                    let clean = parts.compactMap { Hit.clean($0) }
                    let labelKey = PassengerAddressFields.key(label)
                    let fullKey = " " + PassengerAddressFields.key(fullText ?? "") + " "
                    // With no name, the geocoder builds its label from the same
                    // fields. Don't repeat that label, even in another field order.
                    let labelWords = labelKey.split(separator: " ").sorted()
                    let addressWords = PassengerAddressFields.key(clean.joined(separator: " ")).split(separator: " ").sorted()
                    let partsToShow = labelWords == addressWords ? [] : clean
                    var seen = Set([labelKey])
                    let items = ([fullText].compactMap { $0 } + partsToShow).filter { value in
                        let key = PassengerAddressFields.key(value)
                        guard !key.isEmpty, seen.insert(key).inserted else { return false }
                        if value == fullText { return key.split(separator: " ").sorted() != labelWords }
                        return !fullKey.contains(" " + key + " ")
                    }
                    // Bound the complete string without splitting an RTL isolation pair.
                    var detail = ""
                    for part in items {
                        let item = (detail.isEmpty ? "" : separator) + "\u{2068}" + part + "\u{2069}"
                        if detail.count + item.count <= 1024 { detail += item }
                    }
                    return detail
                }
            }
            let id: String; let address_verified: Bool; let distance_m: Double?
            let label: String; let coordinate: PassengerPoint; let address: Address?
            let match_kind, category: String?

            static func clean(_ text: String?) -> String? {
                guard let text else { return nil }
                // Preserve Arabic letters and joining marks. Remove embedded bidi
                // overrides from map text before putting it next to house numbers.
                let line = text.split(whereSeparator: \.isWhitespace).joined(separator: " ")
                let value = line.unicodeScalars.filter { scalar in
                    switch scalar.value {
                    case 0x202A...0x202E, 0x2066...0x2069, 0...31, 0x7F...0x9F: return false
                    default: return true
                    }
                }
                let string = String(value).trimmingCharacters(in: .whitespacesAndNewlines)
                return string.isEmpty || string.count > 512 ? nil : string
            }

            var contextKey: String? {
                if match_kind == "approximate" { return "address.approximate" }
                if category == "road" { return "address.streetOnly" }
                if category == "settlement" { return "address.areaOnly" }
                if address?.building_number != nil || match_kind == "mapped_address" { return "address.mapped" }
                return nil
            }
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
    struct RouteResult: Decodable, Sendable {
        let plan_id: String?
        let detourReview: Bool
        let estimate_basis: String?
        let geometry: [GeoPoint]
        let distance_m: Double
        let driving_seconds: Double
        let graph_sha256: String

        private enum CodingKeys: String, CodingKey {
            case geometry, geometry_complete, geometry_point_count, road_detour_review
            case distance_m, driving_seconds, graph_sha256, plan_id, estimate_basis
        }

        init(from decoder: Decoder) throws {
            try Task.checkCancellation()
            let fields = try decoder.container(keyedBy: CodingKeys.self)
            graph_sha256 = try fields.decode(String.self, forKey: .graph_sha256)
            detourReview = fields.contains(.road_detour_review)
                ? try fields.decode(Bool.self, forKey: .road_detour_review) : false
            plan_id = try fields.decodeIfPresent(String.self, forKey: .plan_id)
            estimate_basis = try fields.decodeIfPresent(String.self, forKey: .estimate_basis)
            distance_m = try fields.decode(Double.self, forKey: .distance_m)
            driving_seconds = try fields.decode(Double.self, forKey: .driving_seconds)

            // Legacy v1 omits both declarations. A present but null declaration
            // must not silently downgrade a partial response to legacy v1.
            if fields.contains(.geometry_complete) {
                guard try fields.decode(Bool.self, forKey: .geometry_complete) else { throw RideError.invalidRoute }
            }
            let declared = fields.contains(.geometry_point_count)
                ? try fields.decode(Int.self, forKey: .geometry_point_count) : nil
            var wire = try fields.nestedUnkeyedContainer(forKey: .geometry)
            let cap = 50_000 // Rust /v1/mobile/route rejects longer paths.
            guard declared.map({ (0...cap).contains($0) }) ?? true,
                  wire.count.map({ $0 <= cap }) ?? true,
                  declared == nil || wire.count == nil || declared == wire.count else { throw RideError.invalidRoute }
            var path = [GeoPoint]()
            path.reserveCapacity(wire.count ?? 0)
            while !wire.isAtEnd {
                if path.count & 255 == 0 { try Task.checkCancellation() }
                guard path.count < cap else { throw RideError.invalidRoute }
                // No compactMap, decimation or reconstruction from the pins.
                path.append(try wire.decode(PassengerPoint.self).point)
            }
            guard declared == nil || declared == path.count else { throw RideError.invalidRoute }
            geometry = path
        }
    }
    private struct ReverseBody: Encodable { let coordinate: PassengerPoint; let language: String }
    struct ReverseResult: Decodable {
        let nearby_distance_m: Double?
        let coordinate: PassengerPoint
        let label: String?
        let graph_sha256: String
        let gazetteer_sha256: String?
        let address_verified: Bool
        #if DEBUG
        // Proposed additive contract only. The public mobile handler currently
        // returns a nearby label, never this optional match.
        struct Match: Decodable {
            let id, kind: String
            let address: SearchResult.Hit.Address
        }
        let address_match: Match?
        #endif
    }
    #if DEBUG
    /// Opt-in only. Rust geocoding exposes Selection, but the current mobile
    /// wrapper omits it. A missing selection never becomes the nearest place.
    struct PlaceSelectionReply: Decodable {
        struct Selection: Decodable {
            struct Card: Decodable {
                struct Entry: Decodable {
                    let id, kind: String
                    let coordinate: PassengerPoint
                }
                let id, label, category: String
                let coordinate: PassengerPoint
                let address: SearchResult.Hit.Address
                let mapped_entrances: [Entry]
                let entrances_truncated: Bool
                let access_sha256: String?
            }
            let status: String
            let card: Card?
        }
        let coordinate: PassengerPoint
        let graph_sha256: String
        let gazetteer_sha256: String?
        let selection: Selection?
    }

    struct PlaceSelectionBody: Encodable {
        let coordinate: PassengerPoint
        let selected_place_id, language: String
    }

    func selectedPlacePreview(_ hit: RidePlace, language: String, session: String) async throws -> PlaceSelectionReply {
        let release = connection.release
        guard ProcessInfo.processInfo.arguments.contains("-spectorSelectedPlace"),
              session == connection.localScope, connection.expires > Date(),
              release.manifest.region_policy != nil, release.contains(hit.point),
              let id = hit.sourceID, hit.sourceGazetteer == release.manifest.gazetteer_sha256 else {
            throw RideError.conflict
        }
        let body = PlaceSelectionBody(coordinate: PassengerPoint(hit.point),
                                     selected_place_id: id, language: release.language(language))
        return try await http.post("/v1/mobile/reverse", body)
    }
    #endif

    struct PickupResult: Decodable {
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
        return try Self.checkedSearch(result, release: connection.release, language: language, airportsOnly: airport)
    }

    func search(address: PassengerAddressFields, nearby point: GeoPoint, language: String) async throws -> PassengerSearchResult {
        let body = try SearchBody.exact(address, near: point, language: language, release: connection.release)
        let result: SearchResult = try await http.post("/v1/mobile/search", body)
        return try Self.checkedSearch(result, release: connection.release, language: language, fields: body.structured_address)
    }

    static func checkedSearch(_ result: SearchResult, release: SpectorMapRelease, language: String = "en",
                              fields: PassengerAddressFields? = nil, airportsOnly: Bool = false) throws -> PassengerSearchResult {
        guard result.graph_sha256 == release.manifest.graph_sha256 else { throw RideError.serviceUnavailable }
        guard result.gazetteer_sha256 == release.manifest.gazetteer_sha256 else { throw RideError.conflict }
        if result.metadata.status == .officialShortAddressUnavailable {
            guard result.hits.isEmpty else { throw RideError.conflict }
            return PassengerSearchResult(places: [], metadata: result.metadata)
        }
        var seen = Set<String>()
        var contextKeys: [UUID: String] = [:]
        let matches = result.hits.prefix(100).compactMap { item -> RidePlace? in
            // The dedicated nearby list is category-scoped. Typing into the
            // separate free-text field still allows addresses and terminals.
            guard !airportsOnly || item.category == "airport" else { return nil }
            let point = item.coordinate.point
            if let fields {
                guard item.match_kind != "approximate", item.address?.matches(fields) == true else { return nil }
            }
            guard release.contains(point), let label = SearchResult.Hit.clean(item.label),
                  item.distance_m.map({ $0.isFinite && $0 >= 0 }) ?? true,
                  !item.id.isEmpty, item.id.utf8.count <= 160, item.id.rangeOfCharacter(from: .controlCharacters) == nil,
                  seen.insert(item.id).inserted else { return nil }
            let detail = item.address?.detail(label: label, language: language) ?? ""
            var place = RidePlace(name: label, detail: detail, point: point)
            contextKeys[place.id] = item.contextKey
            place.sourceID = item.id
            place.sourceGazetteer = result.gazetteer_sha256
            place.addressVerified = item.address_verified
            place.nearbyDistance = item.distance_m
            return place
        }
        let ordered = airportsOnly ? matches.sorted {
            ($0.nearbyDistance ?? .infinity) < ($1.nearbyDistance ?? .infinity)
        } : matches
        return PassengerSearchResult(places: Array(ordered.prefix(30)), metadata: result.metadata, contextKeys: contextKeys)
    }
    func route(for draft: TripDraft) async throws -> RouteSummary {
        try Task.checkCancellation()
        let payload = try PassengerJourney(draft, release: connection.release, directed: connection.maps06Enabled, accessHash: connection.accessHash)
        let result: RouteResult
        do {
            result = try await http.post("/v1/mobile/route", payload)
        } catch is DecodingError {
            throw RideError.invalidRoute
        }
        let route = try await Self.checkedRoute(result, draft: draft, release: connection.release,
                                                directed: connection.maps06Enabled)
        try Task.checkCancellation()
        guard connection.expires > Date() else { throw RideError.unauthorized }
        return route
    }

    /// Validate the path before exposing it to any caller, including restored
    /// rides that do not go through the pre-booking offer checks. Keep the
    /// release scan and length calculation off the UI actor.
    nonisolated static func checkedRoute(_ result: RouteResult, draft: TripDraft, release: SpectorMapRelease,
                                        directed: Bool) async throws -> RouteSummary {
        try Task.checkCancellation()
        guard result.graph_sha256 == release.manifest.graph_sha256 else { throw RideError.serviceUnavailable }
        guard directed == (result.plan_id != nil) else { throw RideError.conflict }
        if let plan = result.plan_id, !SpectorMapRelease.fingerprint(plan) { throw RideError.invalidRoute }
        if result.estimate_basis == "no_road_travel" || (result.distance_m == 0 && result.driving_seconds == 0) {
            throw RideError.noRoadTravel
        }
        let points = result.geometry
        guard let destination = draft.destination, let first = points.first, let last = points.last,
              result.distance_m <= 2_000_000, (1...172_800).contains(result.driving_seconds),
              result.driving_seconds.rounded() == result.driving_seconds else {
            throw RideError.invalidRoute
        }
        // A directed stop is a chosen road position. Legacy endpoints may
        // snap within the engine radius, but never swap A and B on short trips.
        if directed {
            guard first.represents(draft.pickup.point), last.represents(destination.point) else { throw RideError.invalidRoute }
        } else if first.represents(destination.point) && last.represents(draft.pickup.point) {
            throw RideError.invalidRoute
        }
        for (index, point) in points.enumerated() {
            if index & 255 == 0 { try Task.checkCancellation() }
            guard release.contains(point) else { throw RideError.invalidRoute }
        }
        guard JourneyEstimate.connects(points, draft: draft, metres: result.distance_m) else { throw RideError.invalidRoute }
        try Task.checkCancellation()
        return .init(coordinates: points, distanceMeters: result.distance_m, durationSeconds: result.driving_seconds,
                     estimateBasis: result.estimate_basis, planID: result.plan_id, detourReview: result.detourReview)
    }
    func reverse(_ point: GeoPoint, language: String) async throws -> RidePlace {
        guard connection.release.contains(point) else { throw RideError.invalidRoute }
        let value: ReverseResult = try await http.post("/v1/mobile/reverse",
            ReverseBody(coordinate: .init(point), language: connection.release.language(language)))
        return try Self.checkedReverse(value, at: point, release: connection.release, language: language)
    }

    static func checkedReverse(_ value: ReverseResult, at point: GeoPoint, release: SpectorMapRelease,
                               language: String = "en") throws -> RidePlace {
        guard value.graph_sha256 == release.manifest.graph_sha256 else { throw RideError.serviceUnavailable }
        guard release.contains(point), value.coordinate.point.represents(point),
              value.gazetteer_sha256.map({ $0 == release.manifest.gazetteer_sha256 }) ?? true,
              value.nearby_distance_m.map({ $0.isFinite && $0 >= 0 }) ?? true else { throw RideError.conflict }
        #if DEBUG
        if let match = value.address_match, value.gazetteer_sha256 == release.manifest.gazetteer_sha256,
           ["building_contains_pin", "address_point"].contains(match.kind),
           let identity = SearchResult.Hit.clean(match.id), identity == match.id, identity.utf8.count <= 160,
           let street = SearchResult.Hit.clean(match.address.street),
           let number = SearchResult.Hit.clean(match.address.building_number) {
            // A mapped address changes only the displayed address. It grants no
            // boarding permission, site identity, or automatic change of stop.
            let separator = language.hasPrefix("ar") ? "، " : ", "
            let parts = language.hasPrefix("ru") ? [street, number] : [number, street]
            let title = parts.map { "\u{2068}" + $0 + "\u{2069}" }.joined(separator: separator)
            let context = [match.address.district, match.address.city].compactMap { SearchResult.Hit.clean($0) }
                .map { "\u{2068}" + $0 + "\u{2069}" }.joined(separator: separator)
            var place = RidePlace(name: title, detail: context, point: point)
            place.addressVerified = value.address_verified
            return place
        }
        #endif
        // /mobile/reverse currently reports only the nearest landmark. This is
        // never a building identity, even for a zero-distance response.
        let coords = String(format: "\u{2066}%.5f, %.5f\u{2069}", point.latitude, point.longitude)
        let label = value.nearby_distance_m == nil ? nil : SearchResult.Hit.clean(value.label)
        var place = RidePlace(name: coords, detail: label ?? "", point: point)
        place.addressVerified = false
        if label != nil { place.nearbyDistance = value.nearby_distance_m }
        return place
    }
    func pickupOptions(_ point: GeoPoint, siteID: String?) async throws -> PickupOptions {
        guard connection.release.contains(point) else { throw RideError.invalidRoute }
        let value: PickupResult = try await http.post("/v1/mobile/pickup", PassengerPickupQuery(coordinate: .init(point), site_id: siteID))
        return try Self.checkedPickup(value, at: point, release: connection.release)
    }

    static func checkedPickup(_ value: PickupResult, at point: GeoPoint, release: SpectorMapRelease) throws -> PickupOptions {
        guard value.graph_sha256 == release.manifest.graph_sha256 else { throw RideError.serviceUnavailable }
        // V1 provides candidates and an operator zone, never stopping permission.
        // Reject contradictory envelopes before even the original pin can be reviewed.
        guard release.contains(point), value.gazetteer_sha256 == release.manifest.gazetteer_sha256,
              !value.stopping_permission_verified, !value.pedestrian_access_verified, !value.curb_side_verified,
              value.candidates.count <= 12 else { throw RideError.conflict }
        let policy = PickupOptions.Policy(rawValue: value.policy_status) ?? .unknown
        // The v1 request omits radius_m. Rust defaults to 200 m. Allow 1%
        // for projection differences and 1 m for rounded coordinates.
        let radius = 200.0
        var seen = Set<GeoPoint>()
        let places: [RidePlace] = try value.candidates.compactMap {
            guard policy.permitsSelection else { return nil }
            let road = $0.coordinate.point
            let dx = (road.longitude - point.longitude) * cos((road.latitude + point.latitude) * .pi / 360)
            let metres = hypot(dx, road.latitude - point.latitude) * 111_195
            guard $0.requires_local_confirmation, release.contains(road),
                  $0.passenger_offset_m.isFinite, $0.passenger_offset_m >= 0,
                  metres <= radius * 1.01 + 1, abs(metres - $0.passenger_offset_m) <= 1 + metres * 0.01,
                  [$0.walking.distance_m, $0.walking.passenger_gap_m, $0.walking.road_gap_m]
                    .compactMap({ $0 }).allSatisfy({ $0.isFinite && $0 >= 0 })
            else { throw RideError.conflict }
            guard seen.insert(road).inserted else { return nil }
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
        return PickupOptions(policy: policy, siteStatus: value.site_status,
                             fallbackRequired: value.fallback_required || places.isEmpty,
                             truncated: value.candidate_search_truncated, candidates: places)
    }
}

/// Directed Endpoint v1 after operator filtering. A raw engine response is
/// deliberately insufficient: a mobile response also needs the zone decision.
struct DirectedEndpointResponse: Decodable {
    // Optional drawing metadata never changes eligibility. A malformed walk
    // drops the entire fragment, while retaining the independent road check.
    private struct Footpath: Decodable {
        let info: PickupInfo.Walking
        let points: [GeoPoint]
        private enum Key: CodingKey { case from, to, geometry, geometry_point_count, geometry_complete }

        init(from decoder: Decoder) throws {
            info = try PickupInfo.Walking(from: decoder)
            let fields = try decoder.container(keyedBy: Key.self)
            guard (try? fields.decode(Bool.self, forKey: .geometry_complete)) == true,
                  let n = try? fields.decode(Int.self, forKey: .geometry_point_count), (2...256).contains(n),
                  let wire = try? fields.frameSeries(PassengerPoint.self, forKey: .geometry, limit: n),
                  wire.count == n, (try? fields.decode(PassengerPoint.self, forKey: .from)) == wire.first,
                  (try? fields.decode(PassengerPoint.self, forKey: .to)) == wire.last, wire.first != wire.last,
                  !zip(wire, wire.dropFirst()).contains(where: { $0 == $1 })
            else { points = []; return }
            points = wire.map(\.point)
        }

        func verified(_ stop: DirectedStop, release: SpectorMapRelease) -> [GeoPoint] {
            guard let metres = info.distance_m, metres <= 800, let start = points.first, let end = points.last,
                  SpectorRoadGeometry.accepts(points, metres: metres, inside: release.contains) else { return [] }
            func matchesGap(_ gap: Double?, _ a: GeoPoint, _ b: GeoPoint) -> Bool {
                guard let gap, (0...12).contains(gap) else { return false }
                let east = (a.longitude - b.longitude) * cos((a.latitude + b.latitude) * .pi / 360)
                let distance = 111_195 * hypot(east, a.latitude - b.latitude)
                return abs(distance - gap) <= 0.11 + gap * 0.01
            }
            let pickup = stop.role == "pickup"
            guard matchesGap(info.passenger_gap_m, stop.requested, pickup ? start : end),
                  matchesGap(info.road_gap_m, stop.road, pickup ? end : start) else { return [] }
            return points
        }
    }

    private struct Candidate: Decodable {
        struct Road: Decodable {
            let coordinate: PassengerPoint
            let bearing: Int?
            private enum Key: CodingKey { case coordinate, bearing_degrees }
            init(from decoder: Decoder) throws {
                let fields = try decoder.container(keyedBy: Key.self)
                coordinate = try fields.decode(PassengerPoint.self, forKey: .coordinate)
                let degrees = try? fields.decode(Int.self, forKey: .bearing_degrees)
                bearing = degrees.flatMap { (0..<360).contains($0) ? $0 : nil }
            }
        }
        let road: Road
        let selection_id, geometric_side, site_match, evidence, confidence: String
        let source_place_id, entry_kind: String?
        let linked_site_ids, fallback_reasons: [String]
        let walking: Footpath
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

    func options(for request: DirectedStop.Request, release: SpectorMapRelease, accessHash: String? = nil) throws -> PickupOptions {
        guard request.isValid, endpoint_version == "directed-endpoint-v1", role == request.role,
              requested_coordinate.point.represents(request.coordinate.point), release.contains(request.coordinate.point),
              requested_site_id == request.site_id, horizontal_accuracy_m == request.horizontal_accuracy_m,
              graph_sha256 == release.manifest.graph_sha256, gazetteer_sha256 == release.manifest.gazetteer_sha256,
              accessHash == nil || accessHash == access_sha256,
              access_sha256.map(SpectorMapRelease.fingerprint) ?? true,
              ["right", "left"].contains(driving_side), candidates.count <= request.limit,
              !stopping_permission_verified, !pedestrian_access_verified, !curb_side_verified,
              fallback_required == !fallback_reasons.isEmpty,
              fallback_reasons == (candidates.first?.fallback_reasons ?? ["no_candidates"])
        else { throw RideError.conflict }

        let policy = PickupOptions.Policy(rawValue: policy_status) ?? .unknown
        var seen = Set<String>()
        var places: [RidePlace] = []
        var approaches: [String: PassengerApproach] = [:]
        // Two directions on the very same road can have identical coordinates.
        // Keep both and decide eligibility from each candidate's own evidence.
        for item in candidates where policy.permitsSelection {
            let road = item.road.coordinate.point
            guard release.contains(road), item.requires_local_confirmation,
                  item.passenger_offset_m.isFinite, item.passenger_offset_m >= 0,
                  SpectorMapRelease.fingerprint(item.selection_id), seen.insert(item.selection_id).inserted,
                  ["left", "right", "undetermined"].contains(item.geometric_side),
                  [item.walking.info.distance_m, item.walking.info.passenger_gap_m, item.walking.info.road_gap_m]
                    .compactMap({ $0 }).allSatisfy({ $0.isFinite && $0 >= 0 })
            else { throw RideError.conflict }
            let stop = DirectedStop(selection_id: item.selection_id, request: request, road: road,
                graph_sha256: graph_sha256, gazetteer_sha256: gazetteer_sha256, access_sha256: access_sha256,
                geometric_side: item.geometric_side, driving_side: driving_side, fallback_reasons: item.fallback_reasons)
            if item.fallback_reasons.isEmpty {
                guard stop.confirmable, !approach_origin_ambiguous, item.matchesSite(request.site_id),
                      ["mapped_taxi_stand", "nearby_mapped_entrance"].contains(item.evidence),
                      item.confidence == "mapped_evidence_with_path", item.walking.info.status == "mapped_path",
                      (item.walking.info.distance_m ?? 0) > 0 else { throw RideError.conflict }
            }
            let coords = String(format: "%.5f, %.5f", road.latitude, road.longitude)
            var place = RidePlace(name: coords, point: road)
            place.sourceID = request.site_id
            place.sourceGazetteer = gazetteer_sha256
            place.addressVerified = false
            place.directedStop = stop
            place.pickupInfo = PickupInfo(evidence: item.evidence, confidence: item.confidence,
                entry_kind: item.entry_kind, linked_site_ids: item.linked_site_ids,
                passenger_offset_m: item.passenger_offset_m, walking: item.walking.info,
                requires_local_confirmation: item.requires_local_confirmation,
                fallback_required: !item.fallback_reasons.isEmpty, site_status: item.site_match,
                policy_status: policy_status, stopping_permission_verified: stopping_permission_verified,
                pedestrian_access_verified: pedestrian_access_verified, curb_side_verified: curb_side_verified)
            if stop.confirmable {
                let path = item.walking.verified(stop, release: release)
                if item.road.bearing != nil || !path.isEmpty {
                    approaches[stop.selection_id] = PassengerApproach(bearing: item.road.bearing, walk: path)
                }
            }
            places.append(place)
        }
        let site = candidates.first?.site_match ?? (requested_site_id == nil ? "not_requested" : "unmatched")
        return PickupOptions(policy: policy, siteStatus: site, fallbackRequired: fallback_required,
                             truncated: candidate_search_truncated, candidates: places, approaches: approaches)
    }
}

extension MobileMapService: DirectedPinService {
    func directedOptions(_ request: DirectedStop.Request) async throws -> PickupOptions {
        guard connection.maps06Enabled, request.isValid, connection.release.contains(request.coordinate.point)
        else { throw RideError.invalidRoute }
        let result: DirectedEndpointResponse = try await http.post("/v1/mobile/endpoints", request)
        try Task.checkCancellation()
        guard connection.expires > Date() else { throw RideError.unauthorized }
        return try result.options(for: request, release: connection.release, accessHash: connection.accessHash)
    }
}
