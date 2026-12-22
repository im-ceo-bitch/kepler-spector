import Foundation

/// Standalone Foundation checks. No Xcode project, platform UI or service network needed.
private struct CheckFailure: Error, CustomStringConvertible {
    let description: String
    init(_ explanation: String, line: UInt = #line) {
        description = "CoreChecks.swift:\(line) — \(explanation)"
    }
}

private final class Checks {
    private(set) var count = 0

    func verify(_ condition: Bool, _ context: String, line: UInt = #line) throws {
        guard condition else { throw CheckFailure(context, line: line) }
        count += 1
    }

    func rejects<T>(_ expected: RideError, _ context: String, line: UInt = #line,
                    _ operation: () async throws -> T) async throws {
        do {
            _ = try await operation()
            throw CheckFailure("Unexpected success: \(context)", line: line)
        } catch let error as RideError {
            try verify(error.errorDescription == expected.errorDescription,
                       "\(context) returned \(error), expected \(expected)", line: line)
        }
    }

    func routeEdits() throws {
        let draft = TripDraft()
        let a = try draft.editing(.appendStop, place: .kafd)
        let b = try a.editing(.appendStop, place: .airport)
        let extra = RidePlace(name: "Stop", point: GeoPoint(latitude: 24.70, longitude: 46.71))
        let c = try b.editing(.appendStop, place: extra)
        try verify(c.isValid && c.stops.count == 3, "Three ordered stops")
        let reversed = try c.editing(.reverse)
        try verify(reversed.places == Array(c.places.reversed()), "Reverse all stops")
        try verify(try reversed.editing(.reverse) == c, "Double reversal is an identity")
        try verify(try c.editing(.removeStop(1)).stops == [.kafd, extra], "Remove correct stop")
        let invalid = RidePlace(name: "Invalid", point: GeoPoint(latitude: .nan, longitude: 0))
        let bad: [(TripDraft, DraftAddressEdit, RidePlace?, DraftEditError)] = [
            (c, .appendStop, .olaya, .stopLimit), (c, .replaceStop(0), .olaya, .duplicatePoint),
            (a, .removeStop(2), nil, .invalidIndex), (a, .pickup, invalid, .invalidPoint),
            (draft, .destination, .olaya, .duplicatePoint),
            (TripDraft(destination: nil), .appendStop, .airport, .missingDestination)
        ]
        for (value, action, place, expected) in bad {
            do {
                _ = try value.editing(action, place: place)
                throw CheckFailure("Accepted invalid route edit \(action)")
            } catch let error as DraftEditError {
                try verify(error == expected, "Expected \(expected) for \(action)")
            }
        }
    }

    func reviewChecks(_ review: BookingReview) throws {
        let quote = review.quote
        let draft = review.draft
        let stamp = quote.expiresAt.addingTimeInterval(-1)
        func validate(_ current: FareQuote?, draft currentDraft: TripDraft? = nil,
                      payment: PaymentMethod? = nil, preferences: Set<RidePreference>? = nil,
                      active: Bool = false, busy: Bool = false, refreshing: Bool = false,
                      when: Date? = nil) -> BookingReviewStatus {
            BookingReviewStatus.validate(review: review, draft: currentDraft ?? draft,
                quote: current, quoteDraft: draft, payment: payment ?? review.payment,
                preferences: preferences ?? review.preferences, rideExists: active,
                busy: busy, refreshing: refreshing, now: when ?? stamp)
        }
        let replacement = FareQuote(id: UUID(), fare: quote.fare, total: quote.total,
                                    pickupMinutes: quote.pickupMinutes, expiresAt: quote.expiresAt)
        try verify(validate(quote) == .ready, "Fresh reviewed quote")
        try verify(validate(replacement) == .changed, "Replacement ID needs review even at the same price")
        try verify(validate(quote, when: quote.expiresAt) == .expired, "Expiry boundary is exclusive")
        try verify(validate(nil) == .missingQuote, "Missing offer")
        try verify(validate(quote, refreshing: true) == .missingQuote, "Refresh in progress")
        try verify(validate(quote, busy: true) == .submitting, "Submission in progress")
        try verify(validate(quote, active: true) == .alreadyBooked, "Duplicate order")
        try verify(validate(quote, draft: try draft.editing(.reverse)) == .changed, "Changed route")
        try verify(validate(quote, payment: .demoCard) == .changed, "Changed payment")
        try verify(validate(quote, preferences: []) == .changed, "Changed preferences")
    }

