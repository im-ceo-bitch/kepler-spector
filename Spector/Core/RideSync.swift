import Foundation

/// Poll only the current foreground trip. A failure delay counts from the end
/// of the request, so a slow server never causes an accumulating timer queue.
enum RideSyncPolicy {
    static func delay(phase: RidePhase?, failures: Int) -> Int {
        if failures > 0 { return [2, 4, 8, 16, 30][min(failures, 5) - 1] }
        switch phase {
        case .searching, .assigned: return 3
        case .inProgress: return 5
        default: return 8
        }
    }

    static func wait(phase: RidePhase?, failures: Int) async throws {
        let seconds = Double(delay(phase: phase, failures: failures))
        // Avoid synchronizing reconnect attempts across a fleet of devices.
        let jitter = failures > 0 ? Double.random(in: 0.85...1) : 1
        try await Task.sleep(for: .seconds(seconds * jitter))
    }
}

/// Persist only lifecycle metadata beside the scoped booking. Never persist
/// a driver position or restart a countdown from a disk snapshot.
struct RideCheckpoint: Codable, Equatable, Sendable {
    let revision: Int
    let phase: RidePhase
    let createdAt: Date
    let changedAt: Date?

    init?(_ ride: Ride) {
        guard let revision = ride.serverRevision else { return nil }
        self.revision = revision
        phase = ride.phase
        createdAt = ride.createdAt
        changedAt = ride.phaseChangedAt
    }

    func permits(_ next: RideCheckpoint) -> Bool {
        guard next.createdAt == createdAt, next.revision >= revision,
              (next.changedAt ?? next.createdAt) >= (changedAt ?? createdAt) else { return false }
        if next.revision == revision { return next == self }
        guard !phase.isTerminal else { return false }
        // A vehicle may be released and replaced before pickup. After the
        // passenger boards, only completion or an operator abort can follow.
        return phase != .inProgress || next.phase.isTerminal
    }
}
