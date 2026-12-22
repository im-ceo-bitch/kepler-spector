import Foundation

/// Small value for change detection. No coordinates, identity or payment data
/// cross into the extension. ETA is absolute and doesn't cause per-second writes.
struct RideActivitySnapshot: Equatable {
    let id: UUID
    let demo: Bool
    let phase: RidePhase
    let state: RideActivityAttributes.ContentState
    let deadline: Date?

    init(ride: Ride, demo: Bool, language: String, eta: Date?, verified: Date) {
        id = ride.id
        self.demo = demo
        phase = ride.phase
        let estimate = (phase == .assigned || phase == .inProgress) ? eta : nil
        state = .init(phase: phase.rawValue, fare: ride.request.quote.fare.title,
                      eta: estimate, language: language)
        let expiry = demo ? ride.createdAt.addingTimeInterval(ActiveRideArchive.lifetime)
                          : verified.addingTimeInterval(120)
        deadline = phase.isTerminal ? nil : min(estimate ?? expiry, expiry)
    }

}

/// A policy decision is pure and testable without launching a widget. ActivityKit
/// remains the only creator of activities. A missing previously requested ride
/// is treated as dismissed by the person using this device.
struct RideActivityPlan: Equatable {
    enum Action: Equatable { case none, start, synchronize, finish }
    struct Existing: Equatable {
        let id: String
        let rideID: UUID
    }
    let keep: String?
    let retire: [String]
    let action: Action

    init(snapshot: RideActivitySnapshot?, allowed: Bool, foreground: Bool,
         requested: String?, existing: [Existing]) {
        let match = allowed ? existing.first(where: { $0.rideID == snapshot?.id })?.id : nil
        keep = match
        retire = existing.filter { $0.id != match }.map(\.id)
        guard allowed, let snapshot else { action = .none; return }
        if snapshot.phase.isTerminal {
            action = match == nil ? .none : .finish
        } else if match != nil {
            action = .synchronize
        } else if foreground && requested != snapshot.id.uuidString {
            action = .start
        } else {
            action = .none
        }
    }
}