    func lifecycle(archive: ActiveRideArchive) async throws -> Ride {
        let empty = DemoRideService(archive: archive)
        try verify(try await empty.recoverActiveRide() == nil, "Empty start")
        try await rejects(.invalidRoute, "Missing destination") {
            try await empty.quotes(for: TripDraft(destination: nil))
        }
        let draft = try TripDraft().editing(.appendStop, place: .kafd)
        let quotes = try await empty.quotes(for: draft)
        try verify(quotes.map(\.fare) == [.standard, .comfort, .business], "Published fare order")
        guard let quote = quotes.first(where: { $0.fare == .comfort }) else {
            throw CheckFailure("Missing comfort fare")
        }
        let review = BookingReview(draft: draft, quote: quote, payment: .cash,
                                   preferences: [.quiet, .luggage], route: nil)
        try reviewChecks(review)
        let request = review.request(idempotencyKey: UUID())
        let expired = FareQuote(id: quote.id, fare: quote.fare, total: quote.total,
                                pickupMinutes: quote.pickupMinutes, expiresAt: .distantPast)
        try await rejects(.expiredQuote, "Expired offer") {
            try await empty.book(BookingRequest(idempotencyKey: UUID(), draft: draft,
                quote: expired, payment: .cash, preferences: []))
        }
        try await rejects(.incorrectQuote, "Wrong route for issued quote") {
            try await empty.book(BookingRequest(idempotencyKey: UUID(), draft: TripDraft(),
                quote: quote, payment: .cash, preferences: []))
        }
        async let first = empty.book(request)
        async let second = empty.book(request)
        let (booked, replay) = try await (first, second)
        try verify(booked == replay && booked.phase == .searching, "Concurrent retries return one ride")
        try verify(booked.request == request, "Full reviewed request preserved")
        try await rejects(.conflict, "Same key with changed payload") {
            try await empty.book(BookingRequest(idempotencyKey: request.idempotencyKey,
                draft: draft, quote: quote, payment: .demoCard, preferences: []))
        }
        try await rejects(.conflict, "Second active ride") {
            try await empty.book(review.request(idempotencyKey: UUID()))
        }
        try await rejects(.invalidTransition, "Rating while searching") {
            try await empty.rate(id: booked.id, stars: 5)
        }

        // Each new actor starts with empty in-memory indexes, as on application relaunch.
        let relaunched = DemoRideService(archive: archive)
        try verify(try await relaunched.recoverActiveRide() == booked, "Restore immediately after booking")
        try verify(try await relaunched.book(request) == booked, "Idempotency index recovers too")
        let assigned = try await relaunched.advance(id: booked.id)
        try verify(assigned.phase == .assigned && assigned.assignment != nil, "Driver assignment")
        try verify(assigned.phaseChangedAt != nil, "Assignment timestamp")
        let restored = DemoRideService(archive: archive)
        try verify(try await restored.recoverActiveRide() == assigned, "Restore full assignment")
        let arrived = try await restored.advance(id: booked.id)
        try verify(arrived.phase == .arrived && arrived.assignment == assigned.assignment, "Arrival")
        let riding = try await restored.advance(id: booked.id)
        try verify(riding.phase == .inProgress, "Start travel")
        try await rejects(.invalidTransition, "Passenger cancellation in transit") {
            try await restored.cancel(id: booked.id)
        }
        try verify(try archive.restore() == riding, "Failed cancellation does not mutate archive")
        let done = try await restored.advance(id: booked.id)
        try verify(done.phase == .completed && done.phase.isTerminal, "Trip completion")
        try verify(!FileManager.default.fileExists(atPath: archive.file.path), "Completed archive removed")
        try verify(try await DemoRideService(archive: archive).recoverActiveRide() == nil, "No completed revival")
        try await rejects(.invalidTransition, "Advancing terminal trip") {
            try await restored.advance(id: booked.id)
        }
        for stars in [0, 6] {
            try await rejects(.invalidTransition, "Outside allowed rating range") {
                try await restored.rate(id: booked.id, stars: stars)
            }
        }
        let rated = try await restored.rate(id: booked.id, stars: 5)
        try verify(rated.rating == 5 && rated.phase == .completed, "Terminal rating")
        try verify(try await restored.status(id: booked.id) == rated, "Rating retained in status")
        try verify(try archive.restore() == nil, "Rating does not resurrect archived trip")

        let other = DemoRideService(archive: archive)
        guard let standard = try await other.quotes(for: draft).first else { throw CheckFailure("No fresh offer") }
        let cancelRequest = BookingRequest(idempotencyKey: UUID(), draft: draft, quote: standard,
                                           payment: .cash, preferences: [])
        let newRide = try await other.book(cancelRequest)
        let cancelled = try await other.cancel(id: newRide.id)
        try verify(cancelled.phase == .cancelled, "Cancellation")
        try verify(try await other.cancel(id: newRide.id) == cancelled, "Cancellation replay")
        try verify(try await other.book(cancelRequest) == cancelled, "Replay preserves cancellation")
        try verify(!FileManager.default.fileExists(atPath: archive.file.path), "Cancelled archive removed")
        try await rejects(.noRide, "Unknown trip status") { try await other.status(id: UUID()) }
        return assigned
    }

