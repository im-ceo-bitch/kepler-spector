import Foundation
import XCTest
@testable import Spector

final class VehicleMotionTests: XCTestCase {
    private let origin = Date(timeIntervalSince1970: 1_800_000_000)
    private let tripID = UUID()
    private let epoch = UUID()

    // Synthetic metre offsets near Riyadh keep the turn and crossing cases
    // independent of any live road graph, location permission or display rate.
    private func point(_ east: Double, _ north: Double = 0) -> GeoPoint {
        GeoPoint(latitude: 24.7 + north / 111_195,
                 longitude: 46.7 + east / (111_195 * cos(24.7 * .pi / 180)))
    }

    private var straight: [GeoPoint] { [point(-25), point(90)] }
    private lazy var request = BookingRequest(
        idempotencyKey: UUID(),
        draft: TripDraft(pickup: RidePlace(name: "A", point: point(-25)),
                         destination: RidePlace(name: "B", point: point(90))),
        quote: FareQuote(id: UUID(), fare: .standard, total: .init(minorUnits: 1500, currency: "SAR"),
                         pickupMinutes: 0, expiresAt: origin.addingTimeInterval(120)),
        payment: .cash, preferences: [])

    private func ride(_ location: GeoPoint?, at seconds: Double, phase: RidePhase = .inProgress,
                      id: UUID? = nil, revision: Int? = 5) -> Ride {
        let telemetry = RideTelemetry(recordedAt: origin.addingTimeInterval(seconds), point: location,
                                      estimatedArrival: origin.addingTimeInterval(120))
        return Ride(id: id ?? tripID, request: request, phase: phase,
                    createdAt: origin.addingTimeInterval(-120), phaseChangedAt: origin.addingTimeInterval(-20),
                    telemetry: telemetry, serverRevision: revision)
    }

    private func observation(_ ride: Ride, at seconds: Double, session: UUID? = nil) -> VehicleObservation? {
        VehicleObservation(ride: ride, epoch: session ?? epoch, now: origin.addingTimeInterval(seconds))
    }

    @discardableResult
    private func send(_ ride: Ride, at seconds: Double, to motion: inout VehicleMotion,
                      route: [GeoPoint]? = nil, session: UUID? = nil, reduced: Bool = false) throws -> GeoPoint? {
        let sample = try XCTUnwrap(observation(ride, at: seconds, session: session))
        return motion.update(sample, route: route ?? straight, now: origin.addingTimeInterval(seconds),
                             uptime: 100 + seconds, reduceMotion: reduced)
    }

    private func frame(_ motion: inout VehicleMotion, at seconds: Double) -> GeoPoint? {
        motion.frame(now: origin.addingTimeInterval(seconds), uptime: 100 + seconds)
    }

    private func moving() throws -> VehicleMotion {
        var motion = VehicleMotion()
        try send(ride(point(0), at: 0), at: 0, to: &motion)
        try send(ride(point(40), at: 4), at: 4, to: &motion)
        XCTAssertTrue(motion.animating)
        return motion
    }

    func testOnlyVehiclePhasesExposeConfirmedObservations() throws {
        for phase in RidePhase.allCases {
            let value = observation(ride(point(8), at: 0, phase: phase), at: 0)
            if [.assigned, .arrived, .inProgress].contains(phase) {
                let sample = try XCTUnwrap(value)
                XCTAssertEqual(sample.rideID, tripID)
                XCTAssertEqual(sample.phase, phase)
                XCTAssertEqual(sample.revision, 5)
                XCTAssertEqual(sample.epoch, epoch)
                XCTAssertEqual(sample.recordedAt, origin)
                XCTAssertEqual(sample.point, point(8))
            } else {
                XCTAssertNil(value, phase.rawValue)
            }
        }
    }

    func testDemoAndInvalidServerRevisionsHaveNoRemoteMarker() {
        for revision: Int? in [nil, 0, -1] {
            XCTAssertNil(observation(ride(point(0), at: 0, revision: revision), at: 0))
        }
    }

    func testNoMarkerForMissingOrInvalidGPS() {
        var current = ride(nil, at: 0)
        XCTAssertNil(observation(current, at: 0))
        current.telemetry = nil
        XCTAssertNil(observation(current, at: 0))
        for location in [GeoPoint(latitude: .nan, longitude: 46), GeoPoint(latitude: 24, longitude: 181)] {
            XCTAssertNil(observation(ride(location, at: 0), at: 0))
        }
    }

