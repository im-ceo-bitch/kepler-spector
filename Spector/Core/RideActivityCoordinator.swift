import ActivityKit
import Combine
import Foundation

extension RideActivitySnapshot {
    var content: ActivityContent<RideActivityAttributes.ContentState> {
        ActivityContent(state: state, staleDate: deadline)
    }
}

@MainActor
final class RideActivityCoordinator: ObservableObject {
    private typealias Live = Activity<RideActivityAttributes>
    @Published private(set) var startFailed = false
    private let defaults: UserDefaults
    private let requestedKey = "spector.activity.requestedRide"
    private var draining = false
    private var foreground = false
    private var pending: Intent?

    private struct Intent {
        let snapshot: RideActivitySnapshot?
        let enabled: Bool
    }

    init(defaults: UserDefaults = .standard) { self.defaults = defaults }

    /// Keep one writer. When a slow end/update is suspended, newer changes
    /// replace pending work. A retired order can never start after its successor.
    func reconcile(_ snapshot: RideActivitySnapshot?, enabled: Bool, foreground: Bool) {
        self.foreground = foreground
        // A deliberate off/on cycle may coalesce while an end is suspended.
        if !enabled { defaults.removeObject(forKey: requestedKey) }
        pending = Intent(snapshot: snapshot, enabled: enabled)
        guard !draining else { return }
        draining = true
        Task {
            while let intent = pending {
                pending = nil
                await apply(intent)
            }
            draining = false
        }
    }

    private func apply(_ intent: Intent) async {
        let allowed = intent.enabled && ActivityAuthorizationInfo().areActivitiesEnabled
        if !allowed { defaults.removeObject(forKey: requestedKey) }
        let snapshot = intent.snapshot
        let existing = Live.activities.filter { $0.activityState == .active || $0.activityState == .stale }
        let plan = RideActivityPlan(snapshot: snapshot, allowed: allowed, foreground: foreground,
                                    requested: defaults.string(forKey: requestedKey),
                                    existing: existing.map { .init(id: $0.id, rideID: $0.attributes.rideID) })
        for activity in existing where plan.retire.contains(activity.id) {
            await activity.end(nil, dismissalPolicy: .immediate)
        }
        guard pending == nil else { return }
        guard allowed, let snapshot else {
            defaults.removeObject(forKey: requestedKey)
            if startFailed { startFailed = false }
            return
        }
        let retained = existing.first { $0.id == plan.keep }
        if snapshot.phase.isTerminal {
            defaults.removeObject(forKey: requestedKey)
            if startFailed { startFailed = false }
            if plan.action == .finish { await retained?.end(snapshot.content, dismissalPolicy: .immediate) }
            return
        }
        if plan.action == .synchronize, let retained {
            defaults.set(snapshot.id.uuidString, forKey: requestedKey)
            if retained.content.state != snapshot.state || retained.content.staleDate != snapshot.deadline {
                await retained.update(snapshot.content)
            }
            if startFailed { startFailed = false }
            return
        }
        guard plan.action == .start else { return }
        do {
            let attributes = RideActivityAttributes(rideID: snapshot.id, isDemo: snapshot.demo)
            _ = try Live.request(attributes: attributes, content: snapshot.content, pushType: nil)
            defaults.set(snapshot.id.uuidString, forKey: requestedKey)
            startFailed = false
        } catch {
            startFailed = true
        }
    }
}