    func archiveChecks(_ active: Ride, archive: ActiveRideArchive) throws {
        let boundary = active.createdAt.addingTimeInterval(ActiveRideArchive.lifetime)
        try archive.save(active)
        try verify(try archive.restore(now: boundary.addingTimeInterval(-1)) == active, "Recover before TTL")
        try verify(try archive.restore(now: boundary) == nil, "Reject exactly at TTL")
        try verify(!FileManager.default.fileExists(atPath: archive.file.path), "Expired archive cleared")
        try archive.save(active)
        try verify(try archive.restore(now: active.createdAt.addingTimeInterval(-1)) == nil, "Future archive rejected")
        try Data("incomplete".utf8).write(to: archive.file)
        try verify(try archive.restore() == nil, "Corrupt archive discarded")
        try verify(!FileManager.default.fileExists(atPath: archive.file.path), "Corrupt file removed")
        var closed = active
        closed.phase = .cancelled
        try JSONEncoder().encode(closed).write(to: archive.file)
        try verify(try archive.restore() == nil, "Terminal disk record never becomes active")
    }

    func updates(_ active: Ride) throws {
        let phaseOrder: [(RidePhase, Set<RidePhase>)] = [
            (.searching, [.searching, .assigned, .arrived, .inProgress, .completed, .cancelled]),
            (.assigned, [.assigned, .arrived, .inProgress, .completed, .cancelled]),
            (.arrived, [.arrived, .inProgress, .completed, .cancelled]),
            (.inProgress, [.inProgress, .completed, .cancelled]),
            (.completed, [.completed]), (.cancelled, [.cancelled])
        ]
        for (phase, allowed) in phaseOrder {
            try verify(phase.canCancel == [.searching, .assigned, .arrived].contains(phase),
                       "Passenger cancellation gate in \(phase)")
            for next in RidePhase.allCases {
                try verify(phase.permits(next) == allowed.contains(next), "Transition \(phase) → \(next)")
            }
        }
        guard let start = active.phaseChangedAt else { throw CheckFailure("No pickup time") }
        let pickup = start.addingTimeInterval(Double(active.request.quote.pickupMinutes) * 60)
        try verify(active.estimatedArrival(demo: true, duration: nil) == pickup, "Pickup ETA")
        try verify(active.estimatedArrival(demo: false, duration: nil) == nil, "Live ETA is never invented")
        var riding = active
        riding.phase = .inProgress
        try verify(riding.estimatedArrival(demo: true, duration: 215) == start.addingTimeInterval(215), "Trip ETA")
        for duration: Double in [-10, 0, .infinity, .nan, 86_401] {
            try verify(riding.estimatedArrival(demo: true, duration: duration) == nil, "Invalid duration")
        }
        var arrived = active
        arrived.phase = .arrived
        try verify(arrived.estimatedArrival(demo: true, duration: 300) == nil, "Waiting has no countdown")
        try verify(active.accepts(riding) && !riding.accepts(active), "Allow forward skips, reject rollback")
        let point = active.request.draft.pickup.point
        let estimate = start.addingTimeInterval(160)
        let sample = RideTelemetry(recordedAt: start, point: point, estimatedArrival: estimate)
        try verify(sample.freshPoint(at: start.addingTimeInterval(-1)) == nil, "Future telemetry")
        try verify(sample.freshPoint(at: start) == point, "Fresh telemetry")
        try verify(sample.freshPoint(at: start.addingTimeInterval(89)) == point, "Location before expiry")
        try verify(sample.freshPoint(at: start.addingTimeInterval(90)) == nil, "Stale location suppressed")
        let invalid = RideTelemetry(recordedAt: start, point: GeoPoint(latitude: 100, longitude: 0),
                                    estimatedArrival: nil)
        try verify(invalid.freshPoint(at: start) == nil, "Invalid telemetry point")
        var observed = active
        observed.telemetry = sample
        try verify(observed.estimatedArrival(demo: false, duration: nil) == estimate, "Provider ETA")
        var oldPickup = observed
        oldPickup.phase = .inProgress
        oldPickup.phaseChangedAt = start.addingTimeInterval(30)
        try verify(oldPickup.estimatedArrival(demo: false, duration: nil) == nil, "Pickup ETA cannot carry into a later phase")
        var latest = observed
        latest.telemetry = RideTelemetry(recordedAt: start.addingTimeInterval(1), point: point, estimatedArrival: nil)
        try verify(observed.accepts(latest) && !latest.accepts(observed), "Telemetry freshness order")
        let other = Ride(id: UUID(), request: active.request, phase: active.phase, createdAt: start)
        try verify(!active.accepts(other), "Reject wrong ride ID")
        let changed = BookingRequest(idempotencyKey: UUID(), draft: active.request.draft, quote: active.request.quote,
                                     payment: .demoCard, preferences: [])
        let wrong = Ride(id: active.id, request: changed, phase: .arrived, createdAt: start)
        try verify(!active.accepts(wrong), "Reject another booking payload")
    }