    func testObservationRequiresCurrentPhaseAndUnexpiredTime() {
        XCTAssertNil(observation(ride(point(0), at: -20.001), at: 0))
        XCTAssertNotNil(observation(ride(point(0), at: -20), at: 0))
        let current = ride(point(0), at: 0)
        XCTAssertNil(observation(current, at: -0.001))
        XCTAssertNotNil(observation(current, at: 29.999))
        XCTAssertNil(observation(current, at: 30))
    }

    func testSingleMeasurementStaysStillDespiteFutureETA() throws {
        var motion = VehicleMotion()
        XCTAssertEqual(try send(ride(point(12), at: 0), at: 0, to: &motion), point(12))
        XCTAssertFalse(motion.animating)
        XCTAssertEqual(frame(&motion, at: 10), point(12))
    }

    func testMovementIsBoundedByTheTwoMeasuredPositions() throws {
        var motion = try moving()
        var previous = point(0).longitude
        for seconds in [4.6, 4.8, 5, 5.5, 6, 7] {
            let sample = try XCTUnwrap(frame(&motion, at: seconds))
            XCTAssertEqual(sample.latitude, point(0).latitude, accuracy: 1e-8)
            XCTAssertGreaterThanOrEqual(sample.longitude, previous)
            XCTAssertLessThanOrEqual(sample.longitude, point(40).longitude)
            if seconds == 4.6 {
                XCTAssertGreaterThan(sample.longitude, point(0).longitude)
                XCTAssertLessThan(sample.longitude, point(40).longitude)
            }
            previous = sample.longitude
        }
        XCTAssertFalse(motion.animating)
        XCTAssertEqual(frame(&motion, at: 12), point(40))
    }

    func testRightAngleFollowsBothLegsWithoutCuttingTheCorner() throws {
        var motion = VehicleMotion()
        let turn = point(20)
        let route = [point(-25), turn, point(20, 45)]
        try send(ride(point(0), at: 0), at: 0, to: &motion, route: route)
        try send(ride(point(20, 20), at: 4), at: 4, to: &motion, route: route)
        XCTAssertTrue(motion.animating)
        var visitedEastbound = false, visitedNorthbound = false
        for step in 1...60 {
            let value = try XCTUnwrap(frame(&motion, at: 4 + Double(step) / 20))
            let eastbound = abs(value.latitude - turn.latitude) < 1e-8
            let northbound = abs(value.longitude - turn.longitude) < 1e-8
            XCTAssertTrue(eastbound || northbound)
            if eastbound && value.longitude > point(0).longitude && value.longitude < turn.longitude { visitedEastbound = true }
            if northbound && value.latitude > turn.latitude && value.latitude < point(20, 20).latitude { visitedNorthbound = true }
        }
        XCTAssertTrue(visitedEastbound && visitedNorthbound)
        XCTAssertEqual(frame(&motion, at: 8), point(20, 20))
    }

    func testFinalFrameRetainsMeasuredOffset() throws {
        var motion = VehicleMotion()
        try send(ride(point(0, 1), at: 0), at: 0, to: &motion)
        try send(ride(point(40, 2), at: 4), at: 4, to: &motion)
        XCTAssertTrue(motion.animating)
        XCTAssertEqual(frame(&motion, at: 7), point(40, 2))
    }

    func testRepeatedSnapshotDoesNotRestartTransition() throws {
        var control = try moving(), redrawn = try moving()
        let repeated = ride(point(40), at: 4)
        try send(repeated, at: 4.35, to: &redrawn)
        XCTAssertEqual(frame(&redrawn, at: 4.6), frame(&control, at: 4.6))
        try send(repeated, at: 7, to: &redrawn)
        XCTAssertFalse(redrawn.animating)
        XCTAssertEqual(frame(&redrawn, at: 8), point(40))
    }

    func testMissingFixStopsImmediatelyAndBreaksContinuity() throws {
        var motion = try moving()
        let removed = motion.update(nil, route: straight, now: origin.addingTimeInterval(4.5),
                                    uptime: 104.5, reduceMotion: false)
        XCTAssertNil(removed)
        XCTAssertFalse(motion.animating)
        XCTAssertNil(frame(&motion, at: 5))
        XCTAssertEqual(try send(ride(point(60), at: 6), at: 6, to: &motion), point(60))
        XCTAssertFalse(motion.animating)
    }

