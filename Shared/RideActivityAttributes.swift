import Foundation

/// Compiled by both targets. Keep this payload independent of the passenger
/// account, order, route and driver records: it can be read on a locked device.
struct RideActivityAttributes: Codable, Sendable {
    let rideID: UUID
    let isDemo: Bool

    struct ContentState: Codable, Hashable, Sendable {
        let phase: String
        let fare: String
        let eta: Date?
        let language: String
        // Optional keeps previously started activities decodable.
        var statusUncertain: Bool? = nil
    }

    var rideURL: URL? {
        URL(string: "spector://ride/\(rideID.uuidString)")
    }
}

#if canImport(ActivityKit) && os(iOS)
import ActivityKit
extension RideActivityAttributes: ActivityAttributes {}
#endif