    func activities(_ ride: Ride) throws {
        let now = ride.phaseChangedAt ?? ride.createdAt
        let eta = now.addingTimeInterval(240)
        let snapshot = RideActivitySnapshot(ride: ride, demo: true, language: "ar", eta: eta, verified: now)
        let live = RideActivitySnapshot(ride: ride, demo: false, language: "ru", eta: eta, verified: now)
        try verify(snapshot.deadline == eta, "Activity cannot outlive the assigned ETA without turning stale")
        try verify(live.deadline == now.addingTimeInterval(120), "Live status expiry")
        try verify(snapshot.state.language == "ar" && snapshot.state.phase == "assigned", "Activity content")
        let encoded = try JSONEncoder().encode(snapshot.state)
        let data = try JSONSerialization.jsonObject(with: encoded) as? [String: Any]
        try verify(Set(data?.keys.map { $0 } ?? []) == Set(["eta", "phase", "fare", "language"]), "Private keys excluded")
        try verify(encoded.count < 1024, "Activity payload budget")
        let attributes = RideActivityAttributes(rideID: ride.id, isDemo: true)
        try verify(attributes.rideURL.flatMap { RideLink.id(from: $0) } == ride.id, "Widget URL round trip")
        let current = RideActivityPlan.Existing(id: "A", rideID: ride.id)
        let duplicate = RideActivityPlan.Existing(id: "B", rideID: ride.id)
        let stale = RideActivityPlan.Existing(id: "C", rideID: UUID())
        let all = [current, stale, duplicate]
        func plan(_ enabled: Bool = true, foreground: Bool = true, previous: String? = nil,
                  activities: [RideActivityPlan.Existing] = []) -> RideActivityPlan {
            RideActivityPlan(snapshot: snapshot, allowed: enabled, foreground: foreground,
                             requested: previous, existing: activities)
        }
        try verify(plan().action == .start, "Start in foreground")
        try verify(plan(foreground: false).action == .none, "No background start")
        try verify(plan(previous: ride.id.uuidString).action == .none, "Respect user dismissal")
        try verify(plan(false, activities: all).retire == ["A","C","B"], "Opt-out cleanup")
        try verify(plan(false, activities: all).action == .none, "No request when disabled")
        let updated = plan(foreground: false, activities: all)
        try verify(updated.keep == "A" && updated.retire == ["C","B"], "One activity per order")
        try verify(updated.action == .synchronize, "Already running activity may be updated")
        try verify(plan(previous: UUID().uuidString, activities: [stale]).action == .start, "Start the next ride")
        let clear = RideActivityPlan(snapshot: nil, allowed: true, foreground: true, requested: nil, existing: all)
        try verify(clear.retire.count == 3 && clear.keep == nil && clear.action == .none, "Remove orphaned activities")
        for phase in [RidePhase.completed, .cancelled] {
            var ended = ride
            ended.phase = phase
            let end = RideActivitySnapshot(ride: ended, demo: true, language: "ru", eta: eta, verified: now)
            try verify(end.state.eta == nil && end.deadline == nil, "Terminal state removes ETA")
            let finish = RideActivityPlan(snapshot: end, allowed: true, foreground: true, requested: nil, existing: all)
            try verify(finish.action == .finish && finish.keep == "A", "Finish existing activity")
            let none = RideActivityPlan(snapshot: end, allowed: true, foreground: true, requested: nil, existing: [])
            try verify(none.action == .none, "Terminal orders never start an activity")
        }
    }