    func testSuspendedRendererCannotReplayAnExpiredFix() throws {
        var motion = try moving()
        XCTAssertNil(frame(&motion, at: 34))
        XCTAssertFalse(motion.animating)
        XCTAssertNil(frame(&motion, at: 35))
    }

    func testPickupAndWaitingNeverBorrowPassengerRoute() throws {
        for phase: RidePhase in [.assigned, .arrived] {
            var motion = VehicleMotion()
            try send(ride(point(0), at: 0, phase: phase), at: 0, to: &motion)
            let second = try send(ride(point(40), at: 4, phase: phase), at: 4, to: &motion)
            XCTAssertEqual(second, point(40))
            XCTAssertFalse(motion.animating)
        }
    }

    func testNewTripRevisionOrConnectionCannotBridgeMeasurements() throws {
        let variants: [(Ride, UUID)] = [
            (ride(point(40), at: 4, id: UUID()), epoch),
            (ride(point(40), at: 4, revision: 6), epoch),
            (ride(point(40), at: 4), UUID())
        ]
        for (next, session) in variants {
            var motion = VehicleMotion()
            try send(ride(point(0), at: 0), at: 0, to: &motion)
            XCTAssertEqual(try send(next, at: 4, to: &motion, session: session), point(40))
            XCTAssertFalse(motion.animating)
        }
    }

    func testBoardingDoesNotAnimateFromEarlierPickupPosition() throws {
        var motion = VehicleMotion()
        try send(ride(point(0), at: 0, phase: .arrived, revision: 4), at: 0, to: &motion)
        XCTAssertEqual(try send(ride(point(40), at: 4), at: 4, to: &motion), point(40))
        XCTAssertFalse(motion.animating)
    }

    func testRouteReplacementBreaksContinuityEvenWhenBothPointsStillMatch() throws {
        var motion = VehicleMotion()
        try send(ride(point(0), at: 0), at: 0, to: &motion)
        let replacement = [point(-25), point(70), point(90, 15)]
        let next = try send(ride(point(40), at: 4), at: 4, to: &motion, route: replacement)
        XCTAssertEqual(next, point(40))
        XCTAssertFalse(motion.animating)
    }

    func testInvalidOrMissingRouteCannotProduceStraightLineFallback() throws {
        let invalid = GeoPoint(latitude: 91, longitude: 46.7)
        let routes: [[GeoPoint]] = [[], [point(0)], [point(-25), invalid, point(90)], [point(0), point(0)]]
        for route in routes {
            var motion = VehicleMotion()
            try send(ride(point(0), at: 0), at: 0, to: &motion, route: route)
            XCTAssertEqual(try send(ride(point(40), at: 4), at: 4, to: &motion, route: route), point(40))
            XCTAssertFalse(motion.animating)
        }
    }

    func testBothMeasurementsMustBeCloseToDisplayedRoad() throws {
        for (start, end) in [(point(0, 15), point(40)), (point(0), point(40, 15))] {
            var motion = VehicleMotion()
            try send(ride(start, at: 0), at: 0, to: &motion)
            XCTAssertEqual(try send(ride(end, at: 4), at: 4, to: &motion), end)
            XCTAssertFalse(motion.animating)
        }
    }

    func testReverseProgressDoesNotAnimateBackwards() throws {
        var motion = VehicleMotion()
        try send(ride(point(40), at: 0), at: 0, to: &motion)
        XCTAssertEqual(try send(ride(point(0), at: 4), at: 4, to: &motion), point(0))
        XCTAssertFalse(motion.animating)
    }

    func testLongSilenceCannotBecomeAnAnimation() throws {
        var motion = VehicleMotion()
        try send(ride(point(0), at: 0), at: 0, to: &motion)
        XCTAssertEqual(try send(ride(point(40), at: 12), at: 12, to: &motion), point(40))
        XCTAssertFalse(motion.animating)
    }

    func testImplausibleSpeedCannotAnimateThroughStreets() throws {
        var motion = VehicleMotion()
        let route = [point(-25), point(500)]
        try send(ride(point(0), at: 0), at: 0, to: &motion, route: route)
        XCTAssertEqual(try send(ride(point(350), at: 2), at: 2, to: &motion, route: route), point(350))
        XCTAssertFalse(motion.animating)
    }

