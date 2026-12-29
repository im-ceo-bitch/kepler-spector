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

    func localRecords(_ example: Ride, file: URL) throws {
        var closed = example
        closed.phase = .completed
        closed.telemetry = nil
        closed.assignment = nil
        closed.serverRevision = nil
        var remote = closed
        remote.serverRevision = 3
        let archive = PassengerLocalArchive(file: file)
        let local = PassengerLocalData(savedPlaces: [.kingdom], history: [closed])
        try archive.save(local, connected: false)
        let restored = try archive.load(connected: false)
        try verify(restored == local, "Local records round trip")
        try verify(PassengerLocalData.merge([], [closed, remote], connected: true) == [remote], "History scope isolation")
        try verify(PassengerLocalData.merge([], [example], connected: false).isEmpty, "No active rides in history")
        try verify(HistoryFilter.all.includes(.completed) && !HistoryFilter.completed.includes(.cancelled), "History filtering")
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

    func presentationChecks(_ ride: Ride) throws {
        let now = Date()
        try verify(ConfirmationAction.resolve(status: .expired, busy: false, recoveryRequired: false,
            recovering: false, routeUnavailable: false, quoteLoading: false, routeLoading: false,
            canBook: true, draftValid: true) == .showReplacement, "Expired review needs separate new offer review")
        try verify(ConfirmationAction.resolve(status: .ready, busy: false, recoveryRequired: true,
            recovering: false, routeUnavailable: false, quoteLoading: false, routeLoading: false,
            canBook: true, draftValid: true) == .recover, "Ambiguous submission checks status")
        try verify(CheckoutAction.resolve(hasDestination: true, pickupConfirmed: true, connected: true,
            busy: false, quoteLoading: false, routeLoading: true, routeUnavailable: false,
            recoveryRequired: false, recovering: false, ready: true, canBook: true,
            validDraft: true) == .waiting, "Route not yet validated")
        try verify(RideStatusFreshness.resolve(connected: true, confirmedAt: now.addingTimeInterval(-120),
            failed: false, now: now) == .stale, "Freshness boundary")
        let intent = RideCancellationIntent(ride)
        try verify(intent.permits(ride, freshness: .current, busy: false), "Current assigned ride may cancel")
        try verify(!intent.permits(ride, freshness: .stale, busy: false), "Stale ride cannot cancel")
        var started = ride
        started.phase = .inProgress
        try verify(!intent.permits(started, freshness: .current, busy: false), "Ride has started")
    }

    func homeCatalog() throws {
        let draft = TripDraft(destination: nil)
        let expected: [(HomeCategory, String, FareClass?)] = [
            (.comfort, "comfort", .comfort), (.business, "business", .business),
            (.xl, "xl", .xl), (.airport, "airport", nil),
            (.standard, "standard", .standard), (.electric, "electric", .electric)
        ]
        try verify(HomeCategory.allCases == expected.map { $0.0 }, "Home photo order")
        for (index, entry) in expected.enumerated() {
            let (category, name, fare) = entry
            try verify(category.column == index % 2 && category.row == index / 2, "Photo grid \(name)")
            try verify(category.identifier == name && category.titleKey == "home.category." + name, "Card ID \(name)")
            try verify(category.fare == fare, "Class mapping \(name)")
            let place: RidePlace = category == .airport ? .airport : .kafd
            let result = try HomeChoice(place: place, category: category).resolve(in: draft, selected: .business)
            try verify(result.fare == (fare ?? .business), "Selected class \(name)")
            try verify(result.draft.destination == place && result.draft.pickup == .olaya && result.draft.isValid,
                       "Valid route from \(name)")
        }
        let search = try HomeChoice(place: .kingdom).resolve(in: draft, selected: .electric)
        try verify(search.fare == .electric, "Search preserves selected class")
        let unconfirmed = try HomeChoice(place: .olaya).resolve(in: draft, selected: .standard, pickupConfirmed: false)
        try verify(!unconfirmed.draft.isValid && unconfirmed.draft.destination == .olaya,
                   "Allow B at the initial map center before A is chosen, without making it bookable")
        let projected = RidePlace(name: "Same pin", point: .init(latitude: draft.pickup.point.latitude.nextUp,
                                                                 longitude: draft.pickup.point.longitude.nextDown))
        try verify(!TripDraft(pickup: projected, destination: .olaya).isValid, "Round trips cannot manufacture two stops")
        do {
            _ = try unconfirmed.draft.editing(.pickup, place: projected)
            throw CheckFailure("A equals B after a map projection")
        } catch let error as DraftEditError {
            try verify(error == .duplicatePoint, "Validate both endpoints when A is confirmed")
        }
        try verify(!TripDraft(stops: [projected]).isValid, "Draft edits and restored stops share projection tolerance")
        let distinct = try unconfirmed.draft.editing(.pickup, place: .kingdom)
        try verify(distinct.isValid && distinct.destination == .olaya, "Complete destination-first draft")
        let failures: [(TripDraft, RidePlace, DraftEditError)] = [
            (draft, .olaya, .duplicatePoint),
            (draft, RidePlace(name: "  \n", point: RidePlace.kafd.point), .invalidPoint),
            (draft, RidePlace(name: "Outside", point: .init(latitude: 91, longitude: 1)), .invalidPoint),
            (TripDraft(), .airport, .unavailable),
            (TripDraft(destination: nil, stops: [.kingdom]), .kafd, .unavailable)
        ]
        for (source, place, reason) in failures {
            let original = source
            do {
                _ = try HomeChoice(place: place, category: .xl).resolve(in: source, selected: .comfort)
                throw CheckFailure("Invalid home selection accepted")
            } catch let error as DraftEditError {
                try verify(error == reason && original == source, "Reject home selection atomically")
            }
        }
        try verify(draft.destination == nil && draft.stops.isEmpty, "Resolver leaves initial route intact")
        for width: CGFloat in [300, 320, 375, 393, 430] {
            let normal = HomeGridLayout(width: width, height: 520, enlarged: false)
            let large = HomeGridLayout(width: width, height: 520, enlarged: true)
            let small = HomeGridLayout(width: width, height: 215, enlarged: false)
            try verify(normal.columns == (width < 315 ? 1 : 2), "Column count at \(width)")
            try verify(large.columns == 1 && large.tileHeight >= 154, "Large text at \(width)")
            try verify(small.tileHeight > 0 && small.tileHeight <= normal.tileHeight, "Short sheet at \(width)")
            if normal.columns == 2 {
                try verify(144 + normal.tileHeight * 2 + HomeGridLayout.gap <= 520, "Two visible rows at \(width)")
            }
        }
        for (width, height, header) in [(375, 380, 144), (393, 475, 144), (402, 487, 153), (430, 533, 144)] {
            let grid = HomeGridLayout(width: CGFloat(width), height: CGFloat(height),
                                      enlarged: false, header: CGFloat(header))
            let bottom = CGFloat(header) + 2 * grid.tileHeight + HomeGridLayout.gap
            try verify(bottom <= CGFloat(height), "Second row fits at \(width)")
            try verify(bottom + HomeGridLayout.gap >= CGFloat(height), "Third row below fold at \(width)")
        }
    }

    func shortcuts(file: URL) async throws {
        let archive = ShortcutArchive(file: file)
        try verify(try await archive.load().isEmpty, "No shortcut file on first launch")
        var book = ShortcutBook()
        book[.home] = .kingdom
        book[.work] = .kafd
        try await archive.save(book)
        let restarted = ShortcutArchive(file: file)
        try verify(try await restarted.load() == book, "Both shortcuts survive restart")
        var bad = book
        bad[.work] = RidePlace(name: " ", point: RidePlace.airport.point)
        do {
            try await archive.save(bad)
            throw CheckFailure("Invalid shortcut accepted")
        } catch DraftEditError.invalidPoint {
            try verify(try await restarted.load() == book, "Invalid save preserved shortcuts")
        }
        book[.home] = nil
        try await archive.save(book)
        let remaining = try await restarted.load()
        try verify(remaining[.home] == nil && remaining[.work] == .kafd, "Remove only Home")
        book[.work] = nil
        try await archive.save(book)
        try verify(!FileManager.default.fileExists(atPath: file.path), "Remove last shortcut file")
        try verify(try await restarted.load().isEmpty, "Shortcuts empty after removal")
        let isolated = ShortcutArchive(file: nil)
        try await isolated.save(remaining)
        try verify(try await isolated.load() == remaining, "Isolated shortcut storage")
    }

    func plans(file: URL) async throws {
        let now = Date(timeIntervalSince1970: 1_700_000_001)
        let departure = TripPlan.suggestedDeparture(after: now)
        try verify((1800..<2100).contains(departure.timeIntervalSince(now)), "Half-hour lead time")
        try verify(departure.timeIntervalSince1970.truncatingRemainder(dividingBy: 300) == 0, "Five-minute boundary")
        let first = TripPlan(draft: TripDraft(destination: .airport), fare: .xl, departure: departure)
        let last = TripPlan(draft: TripDraft(), fare: .electric, departure: departure.addingTimeInterval(500))
        let archive = TripPlanArchive(file: file)
        try verify(try await archive.load().isEmpty, "No plans file on first launch")
        try verify(try await archive.save(last, now: now) == [last], "Save plan")
        try verify(try await archive.save(first, now: now) == [first, last], "Departure order")
        let restarted = TripPlanArchive(file: file)
        try verify(try await restarted.load() == [first, last], "Plans survive restart")
        var changed = first
        changed.fare = .business
        changed.departure = last.departure.addingTimeInterval(500)
        try verify(try await archive.save(changed, now: now) == [last, changed], "Edit replaces and reorders")
        for reason in [TripPlanError.invalidRoute, .invalidTime] {
            var invalid = changed
            if reason == .invalidTime { invalid.departure = now }
            else { invalid.draft.destination = nil }
            do {
                _ = try await archive.save(invalid, now: now)
                throw CheckFailure("Invalid plan accepted")
            } catch let error as TripPlanError {
                try verify(error == reason, "Plan validation")
                try verify(try await restarted.load() == [last, changed], "Rejected edit preserved plans")
            }
        }
        try verify(try await archive.remove(id: first.id) == [last], "Delete only selected plan")
        try verify(try await archive.remove(id: last.id).isEmpty, "Delete last plan")
        try verify(!FileManager.default.fileExists(atPath: file.path), "Empty plans file removed")
        try verify(try await restarted.load().isEmpty, "Missing plans after removal")
        let corrupt = try JSONEncoder().encode([first, first])
        try corrupt.write(to: file)
        do {
            _ = try await archive.save(last, now: now)
            throw CheckFailure("Duplicate IDs silently overwritten")
        } catch TripPlanError.unreadable {
            try verify(try Data(contentsOf: file) == corrupt, "Corrupt archive preserved")
        }
    }

    func fareCatalog() async throws {
        let service = DemoRideService()
        let draft = TripDraft(destination: .airport)
        let offers = try await service.quotes(for: draft)
        try verify(offers.map(\.fare) == FareClass.demoFares, "Each fare can be quoted for the airport")
        try verify(offers.map(\.fare.title) == ["Standard", "Comfort", "Business", "XL", "Electric"], "Class titles")
        try verify(offers.map(\.fare.seatCount) == [4, 4, 4, 6, 4], "Passenger capacities")
        try verify(offers.map(\.total.minorUnits) == [1800, 2400, 3900, 3200, 2700], "Sandbox totals")
        try verify(offers.map(\.pickupMinutes) == [3, 4, 5, 6, 7], "Pickup times per class")
        try verify(Set(offers.map(\.fare.image)).count == offers.count, "Separate class artwork")
        try verify(Set(offers.map(\.id)).count == offers.count, "Separate quote identities")
        let stopped = try draft.editing(.appendStop, place: .kafd)
        let revised = try await service.quotes(for: stopped)
        try verify(revised.map(\.total.minorUnits) == offers.map { $0.total.minorUnits + 500 }, "Per-class stop cost")
        let previews = DemoRideService.sampleQuotes(for: draft, expiresAt: Date().addingTimeInterval(300))
        for preview in previews {
            try await rejects(.incorrectQuote, "Preview-only \(preview.fare.title) quote") {
                try await service.book(.init(idempotencyKey: UUID(), draft: draft, quote: preview,
                                             payment: .cash, preferences: []))
            }
        }
        for quote in offers {
            let review = BookingReview(draft: draft, quote: quote, payment: .cash, preferences: [.luggage], route: nil)
            let ride = try await service.book(review.request(idempotencyKey: UUID()))
            let assigned = try await service.advance(id: ride.id)
            let fare = quote.fare
            try verify(assigned.assignment?.vehicle == "Spector \(fare.title)", "Matched vehicle for \(fare.title)")
            try verify(assigned.request.quote == quote, "Assigned quote unchanged for \(fare.title)")
            let restored = try JSONDecoder().decode(Ride.self, from: JSONEncoder().encode(assigned))
            try verify(restored == assigned, "Saved \(fare.title) ride round-trip")
            let status = RideActivitySnapshot(ride: assigned, demo: true, language: "ru", eta: nil, verified: Date())
            try verify(status.state.fare == fare.title, "Activity presents \(fare.title)")
            let cancelled = try await service.cancel(id: ride.id)
            try verify(cancelled.phase == .cancelled, "Cancelled \(fare.title) ride")
        }
    }

    func lifecycle(archive: ActiveRideArchive) async throws -> Ride {
        let empty = DemoRideService(archive: archive)
        try verify(try await empty.recoverActiveRide() == nil, "Empty start")
        try await rejects(.invalidRoute, "Missing destination") {
            try await empty.quotes(for: TripDraft(destination: nil))
        }
        let draft = try TripDraft().editing(.appendStop, place: .kafd)
        let quotes = try await empty.quotes(for: draft)
        try verify(quotes.map(\.fare) == [.standard, .comfort, .business, .xl, .electric], "Published fare order")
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
        try verify(sample.freshPoint(at: start.addingTimeInterval(29)) == point, "Location before expiry")
        try verify(sample.freshPoint(at: start.addingTimeInterval(30)) == nil, "Stale location suppressed")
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

    @MainActor
    func passengerAddresses() async throws {
        // Contract samples only. No network or operator credentials.
        let origin = try PassengerOrigin("https://passenger.invalid")
        let graph = String(repeating: "a", count: 64)
        let gazetteer = String(repeating: "b", count: 64)
        let point = GeoPoint(latitude: 24.7, longitude: 46.67)
        let manifest = SpectorMapRelease.Manifest(schema_version: 1, graph_sha256: graph, gazetteer_sha256: gazetteer,
            bounds: [46.6, 24.6, 46.8, 24.8], min_zoom: 6, max_zoom: 16, source: .init(attribution: "Synthetic"))
        let release = SpectorMapRelease(version: graph, manifest: manifest, tilejson: origin.endpoint("/tiles"),
            style_ar: origin.endpoint("/ar"), style_en: origin.endpoint("/en"), labels_available: false)
        typealias Fields = PassengerAddressFields
        let fields = Fields(city: "الرياض", district: "العليا", street: "شارع أ", buildingNumber: "٧۰٥٤")
        let sparse = Fields(street: "  Example Street ", buildingNumber: " ٢٩ ")
        let body = try MobileMapService.SearchBody.exact(sparse, near: point, language: "ru", release: release)
        let encoded = try JSONSerialization.jsonObject(with: JSONEncoder().encode(body)) as? [String: Any]
        let filter = encoded?["structured_address"] as? [String: String]
        try verify(filter == ["street": "Example Street", "building_number": "٢٩"], "Omit empty address fields")
        try verify(body.query.isEmpty && body.fuzzy == false && body.category == nil, "Structured search never broadens")
        try verify(body.language == "en" && body.near.point == point, "Structured search uses release language and bias")
        try verify(Fields.key("مَــكَّة، أَجْيَاد ١٢۳٤") == "مكه اجياد 1234", "Backend Arabic normalization parity")
        try verify(Fields.key("Oʻzbekiston") == Fields.key("O’zbekiston"), "Normalize Uzbek apostrophes")
        try verify(fields.validationError(country: "SA") == nil, "Arabic and Persian building digits")
        for invalid in ["12/", "12 3", "１２!", "-1", "12a", "12345678901234567"] {
            try verify(Fields(buildingNumber: invalid).validationError(country: "SA") != nil, "No malformed Saudi house")
        }
        for suffix in ["37a", "37А", "37Ғ", "٣٧б"] {
            try verify(Fields(buildingNumber: suffix).validationError(country: "UZ") == nil, "UZ single-letter suffix")
        }
        for invalid in ["37/1", "37aa", "37 а", "a"] {
            try verify(Fields(buildingNumber: invalid).validationError(country: "UZ") != nil, "Never strip malformed suffix")
        }
        try await rejects(.invalidRoute, "Empty structured request") {
            try MobileMapService.SearchBody.exact(.init(), near: point, language: "en", release: release)
        }
        try await rejects(.invalidRoute, "Structured search outside coverage") {
            try MobileMapService.SearchBody.exact(fields, near: .init(latitude: 0, longitude: 0), language: "en", release: release)
        }
        func search(_ hits: [[String: Any]], fields: Fields?, language: String = "ar") throws -> PassengerSearchResult {
            let data = try JSONSerialization.data(withJSONObject: [
                "graph_sha256": graph, "gazetteer_sha256": gazetteer, "status": "ok", "hits": hits,
                "shortlist_truncated": false, "ambiguous": false])
            let value = try JSONDecoder().decode(MobileMapService.SearchResult.self, from: data)
            return try MobileMapService.checkedSearch(value, release: release, language: language, fields: fields)
        }
        func hit(_ id: String, _ number: String, district: String = "العليا",
                 kind: String = "mapped_address") -> [String: Any] {
            ["id": id, "coordinate": ["lat": 24.7, "lon": 46.67], "label": "Sample",
             "address_verified": false, "category": "address", "match_kind": kind,
             "address": ["building_number": number, "street": "شارع ا", "city": "الرياض",
                         "district": district, "full": " ", "postcode": "12345"]]
        }
        let results = try search([hit("way:1", "7054"), hit("node:2", "7054"), hit("node:3", "70540"),
                                  hit("node:4", "7054A"), hit("node:5", "7054", district: "elsewhere"),
                                  hit("node:6", "7054", kind: "approximate"), hit("node:7", "7054/")], fields: fields)
        try verify(results.places.compactMap(\.sourceID) == ["way:1", "node:2"], "Reject partial, suffix and nearby hits")
        guard let first = results.places.first else { throw CheckFailure("No exact match") }
        try verify(first.sourceGazetteer == gazetteer && first.addressVerified == false, "Mapped address keeps provenance")
        try verify(first.point == point && first.nearbyDistance == nil, "Search preserves actual hit coordinate")
        try verify(first.detail.contains("الرياض") && first.detail.contains("العليا") && first.detail.contains("شارع ا"),
                   "Blank full address doesn't mask structured fields")
        try verify(first.detail.hasPrefix("\u{2068}7054\u{2069}، "), "Arabic layout isolates Latin digits")
        try verify(results.contextKeys[first.id] == "address.mapped", "Mapped address shown distinctly")
        let ordinary = try search([hit("way:8", "70540", kind: "approximate")], fields: nil, language: "ru")
        try verify(ordinary.contextKeys.values.first == "address.approximate", "Free-text approximate matches stay explicit")
        let suffix = try search([hit("node:9", "37"), hit("node:10", "37a"), hit("node:11", "370")],
                                fields: Fields(buildingNumber: "٣٧A"))
        try verify(suffix.places.compactMap(\.sourceID) == ["node:10"], "House suffix remains part of the identity")
        func reverse(_ distance: Double?, lat: Double = 24.7, gazetteerID: String? = nil) throws -> RidePlace {
            var json: [String: Any] = ["graph_sha256": graph, "coordinate": ["lat": lat, "lon": 46.67],
                                       "label": "Nearby cafe", "address_verified": false]
            if let distance { json["nearby_distance_m"] = distance }
            if let gazetteerID { json["gazetteer_sha256"] = gazetteerID }
            let value = try JSONDecoder().decode(MobileMapService.ReverseResult.self,
                                                 from: JSONSerialization.data(withJSONObject: json))
            return try MobileMapService.checkedReverse(value, at: point, release: release)
        }
        let pin = try reverse(0)
        try verify(pin.name.contains("24.70000") && pin.name.contains("46.67000") && pin.point == point,
                   "Reverse lookup preserves requested coordinates")
        try verify(pin.sourceID == nil && pin.addressVerified == false && pin.detail == "Nearby cafe"
                   && pin.nearbyDistance == 0, "Nearby landmark never becomes the selected house")
        try verify(try reverse(nil).detail.isEmpty, "No unqualified landmark without distance")
        try await rejects(.conflict, "Reject shifted pin") { try reverse(15, lat: 24.701) }
        try await rejects(.conflict, "Reject negative distance") { try reverse(-1) }
        try await rejects(.conflict, "Reject stale gazetteer") { try reverse(10, gazetteerID: graph) }
    }

    @MainActor
    func journeyBatch() async throws {
        let draft = TripDraft(
            pickup: RidePlace(name: "A", point: .init(latitude: 24.70, longitude: 46.6702)),
            destination: RidePlace(name: "B", point: .init(latitude: 24.70, longitude: 46.6708)))
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let id = UUID()
        func offer(_ fare: FareClass, _ seconds: Double, _ ttl: Double) -> FareQuote {
            FareQuote(id: UUID(), fare: fare, total: .init(minorUnits: 1200, currency: "SAR"),
                      pickupMinutes: 0, expiresAt: now.addingTimeInterval(ttl),
                      serverDistanceMeters: 61, serverDrivingSeconds: seconds)
        }
        let fastExpiry = offer(.standard, 21, 10), long = offer(.comfort, 21, 120)
        do {
            _ = try await JourneyEstimate.fetch(id: id, draft: draft, supported: [.standard, .comfort],
                isCurrent: { true }, route: { input in
                    RouteSummary(coordinates: input.places.map(\.point), distanceMeters: 450, durationSeconds: 35)
                }, quotes: { _ in
                    throw CheckFailure("An incomplete road must not request prices")
                }, now: { now })
            throw CheckFailure("Accepted a 60 metre chord for a 450 metre path")
        } catch let failure as JourneyEstimate.RouteFailure {
            try verify(failure.reason == .invalidRoute, "No prices for a shortcut through a missing bend")
        }
        var routes = 0, batches = 0
        let result = try await JourneyEstimate.fetch(id: id, draft: draft, supported: [.standard, .comfort],
            isCurrent: { true }, route: { input in
                routes += 1
                return RouteSummary(coordinates: input.places.map(\.point), distanceMeters: 60.716,
                                    durationSeconds: routes == 1 ? 4 : 21)
            }, quotes: { _ in
                batches += 1
                return [fastExpiry, long]
            }, now: { now })
        try verify(routes == 2 && batches == 1, "Traffic refresh reads geometry once, never creates extra offers")
        try verify(result.route?.durationSeconds == 21, "Matched fare and preview duration")
        try verify(result.deadline == fastExpiry.expiresAt, "Earliest fare expiry")
        let pruned = result.removingExpired(at: fastExpiry.expiresAt)
        try verify(pruned?.offers == [long] && pruned?.id == id, "Independent offer lifetimes")
        try verify(pruned?.removingExpired(at: long.expiresAt) == nil, "Last expiry clears batch")
        let review = BookingReview(draft: draft, quote: long, payment: .cash, preferences: [],
                                   route: long.quotedRouteMetrics, estimateID: id)
        let replacement = BookingReviewStatus.validate(review: review, draft: draft, quote: long,
            quoteDraft: draft, payment: .cash, preferences: [], rideExists: false,
            busy: false, refreshing: false, now: now, estimateID: UUID())
        try verify(replacement == .changed, "A replacement calculation needs its own review")
        for offers in [[fastExpiry, fastExpiry], [fastExpiry, offer(.comfort, 4, 120)], [long], []] {
            do {
                try JourneyEstimate.validate(offers, supported: [.standard, .comfort])
                throw CheckFailure("Malformed offer batch accepted")
            } catch let error as RideError {
                try verify(error == .incorrectQuote, "Contradictory offer batch rejected")
            }
        }
    }

    func mobileEvidence(_ assigned: Ride) throws {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        var live = assigned
        live.serverRevision = 12
        live.phaseChangedAt = now
        live.telemetry = RideTelemetry(recordedAt: now, point: live.request.draft.pickup.point, estimatedArrival: nil)
        let fields: [String: Any] = ["trip_id": live.id.uuidString, "trip_revision": 12,
            "state": "assigned", "queue_elapsed_ms": 0, "live_status": "estimated",
            "live_leg": "pickup", "live_basis": "mixed",
            "live_evaluated_at_ms": 1800000000000, "live_arrival_at_ms": 1800000060000]
        func decode(_ overrides: [String: Any]) throws -> PassengerETA {
            try JSONDecoder().decode(PassengerETA.self,
                from: JSONSerialization.data(withJSONObject: fields.merging(overrides) { _, new in new }))
        }
        let eta = try decode([:])
        try verify(eta.liveArrival(for: live, at: now) == now.addingTimeInterval(60), "Matching ETA")
        try verify(live.remoteArrival(decision: eta, at: now) == nil, "No unbound forecast when the fix has none")
        try vehicleDisplay(live, now: now)
        let intent = RideCancellationIntent(live)
        var replaced = live
        replaced.serverRevision = 14
        try verify(!intent.permits(replaced, freshness: .current, busy: false), "New vehicle revision needs a new cancellation review")
        try verify(live.accepts(replaced) && !replaced.accepts(live), "Remote revision never decreases")
        guard let newer = RideCheckpoint(replaced), let originalCheckpoint = RideCheckpoint(live) else { throw RideError.conflict }
        let checkpoint = try JSONDecoder().decode(RideCheckpoint.self, from: JSONEncoder().encode(newer))
        try verify(!checkpoint.permits(originalCheckpoint), "Restart cannot lower the known revision")
        try verify(RideSyncPolicy.delay(phase: .assigned, failures: 0) == 3, "Pickup observation interval")
        try verify(RideSyncPolicy.delay(phase: nil, failures: Int.max) == 30, "Recovery delay is bounded")
        try verify(eta.liveArrival(for: live, at: now.addingTimeInterval(30)) == nil, "ETA expires with GPS")
        for mismatch: [String: Any] in [["trip_revision": 11], ["trip_id": UUID().uuidString],
            ["state": "arrived"], ["live_status": "no_route"], ["live_leg": "passenger"],
            ["live_evaluated_at_ms": 1800000000001], ["live_arrival_at_ms": 1799999999999]] {
            let invalid = try decode(mismatch)
            try verify(invalid.liveArrival(for: live, at: now) == nil, "Reject inconsistent ETA")
        }
        live.telemetry = .init(recordedAt: now, point: live.request.draft.pickup.point,
                               estimatedArrival: now.addingTimeInterval(20))
        try verify(live.remoteArrival(decision: nil, at: now) == now.addingTimeInterval(20), "Fresh telemetry ETA")
        try verify(live.remoteArrival(decision: eta, at: now) == now.addingTimeInterval(20), "The forecast bound to the position wins")
        try verify(live.remoteArrival(decision: nil, at: now.addingTimeInterval(20)) == nil, "Past telemetry ETA hidden")
        let refused = try decode(["live_status": "no_route"])
        try verify(live.remoteArrival(decision: refused, at: now) == nil, "Negative decision suppresses older estimate")
        let elapsed = try decode(["live_arrival_at_ms": 1800000001000])
        try verify(live.remoteArrival(decision: elapsed, at: now.addingTimeInterval(1)) == nil, "Elapsed forecast hidden")
        let activity = RideActivitySnapshot(ride: live, demo: true, language: "ar",
            eta: now.addingTimeInterval(60), verified: now, remote: true)
        try verify(activity.deadline == now.addingTimeInterval(30), "Remote activity must expire with GPS")
        let context = try JSONDecoder().decode(PassengerContext.self, from: Data("""
        {"evaluated_at_ms":1800000000000,"nearby_available":12,"radius_m":3000,
        "count_capped":true,"demand":null,"facilities":[{"kind":"airport_queue","label":"T1","waiting":null}]}
        """.utf8))
        try verify(context.current(at: now) && context.demand == nil, "No invented demand")
        try verify(!context.current(at: now.addingTimeInterval(30)), "Expired supply")
        try verify(!context.current(at: now.addingTimeInterval(-1)), "Future supply")
        try verify(FareClass.premium.serverCode == "premium" && !FareClass.demoFares.contains(.premium), "Premium is server-only")
        try verify(FareClass.electric.serverCode == nil && FareClass.standard.serverCode == "economy", "Explicit tariff mapping")
        let original = try JSONSerialization.jsonObject(with: JSONEncoder().encode(RidePlace.olaya)) as? [String: Any]
        let legacy = original?.filter { ["id","name","detail","point"].contains($0.key) } ?? [:]
        let place = try JSONDecoder().decode(RidePlace.self, from: JSONSerialization.data(withJSONObject: legacy))
        try verify(place == RidePlace.olaya && place.pickupInfo == nil, "Legacy places remain readable")
    }

    func vehicleDisplay(_ assigned: Ride, now: Date) throws {
        var ride = assigned
        let epoch = UUID()
        let a = GeoPoint(latitude: 24.7, longitude: 46.65)
        let bend = GeoPoint(latitude: 24.7, longitude: 46.6502)
        let b = GeoPoint(latitude: 24.7002, longitude: 46.6502)
        let path = [a, bend, b]
        let next = now.addingTimeInterval(4)
        func position(_ point: GeoPoint, _ time: Date) throws -> VehicleObservation {
            ride.telemetry = .init(recordedAt: time, point: point, estimatedArrival: nil)
            guard let sample = VehicleObservation(ride: ride, epoch: epoch, now: time) else { throw RideError.noRide }
            return sample
        }
        var motion = VehicleMotion()
        let first = try position(a, now)
        _ = motion.update(first, route: path, now: now, uptime: 0, reduceMotion: false)
        let second = try position(b, next)
        let pickup = motion.update(second, route: path, now: next, uptime: 4, reduceMotion: false)
        try verify(pickup == b && !motion.animating, "No A–B movement before pickup")
        ride.phase = .inProgress
        motion = VehicleMotion()
        let start = try position(a, now)
        let end = try position(b, next)
        _ = motion.update(start, route: path, now: now, uptime: 0, reduceMotion: false)
        let from = motion.update(end, route: path, now: next, uptime: 4, reduceMotion: false)
        try verify(motion.animating && from == a, "Playback begins on the previous fix")
        let turning = motion.frame(now: next.addingTimeInterval(0.7), uptime: 4.7)
        try verify(turning?.latitude == a.latitude && turning != a, "Display follows the first leg")
        let onward = motion.frame(now: next.addingTimeInterval(2.1), uptime: 6.1)
        try verify(onward?.longitude == b.longitude && onward != b, "Display follows the second leg")
        let destination = motion.frame(now: next.addingTimeInterval(3), uptime: 7)
        try verify(destination == b && !motion.animating, "Final frame is exact")
        let expired = motion.frame(now: next.addingTimeInterval(30), uptime: 34)
        try verify(expired == nil, "Drop the marker at GPS expiry")
        let focus = PickupFraming(pickup: a, vehicle: b)
        try verify(focus?.zoom.isFinite == true, "Meeting point and car share a valid viewport")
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
            try checks.homeCatalog()
            try await checks.shortcuts(file: directory.appendingPathComponent("shortcuts/items.json"))
            try await checks.plans(file: directory.appendingPathComponent("plans/items.json"))
            try await checks.fareCatalog()
            let assigned = try await checks.lifecycle(archive: archive)
            try checks.archiveChecks(assigned, archive: archive)
            try await checks.passengerAddresses()
            try await checks.journeyBatch()
            try checks.mobileEvidence(assigned)
            try checks.updates(assigned)
            try checks.presentationChecks(assigned)
            try checks.localRecords(assigned, file: directory.appendingPathComponent("records/local.json"))
            try checks.links(assigned.id)
            try checks.activities(assigned)
            print("PASS: \(checks.count) Swift assertions for passenger addresses, home, shortcuts, local plans, route, booking, recovery, lifecycle, telemetry, ETA, links and activity policy")
        } catch {
            FileHandle.standardError.write(Data("FAIL: \(error)\n".utf8))
            exit(1)
        }
    }
}
