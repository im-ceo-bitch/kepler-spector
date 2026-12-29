import Foundation

struct GeoPoint: Codable, Hashable, Sendable {
    let latitude: Double
    let longitude: Double
    var isValid: Bool { latitude.isFinite && longitude.isFinite && (-90.0...90.0).contains(latitude) && (-180.0...180.0).contains(longitude) }
}

extension GeoPoint {
    /// Tolerance for map projection and JSON round trips. Request identity uses exact values.
    /// One billionth of a degree is under 0.12 millimetres.
    func represents(_ original: GeoPoint) -> Bool {
        isValid && original.isValid && abs(latitude - original.latitude) <= 1e-9
            && abs(longitude - original.longitude) <= 1e-9
    }
}

struct RidePlace: Codable, Hashable, Identifiable, Sendable {
    let id: UUID
    let name: String
    let detail: String
    let point: GeoPoint
    var sourceID: String?
    var sourceGazetteer: String?
    var pickupInfo: PickupInfo?
    var directedStop: DirectedStop?
    var addressVerified: Bool?
    var nearbyDistance: Double?
    init(id: UUID = UUID(), name: String, detail: String = "", point: GeoPoint) {
        self.id = id; self.name = name; self.detail = detail; self.point = point
    }
    static let olaya = RidePlace(name: "Al Olaya", detail: "Riyadh", point: .init(latitude: 24.6859, longitude: 46.6898))
    static let kingdom = RidePlace(name: "Kingdom Centre", detail: "Riyadh", point: .init(latitude: 24.7116, longitude: 46.6745))
    static let airport = RidePlace(name: "King Khalid International Airport", detail: "Riyadh", point: .init(latitude: 24.9576, longitude: 46.6987))
    static let kafd = RidePlace(name: "KAFD", detail: "Riyadh", point: .init(latitude: 24.7670, longitude: 46.6438))
    static let examples = [olaya, kingdom, airport, kafd]
}

struct TripDraft: Codable, Hashable, Sendable {
    var pickup: RidePlace = .olaya
    var destination: RidePlace? = .kingdom
    var stops: [RidePlace] = []
    var places: [RidePlace] { [pickup] + stops + (destination.map { [$0] } ?? []) }
    var hasDistinctPoints: Bool {
        let points = places.map(\.point)
        return points.enumerated().allSatisfy { index, point in
            !points.prefix(index).contains(where: { $0.represents(point) })
        }
    }
    var isValid: Bool {
        destination != nil && stops.count <= 3 && places.allSatisfy { $0.point.isValid } && hasDistinctPoints
    }
}

enum FareClass: String, CaseIterable, Codable, Identifiable, Sendable {
    case standard, comfort, business, xl, electric, premium
    static let demoFares: [FareClass] = [.standard, .comfort, .business, .xl, .electric]
    var serverCode: String? {
        switch self {
        case .standard: return "economy"
        case .electric: return nil
        default: return rawValue
        }
    }
    var id: String { rawValue }
    var title: String { self == .xl ? "XL" : rawValue.capitalized }
    var titleKey: String { "home.category.\(rawValue)" }
    var image: String {
        switch self {
        case .standard: return "SpectorStandard"
        case .comfort: return "SpectorComfortCard"
        case .business: return "SpectorBusinessCard"
        case .xl: return "SpectorXL"
        case .electric: return "SpectorElectric"
        case .premium: return "SpectorBusiness"
        }
    }
    var detailImage: String {
        switch self {
        case .standard, .xl, .electric, .premium: return image
        case .comfort: return "SpectorWhite"
        case .business: return "SpectorBusiness"
        }
    }
    /// Illustrative maximum for the selected class in the sandbox.
    var seatCount: Int { self == .xl ? 6 : 4 }
    var seatTitleKey: String { seatCount == 6 ? "fare.sixSeats" : "fare.fourSeats" }
    var featureKeys: [String] { ["booking.\(rawValue)Feature", "booking.airConditioning"] }
    var descriptionKey: String { "fare.\(rawValue).description" }
}

struct Money: Codable, Hashable, Sendable {
    let minorUnits: Int
    let currency: String
    var display: String {
        let value = Decimal(minorUnits) / 100
        return "\(NSDecimalNumber(decimal: value).stringValue) \(currency)"
    }
}

struct FareQuote: Codable, Hashable, Identifiable, Sendable {
    let id: UUID
    let fare: FareClass
    let total: Money
    let pickupMinutes: Int
    let expiresAt: Date
    var serverDistanceMeters: Double? = nil
    var serverDrivingSeconds: Double? = nil
    var planID: String? = nil
    var quotedRouteMetrics: RouteSummary? {
        guard let meters = serverDistanceMeters, let seconds = serverDrivingSeconds,
              meters.isFinite, seconds.isFinite, meters > 0, seconds > 0 else { return nil }
        return .init(coordinates: [], distanceMeters: meters, durationSeconds: seconds)
    }
    var isExpired: Bool { expiresAt <= Date() }
}