    func testAmbiguousCrossingDoesNotGuessTheBranch() throws {
        let route = [point(-30, -30), point(40, 40), point(40, -40), point(-40, 40)]
        var motion = VehicleMotion()
        try send(ride(point(0), at: 0), at: 0, to: &motion, route: route)
        let next = try send(ride(point(20, 20), at: 4), at: 4, to: &motion, route: route)
        XCTAssertEqual(next, point(20, 20))
        XCTAssertFalse(motion.animating)
    }

    func testReduceMotionSkipsAndInterruptsPlayback() throws {
        var motion = VehicleMotion()
        try send(ride(point(0), at: 0), at: 0, to: &motion, reduced: true)
        let next = ride(point(40), at: 4)
        XCTAssertEqual(try send(next, at: 4, to: &motion, reduced: true), point(40))
        XCTAssertFalse(motion.animating)
        var active = try moving()
        XCTAssertEqual(try send(next, at: 4.3, to: &active, reduced: true), point(40))
        XCTAssertFalse(active.animating)
    }

    func testConflictingCoordinatesWithTheSameTimestampCannotAnimate() throws {
        var motion = VehicleMotion()
        try send(ride(point(0), at: 0), at: 0, to: &motion)
        try send(ride(point(40), at: 0), at: 1, to: &motion)
        XCTAssertFalse(motion.animating)
    }
}

extension VehicleMotionTests {
    func testTimestampCanChangeForecastButNotLocationWithinARevision() {
        let current = ride(point(0), at: 0)
        var changed = current
        changed.telemetry = RideTelemetry(recordedAt: origin, point: point(0), estimatedArrival: nil)
        XCTAssertTrue(current.accepts(changed))
        changed.telemetry = RideTelemetry(recordedAt: origin, point: point(1), estimatedArrival: nil)
        XCTAssertFalse(current.accepts(changed))
        changed.serverRevision = 7
        XCTAssertFalse(current.accepts(changed), "An in-progress ride cannot be reassigned")
        var beforePickup = current
        beforePickup.phase = .assigned
        changed.phase = .assigned
        XCTAssertTrue(beforePickup.accepts(changed), "A new assignment may report a different car at the same time")
    }

    func testPickupFramingUsesTheTwoEndpointsAndCapsZoom() throws {
        let close = try XCTUnwrap(PickupFraming(pickup: point(0), vehicle: point(0)))
        XCTAssertEqual(close.zoom, 16)
        let far = try XCTUnwrap(PickupFraming(pickup: point(0), vehicle: point(2000, 1200)))
        XCTAssertEqual(far.center.latitude, point(1000, 600).latitude, accuracy: 1e-8)
        XCTAssertEqual(far.center.longitude, point(1000, 600).longitude, accuracy: 1e-8)
        XCTAssertLessThan(far.zoom, close.zoom)
        XCTAssertNil(PickupFraming(pickup: point(0), vehicle: .init(latitude: 999, longitude: 46)))
        XCTAssertNil(PickupFraming(pickup: .init(latitude: 10, longitude: -179), vehicle: .init(latitude: 10, longitude: 179)))
    }

    func testLongRouteAndDoubledBackRoadCannotGiveAnAmbiguousMatch() throws {
        let routes = [
            Array(repeating: point(0), count: 50_000) + [point(60)],
            [point(-10), point(80), point(80, 5), point(-10, 5)]
        ]
        for path in routes {
            var motion = VehicleMotion()
            try send(ride(point(0), at: 0), at: 0, to: &motion, route: path)
            XCTAssertEqual(try send(ride(point(40), at: 4), at: 4, to: &motion, route: path), point(40))
            XCTAssertFalse(motion.animating)
        }
    }

    func testDelayedRecentPositionDoesNotReplayOldTravel() throws {
        var motion = VehicleMotion()
        try send(ride(point(0), at: 0), at: 0, to: &motion)
        XCTAssertEqual(try send(ride(point(40), at: 4), at: 8, to: &motion), point(40))
        XCTAssertFalse(motion.animating)
    }

    func testArrivalOfThirdFixDuringPlaybackDoesNotRewind() throws {
        var motion = try moving()
        let displayed = try XCTUnwrap(frame(&motion, at: 4.5))
        let updated = try XCTUnwrap(send(ride(point(60), at: 5), at: 5, to: &motion))
        XCTAssertGreaterThan(updated.longitude, displayed.longitude)
        XCTAssertEqual(updated, point(60))
        XCTAssertFalse(motion.animating)
    }