    func links(_ id: UUID) throws {
        let token = id.uuidString
        for good in ["spector://ride/\(token)", "SPECTOR://RIDE/\(token.lowercased())"] {
            guard let url = URL(string: good) else { throw CheckFailure("Malformed valid link") }
            try verify(RideLink.id(from: url) == id, "Ride link round trip")
        }
        for bad in ["https://ride/\(token)", "spector://settings/\(token)", "spector://ride/not-a-uuid",
                    "spector://ride/\(token)/", "spector://ride/\(token)?edit=1", "spector://ride/\(token)#fragment",
                    "spector://name@ride/\(token)", "spector://ride:88/\(token)", "spector://ride//\(token)"] {
            guard let url = URL(string: bad) else { throw CheckFailure("Fixture URL could not be constructed") }
            try verify(RideLink.id(from: url) == nil, "Reject malformed ride link \(bad)")
        }
    }
}

@main private struct CoreChecks {
    static func main() async {
        do {
            let checks = Checks()
            let directory = FileManager.default.temporaryDirectory
                .appendingPathComponent("spector-checks-\(UUID().uuidString)", isDirectory: true)
            defer { try? FileManager.default.removeItem(at: directory) }
            let archive = ActiveRideArchive(file: directory.appendingPathComponent("session/active.json"))
            try checks.routeEdits()
            let assigned = try await checks.lifecycle(archive: archive)
            try checks.archiveChecks(assigned, archive: archive)
            try checks.updates(assigned)
            try checks.links(assigned.id)
            try checks.activities(assigned)
            print("PASS: \(checks.count) Swift assertions for route, booking, recovery, lifecycle, telemetry, ETA, links and activity policy")
        } catch {
            FileHandle.standardError.write(Data("FAIL: \(error)\n".utf8))
            exit(1)
        }
    }
}
