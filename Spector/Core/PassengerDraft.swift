import Foundation

/// Pre-authentication selection only. No passenger session, ride, offer or order ID.
struct PassengerDraft: Sendable {
    static let classes: [FareClass] = [.comfort, .business, .standard, .xl]
    private(set) var journey = AtlasJourney()
    private(set) var fare: FareClass = .comfort
    private(set) var editing = false

    enum Next: Equatable { case destination, pickup, separate, access }
    var next: Next {
        guard journey.end != nil else { return .destination }
        guard journey.start != nil else { return .pickup }
        return journey.problem == .tooClose ? .separate : .access
    }

    var intent: AtlasTaxiIntent? {
        guard editing, next == .access else { return nil }
        return AtlasTaxiIntent(journey, preferredFare: fare)
    }

    mutating func choose(_ value: FareClass) {
        guard Self.classes.contains(value) else { return }
        fare = value
    }

    mutating func edit() { editing = true }

    mutating func set(_ side: AtlasJourney.Side, stop: AtlasStop) {
        journey.set(side, stop)
        editing = true
    }

    mutating func importStops(_ intent: AtlasTaxiIntent) {
        journey = AtlasJourney()
        if let start = intent.origin { journey.set(.start, start) }
        set(.end, stop: intent.destination)
        if let value = intent.preferredFare { choose(value) }
    }

    mutating func reverse() {
        guard journey.start != nil, journey.end != nil else { return }
        journey.reverse()
    }

    mutating func back() {
        if journey.end != nil { journey.remove(.end) }
        editing = false
    }

    mutating func retry() { journey.refresh() }

    @discardableResult
    mutating func finish(_ result: Result<AtlasRoutePlan, Error>, revision: UUID) -> Bool {
        journey.finish(result, for: revision)
    }
}