    func testRestoredGeometryMustMatchBothPinsInOrder() {
        let draft = request.draft
        XCTAssertTrue(JourneyEstimate.connects(straight, draft: draft))
        XCTAssertFalse(JourneyEstimate.connects(Array(straight.reversed()), draft: draft))
        XCTAssertFalse(JourneyEstimate.connects([point(-25), point(900)], draft: draft))
        XCTAssertFalse(JourneyEstimate.connects([point(-25), point(-25)], draft: draft))
    }
}

extension VehicleMotionTests {
    private var startMS: Int64 { 1_800_000_000_000 }

    private func gps(_ east: Double, _ north: Double = 0) -> PassengerFrame.Coordinate {
        let p = point(east, north)
        return .init(lat: p.latitude, lon: p.longitude)
    }

    private var confirmedTurn: PassengerFrame.DisplayChain {
        .init(start_before_ms: startMS + 7_000, intervals: [
            .init(from_ms: startMS, to_ms: startMS + 3_000,
                  geometry: [gps(0), gps(10), gps(10, 20)], cumulative_m: [0, 10, 30]),
            .init(from_ms: startMS + 3_000, to_ms: startMS + 4_000,
                  geometry: [gps(10, 20), gps(30, 20)], cumulative_m: [0, 20])
        ])
    }

    private func serverFrame(_ start: Bool = false, status: String = "matched",
                             chain: PassengerFrame.DisplayChain? = nil) -> PassengerFrame {
        let ms = startMS + (start ? 0 : 4_000)
        return .init(observed: .init(coordinate: start ? gps(0) : gps(30, 20), accuracy_m: 3,
                                     recorded_at_ms: ms, valid_until_ms: ms + 30_000),
                     matching: status, arrival: nil, playback: chain)
    }

    private func serverObservation(_ sample: PassengerFrame, phase: RidePhase = .assigned,
                                   revision: Int = 5, session: UUID? = nil, plan: String = "plan1",
                                   previous: String? = "pos1") throws -> VehicleObservation {
        var trip = ride(nil, at: 0, phase: phase, revision: revision)
        trip.telemetry = nil
        let first = sample.recordedAt == origin
        return try XCTUnwrap(VehicleObservation(ride: trip, epoch: session ?? epoch, now: sample.recordedAt,
                                                frame: sample, planID: plan, positionID: first ? "pos1" : "pos2",
                                                previousPositionID: first ? nil : previous))
    }