enum PaymentMethod: String, CaseIterable, Codable, Identifiable, Sendable {
    case cash, demoCard
    var id: String { rawValue }
    var titleKey: String { self == .cash ? "payment.cash" : "payment.demoCard" }
    var symbol: String { self == .cash ? "banknote" : "creditcard" }
}

enum RidePreference: String, CaseIterable, Codable, Identifiable, Sendable {
    case childSeat, quiet, luggage, pet
    var id: String { rawValue }
    var titleKey: String { "preference.\(rawValue)" }
    var symbol: String {
        switch self { case .childSeat: return "figure.child"; case .quiet: return "speaker.slash"; case .luggage: return "suitcase"; case .pet: return "pawprint" }
    }
}

struct BookingRequest: Codable, Hashable, Sendable {
    let idempotencyKey: UUID
    let draft: TripDraft
    let quote: FareQuote
    let payment: PaymentMethod
    let preferences: Set<RidePreference>
}

enum RidePhase: String, Codable, CaseIterable, Sendable {
    case searching, assigned, arrived, inProgress, completed, cancelled
    var isTerminal: Bool { self == .completed || self == .cancelled }
    var demoNext: RidePhase? {
        switch self { case .searching: return .assigned; case .assigned: return .arrived; case .arrived: return .inProgress; case .inProgress: return .completed; case .completed, .cancelled: return nil }
    }
    var titleKey: String { "ride.phase.\(rawValue)" }
}

struct Ride: Codable, Hashable, Identifiable, Sendable {
    let id: UUID
    let request: BookingRequest
    var phase: RidePhase
    let createdAt: Date
    var rating: Int? = nil
    var assignment: RideAssignment? = nil
    var phaseChangedAt: Date? = nil
    var telemetry: RideTelemetry? = nil
    var serverRevision: Int? = nil
    var displayID: String { String(id.uuidString.prefix(8)).uppercased() }
}

/// Vision 01. AtlasRoutingChecks compares the exact colours and zoom
/// expressions with SpectorVision/display.json for both themes.
struct SpectorRoadPaint {
    let dark: Bool
    var border: UInt32 { dark ? 0x092855 : 0xffffff }
    var line: UInt32 { dark ? 0x5ee4ff : 0x185bdf }
    var outerWidth: [Any] {
        ["interpolate", ["linear"], ["zoom"], 8, 5.5, 12, 7.5, 15, 10, 18, 13.5, 20, 17]
    }
    var width: [Any] {
        ["interpolate", ["linear"], ["zoom"], 8, 3, 12, 4.5, 15, 6, 18, 9, 20, 12]
    }
}

/// A Spector polyline is a single, ordered road path. Never compact missing
/// samples or infer a connecting leg between stops. Long straight road edges
/// are legitimate, so distance between two vertices alone is not a gap signal.
enum SpectorRoadGeometry {
    static func accepts(_ points: [GeoPoint], metres: Double? = nil,
                        complete: Bool? = nil, pointCount: Int? = nil,
                        inside: (GeoPoint) -> Bool = { _ in true }) -> Bool {
        guard complete != false, pointCount == nil || pointCount == points.count,
              (2...50_000).contains(points.count), let first = points.first else { return false }
        var last = first
        var moved = false
        var length = 0.0
        for p in points {
            guard p.isValid, abs(p.latitude) <= 85.051129, inside(p),
                  abs(p.longitude - last.longitude) <= 180 else { return false }
            if p != last {
                moved = true
                if metres != nil {
                    let x = (p.longitude - last.longitude) * cos((p.latitude + last.latitude) * .pi / 360)
                    length += 111_195 * hypot(x, p.latitude - last.latitude)
                }
            }
            last = p
        }
        guard moved else { return false }
        guard let metres else { return true }
        // Arc-length sanity check, not proof of individual road edges. Allow
        // the same 1% as the Rust replay cross-check, plus metre rounding.
        return metres.isFinite && metres > 0 && abs(length - metres) <= 1 + metres * 0.01
    }
}

struct RouteSummary: Equatable, Sendable {
    let coordinates: [GeoPoint]
    let distanceMeters: Double
    let durationSeconds: Double
    var estimateBasis: String? = nil
    var planID: String? = nil
    var detourReview = false
    var minutes: Int {
        guard durationSeconds.isFinite, durationSeconds >= 0 else { return 1 }
        return max(1, Int(ceil(min(604800, durationSeconds) / 60)))
    }
}

