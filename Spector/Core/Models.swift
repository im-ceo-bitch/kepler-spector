import Foundation

struct GeoPoint: Codable, Hashable, Sendable {
    let latitude: Double
    let longitude: Double
    var isValid: Bool { latitude.isFinite && longitude.isFinite && (-90.0...90.0).contains(latitude) && (-180.0...180.0).contains(longitude) }
}

struct RidePlace: Codable, Hashable, Identifiable, Sendable {
    let id: UUID
    let name: String
    let detail: String
    let point: GeoPoint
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
    var isValid: Bool {
        guard let destination, pickup.point != destination.point, stops.count <= 3 else { return false }
        let points = places.map(\.point)
        return points.allSatisfy(\.isValid) && Set(points).count == points.count
    }
}

enum FareClass: String, CaseIterable, Codable, Identifiable, Sendable {
    case standard, comfort, business, xl, electric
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
        }
    }
    var detailImage: String {
        switch self {
        case .standard, .xl, .electric: return image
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

struct RouteSummary: Equatable, Sendable {
    let coordinates: [GeoPoint]
    let distanceMeters: Double
    let durationSeconds: Double
    var minutes: Int {
        guard durationSeconds.isFinite, durationSeconds >= 0 else { return 1 }
        return max(1, Int(ceil(min(604800, durationSeconds) / 60)))
    }
}

enum RideError: LocalizedError {
    case invalidRoute, expiredQuote, incorrectQuote, conflict, noRide, invalidTransition, serviceUnavailable, unauthorized
    var errorDescription: String? {
        switch self {
        case .invalidRoute: return "error.invalidRoute"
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