    func testMapsFrameDecodesAbsoluteTimesAndExpiresETAIndependently() throws {
        // First synthetic pickup frame from maps/validation/replay.rs.
        let data = Data(#"""
        {"arrival":{"estimated_arrival_at_ms":1800000038500,"valid_until_ms":1800000006600},
         "matching":"matched","observed":{"accuracy_m":3.0,"coordinate":{"lat":24.7,"lon":46.67065},
         "recorded_at_ms":1800000001500,"valid_until_ms":1800000031500},"playback":null}
        """#.utf8)
        let raw = try JSONDecoder().decode(PassengerFrame.self, from: data)
        let fix = try raw.validated(now: origin.addingTimeInterval(2)) { $0.isValid }
        XCTAssertEqual(fix.arrival(at: origin.addingTimeInterval(2)), origin.addingTimeInterval(38.5))
        XCTAssertEqual(try XCTUnwrap(fix.arrivalDeadline).timeIntervalSince(origin), 6.6, accuracy: 1e-6)
        XCTAssertNil(fix.arrival(at: origin.addingTimeInterval(6.6)))
        XCTAssertNoThrow(try raw.validated(now: origin.addingTimeInterval(7)) { _ in true })
        XCTAssertThrowsError(try raw.validated(now: origin) { _ in true })
        XCTAssertThrowsError(try raw.validated(now: fix.validUntil) { _ in true })
        XCTAssertThrowsError(try raw.validated(now: fix.recordedAt) { _ in false })
    }

    func testServerPathUsesEachIntervalAndArcLengthOnBothLegsWithoutV1() throws {
        for phase in [RidePhase.assigned, .inProgress] {
            var motion = VehicleMotion()
            let a = try serverObservation(serverFrame(true), phase: phase)
            let b = try serverObservation(serverFrame(chain: confirmedTurn), phase: phase)
            _ = motion.update(a, route: [], now: origin, uptime: 100, reduceMotion: false)
            let start = motion.update(b, route: straight, now: b.recordedAt, uptime: 104, reduceMotion: false)
            XCTAssertEqual(start, a.point)
            XCTAssertTrue(motion.animating)
            XCTAssertTrue(try XCTUnwrap(frame(&motion, at: 5)).represents(point(10)))
            XCTAssertTrue(try XCTUnwrap(frame(&motion, at: 6)).represents(point(10, 10)))
            let sameFix = try serverObservation(serverFrame(), phase: phase, previous: nil)
            let repeated = motion.update(sameFix, route: [], now: origin.addingTimeInterval(7.5),
                                         uptime: 107.5, reduceMotion: false)
            XCTAssertTrue(try XCTUnwrap(repeated).represents(point(20, 20)))
            XCTAssertEqual(frame(&motion, at: 8), b.point)
            XCTAssertFalse(motion.animating)
            XCTAssertNil(frame(&motion, at: 34))
        }
    }

    func testServerPlaybackRequiresExactContinuityAndHonorsStartDeadline() throws {
        let turn = serverFrame(chain: confirmedTurn)
        let a = try serverObservation(serverFrame(true))
        let b = try serverObservation(turn)
        for changed in try [serverObservation(turn, phase: .inProgress),
                            serverObservation(turn, revision: 6), serverObservation(turn, session: UUID()),
                            serverObservation(turn, plan: "plan2"), serverObservation(turn, previous: nil),
                            serverObservation(turn, previous: "other")] {
            var motion = VehicleMotion()
            _ = motion.update(a, route: [], now: origin, uptime: 100, reduceMotion: false)
            XCTAssertEqual(motion.update(changed, route: [], now: changed.recordedAt, uptime: 104,
                                         reduceMotion: false), changed.point)
            XCTAssertFalse(motion.animating)
        }
        for (elapsed, reduced) in [(7.0, false), (4.0, true)] {
            var motion = VehicleMotion()
            _ = motion.update(a, route: [], now: origin, uptime: 100, reduceMotion: false)
            XCTAssertEqual(motion.update(b, route: [], now: origin.addingTimeInterval(elapsed), uptime: 100 + elapsed,
                                         reduceMotion: reduced), b.point)
            XCTAssertFalse(motion.animating)
        }
    }

    func testServerWithheldPathNeverUsesTheVisibleRoadAsFallback() throws {
        for status in ["matched", "ambiguous", "low_accuracy", "gap", "no_transition"] {
            let a = try serverObservation(serverFrame(true), phase: .inProgress)
            let b = try serverObservation(serverFrame(status: status), phase: .inProgress)
            var motion = VehicleMotion()
            let route = [a.point, b.point]
            _ = motion.update(a, route: route, now: origin, uptime: 100, reduceMotion: false)
            XCTAssertEqual(motion.update(b, route: route, now: b.recordedAt, uptime: 104, reduceMotion: false), b.point)
            XCTAssertFalse(motion.animating)
        }
    }

    func testServerChainValidationRejectsBadDistanceTimeAndOutOfBoundsGeometry() throws {
        let now = origin.addingTimeInterval(4)
        let valid = serverFrame(chain: confirmedTurn)
        XCTAssertThrowsError(try valid.validated(now: now) { !$0.represents(point(10)) })
        let ambiguous = serverFrame(status: "ambiguous", chain: confirmedTurn)
        XCTAssertThrowsError(try ambiguous.validated(now: now) { _ in true })
        for cumulative in [[0.0, 1.0], [0, 10, 9], [0, 9, 30], [0, 10, .infinity]] {
            let bad = PassengerFrame.DisplayInterval(from_ms: startMS, to_ms: startMS + 3_000,
                                                     geometry: [gps(0), gps(10), gps(10, 20)],
                                                     cumulative_m: cumulative)
            let chain = PassengerFrame.DisplayChain(start_before_ms: startMS + 7_000,
                                                    intervals: [bad, confirmedTurn.intervals[1]])
            XCTAssertThrowsError(try serverFrame(chain: chain).validated(now: now) { _ in true })
        }
        let late = PassengerFrame.DisplayChain(start_before_ms: startMS + 7_001, intervals: confirmedTurn.intervals)
        XCTAssertThrowsError(try serverFrame(chain: late).validated(now: now) { _ in true })
        let reversed = PassengerFrame.DisplayChain(start_before_ms: startMS + 7_000,
                                                   intervals: confirmedTurn.intervals.reversed())
        XCTAssertThrowsError(try serverFrame(chain: reversed).validated(now: now) { _ in true })
    }
}