enum RideError: LocalizedError {
    case invalidRoute, noRoadTravel, expiredQuote, incorrectQuote, conflict, noRide, invalidTransition, serviceUnavailable, unauthorized
    var errorDescription: String? {
        switch self {
        case .invalidRoute: return "error.invalidRoute"
        case .noRoadTravel: return "booking.noRoadTravel"
        case .expiredQuote: return "error.expiredQuote"
        case .incorrectQuote: return "error.incorrectQuote"
        case .conflict: return "error.conflict"
        case .noRide: return "error.noRide"
        case .invalidTransition: return "error.invalidTransition"
        case .serviceUnavailable: return "error.serviceUnavailable"
        case .unauthorized: return "backend.pairingExpired"
        }
    }
}

// Passenger projection only. A mapped path is not permission to stop or cross.
struct PickupInfo: Codable, Hashable, Sendable {
    struct Walking: Codable, Hashable, Sendable {
        let status: String
        let distance_m, passenger_gap_m, road_gap_m: Double?
    }
    let evidence, confidence: String
    let entry_kind: String?
    let linked_site_ids: [String]
    let passenger_offset_m: Double
    let walking: Walking
    let requires_local_confirmation: Bool
    let fallback_required: Bool
    // Keep the policy on the original pin distinct from the policy at the selected road point.
    let site_status, policy_status: String
    var selectedPolicy: String?
    let stopping_permission_verified, pedestrian_access_verified, curb_side_verified: Bool
}

struct PassengerContext: Decodable, Sendable {
    struct Demand: Decodable, Sendable {
        let current_requests: Int
        // A new market can have live orders and no attested forecast.
        // Keep null distinct from a measured forecast of zero.
        let expected_requests_milli: Int?
        let comparable_slots: Int

        var isValid: Bool {
            (0...20_000).contains(current_requests) && (0...4).contains(comparable_slots)
                && (expected_requests_milli.map { (0...20_000_000).contains($0) } ?? true)
        }
    }
    struct Facility: Decodable, Sendable {
        let kind, label: String
        let waiting: Int?
    }
    let evaluated_at_ms: Int64
    let nearby_available, radius_m: Int
    let count_capped: Bool
    let demand: Demand?
    let facilities: [Facility]

    func current(at now: Date) -> Bool {
        let age = now.timeIntervalSince1970 - Double(evaluated_at_ms) / 1000
        return (0..<30).contains(age) && (0...12).contains(nearby_available)
            && radius_m == 3000 && (!count_capped || nearby_available == 12)
            && (demand?.isValid ?? true)
            && facilities.allSatisfy { ($0.waiting ?? 0) >= 0 && $0.label.count <= 512 }
    }
}

struct PassengerETA: Decodable, Sendable {
    let trip_id: UUID
    let trip_revision: Int
    let state, live_status: String
    let queue_elapsed_ms: Int64
    let estimated_pickup_at_ms, pickup_band_earliest_ms, pickup_band_latest_ms, passenger_road_ms: Int64?
    let live_leg, live_basis: String?
    let live_arrival_at_ms, live_evaluated_at_ms: Int64?
    // Optional binding on newer passenger servers. An older response can
    // withdraw an estimate but cannot attribute a basis to a specific fix.
    let live_fix_recorded_at_ms, live_valid_until_ms: Int64?

    func matches(_ ride: Ride) -> Bool {
        guard ride.id == trip_id, ride.serverRevision == trip_revision, queue_elapsed_ms >= 0 else { return false }
        switch (ride.phase, state) {
        case (.searching, "requested"), (.assigned, "assigned"), (.assigned, "accepted"),
             (.arrived, "arrived"), (.inProgress, "in_progress"): return true
        default: return false
        }
    }

    func liveArrival(for ride: Ride, at now: Date) -> Date? {
        guard matches(ride), live_status == "estimated",
              (ride.phase == .assigned && live_leg == "pickup") ||
              (ride.phase == .inProgress && live_leg == "passenger"),
              let fix = ride.telemetry, fix.freshPoint(at: now) != nil,
              fix.recordedAt >= (ride.phaseChangedAt ?? ride.createdAt),
              let evaluated = live_evaluated_at_ms, let arrival = live_arrival_at_ms else { return nil }
        let stamp = Date(timeIntervalSince1970: Double(evaluated) / 1000)
        let estimate = Date(timeIntervalSince1970: Double(arrival) / 1000)
        guard stamp >= fix.recordedAt, stamp <= now, estimate > now,
              estimate.timeIntervalSince(stamp) <= 86400 else { return nil }
        if live_fix_recorded_at_ms != nil || live_valid_until_ms != nil {
            guard let bound = live_fix_recorded_at_ms, let expiry = live_valid_until_ms,
                  Date(timeIntervalSince1970: Double(bound) / 1000) == fix.recordedAt,
                  expiry > evaluated, expiry <= arrival else { return nil }
            let until = Date(timeIntervalSince1970: Double(expiry) / 1000)
            guard now < until, until <= fix.validUntil else { return nil }
        }
        return estimate
    }
}
