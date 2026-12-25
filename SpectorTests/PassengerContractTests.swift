import XCTest
@testable import Spector

final class PassengerContractTests: XCTestCase {
    private let bookingID = UUID(uuid: (0,0,0,0,0,0,64,0,128,0,0,0,0,0,0,1))
    private let tripID = UUID(uuid: (0,0,0,0,0,0,64,0,128,0,0,0,0,0,0,2))
    private let quoteID = UUID(uuid: (0,0,0,0,0,0,64,0,128,0,0,0,0,0,0,3))
    private func response(state: String, revision: Int, serviceClass: String = "comfort", currency: String = "SAR") throws -> PassengerRideDTO {
        let body: [String: Any] = [
            "id": tripID.uuidString, "booking_id": bookingID.uuidString,
            "pickup": ["lat": 24.7, "lon": 46.6705], "dropoff": ["lat": 24.7, "lon": 46.6718],
            "state": state, "revision": revision, "created_at_ms": 1790000000000 as Int64,
            "updated_at_ms": 1790000001000 as Int64,
            "quote": ["id": quoteID.uuidString, "service_class": serviceClass, "total_halalas": 1805,
                      "currency": currency, "expires_at_ms": 4102444800000 as Int64,
                      "distance_m": 150, "driving_seconds": 20],
            "telemetry": NSNull()
        ]
        return try JSONDecoder().decode(PassengerRideDTO.self, from: JSONSerialization.data(withJSONObject: body))
    }

    func testSessionCodeAndClassMapping() {
        XCTAssertTrue(PassengerConnection.validCode(String(repeating: "a", count: 64)))
        XCTAssertFalse(PassengerConnection.validCode(String(repeating: "z", count: 64)))
        XCTAssertFalse(PassengerConnection.validCode("operator-key"))
        XCTAssertEqual(FareClass(serverClass: "economy"), .standard)
        XCTAssertEqual(FareClass(serverClass: "xl"), .xl)
        XCTAssertNil(FareClass(serverClass: "premium"))
    }
    func testQuoteAndRecoveryDoNotFabricateDriverOrETA() throws {
        let dto = try response(state: "requested", revision: 1)
        let ride = try dto.ride(request: nil)
        XCTAssertEqual(ride.id, tripID)
        XCTAssertEqual(ride.request.idempotencyKey, bookingID)
        XCTAssertEqual(ride.request.quote.total.minorUnits, 1805)
        XCTAssertEqual(ride.request.quote.pickupMinutes, 0)
        XCTAssertEqual(ride.phase, .searching)
        XCTAssertNil(ride.assignment)
        XCTAssertNil(ride.telemetry)
        XCTAssertNil(ride.estimatedArrival(demo: false, duration: 20))
        XCTAssertThrowsError(try response(state: "requested", revision: 1, serviceClass: "premium").ride(request: nil))
        XCTAssertThrowsError(try response(state: "requested", revision: 1, currency: "USD").ride(request: nil))
    }
    func testServerRevisionAndIdempotentPayload() throws {
        let assigned = try response(state: "assigned", revision: 2).ride(request: nil)
        let accepted = try response(state: "accepted", revision: 3).ride(request: assigned.request)
        XCTAssertEqual(accepted.request, assigned.request)
        XCTAssertEqual(accepted.phase, .assigned)
        XCTAssertTrue(assigned.accepts(accepted))
        XCTAssertFalse(accepted.accepts(assigned))
        let released = try response(state: "requested", revision: 4).ride(request: accepted.request)
        XCTAssertTrue(accepted.accepts(released))
        let cancelled = try response(state: "cancelled", revision: 5).ride(request: released.request)
        XCTAssertFalse(cancelled.accepts(released))
        XCTAssertThrowsError(try response(state: "unknown", revision: 6).ride(request: nil))
    }
    func testUnknownRemoteRideRecoversCanonicalCoordinates() throws {
        let ride = try response(state: "in_progress", revision: 4).ride(request: nil)
        XCTAssertEqual(ride.request.draft.pickup.point, .init(latitude: 24.7, longitude: 46.6705))
        XCTAssertEqual(ride.request.draft.destination?.point, .init(latitude: 24.7, longitude: 46.6718))
        XCTAssertEqual(ride.request.payment, .cash)
        XCTAssertTrue(ride.request.preferences.isEmpty)
    }
    func testJournalCannotClearANewerBooking() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let journal = PassengerBookingJournal(file: directory.appendingPathComponent("record.json"))
        let ride = try response(state: "completed", revision: 5).ride(request: nil)
        try journal.save(ride.request, rideID: ride.id)
        XCTAssertEqual(try journal.record()?.rideID, ride.id)
        XCTAssertFalse(try journal.clearIfMatches(rideID: UUID(), bookingID: ride.request.idempotencyKey))
        XCTAssertFalse(try journal.clearIfMatches(rideID: ride.id, bookingID: UUID()))
        XCTAssertEqual(try journal.load(), ride.request)
        XCTAssertTrue(try journal.clearIfMatches(rideID: ride.id, bookingID: ride.request.idempotencyKey))
        XCTAssertNil(try journal.record())
    }

    func testBoundedQuoteAndMixedRevisionReject() throws {
        let bad = PassengerQuoteDTO(id: quoteID, service_class: "comfort", total_halalas: 100, currency: "SAR",
                                    expires_at_ms: 1, distance_m: 150, driving_seconds: 604801)
        XCTAssertThrowsError(try bad.fare())
        let remote = try response(state: "assigned", revision: 2).ride(request: nil)
        var local = remote; local.serverRevision = nil
        XCTAssertFalse(remote.accepts(local))
        XCTAssertFalse(local.accepts(remote))
    }
}
