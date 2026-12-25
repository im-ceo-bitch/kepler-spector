import Foundation
import XCTest
@testable import Spector

final class PassengerLocalArchiveTests: XCTestCase {
    private func ride(_ phase: RidePhase = .completed, revision: Int? = nil, date: Date = Date()) -> Ride {
        let quote = FareQuote(id: UUID(), fare: .comfort, total: .init(minorUnits: 1800, currency: "SAR"),
                              pickupMinutes: 4, expiresAt: date.addingTimeInterval(300))
        let request = BookingRequest(idempotencyKey: UUID(), draft: TripDraft(), quote: quote, payment: .cash, preferences: [])
        return Ride(id: UUID(), request: request, phase: phase, createdAt: date, serverRevision: revision)
    }

    func testModeIsolationAndTerminalOnly() {
        let demo = ride()
        let connected = ride(.cancelled, revision: 2)
        let active = ride(.assigned, revision: 1)
        XCTAssertEqual(PassengerLocalData.merge([], [demo, connected, active], connected: false), [demo])
        XCTAssertEqual(PassengerLocalData.merge([], [demo, connected, active], connected: true), [connected])
        XCTAssertTrue(HistoryFilter.all.includes(.completed))
        XCTAssertFalse(HistoryFilter.all.includes(.searching))
        XCTAssertFalse(HistoryFilter.completed.includes(.cancelled))
        XCTAssertTrue(HistoryFilter.cancelled.includes(.cancelled))
    }

    func testMergeUsesIdentityAndNeverRevertsTerminalRevision() {
        let old = ride(.completed, revision: 3)
        var newer = old; newer.serverRevision = 4
        var wrong = old; wrong.phase = .cancelled; wrong.serverRevision = 5
        XCTAssertEqual(PassengerLocalData.merge([newer], [old, wrong], connected: true), [newer])
        let base = Date()
        let values = (0..<60).map { ride(date: base.addingTimeInterval(Double($0))) }
        let bounded = PassengerLocalData.merge([], values, connected: false)
        XCTAssertEqual(bounded.count, 50)
        XCTAssertEqual(bounded.first?.id, values.last?.id)
        XCTAssertEqual(bounded.last?.id, values[10].id)
    }

    func testRoundTripAndDistinctArchives() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        let demo = PassengerLocalArchive(file: folder.appendingPathComponent("demo.json"))
        let paired = PassengerLocalArchive(file: folder.appendingPathComponent("paired.json"))
        let first = ride()
        let second = ride(.cancelled, revision: 7)
        let demoData = PassengerLocalData(savedPlaces: [.kingdom], history: [first])
        let serverData = PassengerLocalData(savedPlaces: [.airport], history: [second])
        try demo.save(demoData, connected: false)
        try paired.save(serverData, connected: true)
        XCTAssertEqual(try demo.load(connected: false), demoData)
        XCTAssertEqual(try paired.load(connected: true), serverData)
        XCTAssertThrowsError(try paired.load(connected: false))
        XCTAssertThrowsError(try demo.save(.init(savedPlaces: [.kingdom, .kingdom]), connected: false))
        XCTAssertEqual(try demo.load(connected: false), demoData)
        try paired.save(.init(savedPlaces: [.airport]), connected: true)
        XCTAssertTrue(try paired.load(connected: true).history.isEmpty)
        XCTAssertEqual(try demo.load(connected: false), demoData)
    }

    @MainActor
    func testSavedPlacesPersistAndCorruptArchiveIsNotOverwritten() async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        let url = folder.appendingPathComponent("records.json")
        let archive = PassengerLocalArchive(file: url)
        let first = TripStore(localArchive: archive)
        await first.start()
        XCTAssertNil(first.applyAddress(.airport, target: .saved))
        XCTAssertEqual(first.savedPlaces, [.airport])
        let second = TripStore(localArchive: archive)
        await second.start()
        XCTAssertEqual(second.savedPlaces, [.airport])
        XCTAssertTrue(second.removeSavedPlace(RidePlace.airport.id))
        XCTAssertTrue(try archive.load(connected: false).savedPlaces.isEmpty)
        let malformed = Data("invalid JSON".utf8)
        try malformed.write(to: url)
        let unsafe = TripStore(localArchive: archive)
        await unsafe.start()
        XCTAssertTrue(unsafe.localDataReadFailed)
        XCTAssertFalse(unsafe.canEditLocalData)
        XCTAssertNotNil(unsafe.applyAddress(.kingdom, target: .saved))
        XCTAssertEqual(try Data(contentsOf: url), malformed)
    }

    @MainActor
    func testRepeatCreatesDraftNotOrder() async throws {
        let file = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString).appendingPathComponent("records.json")
        defer { try? FileManager.default.removeItem(at: file.deletingLastPathComponent()) }
        let archive = PassengerLocalArchive(file: file)
        let old = ride()
        try archive.save(.init(history: [old]), connected: false)
        let store = TripStore(localArchive: archive)
        await store.start()
        XCTAssertTrue(store.canRepeat(old))
        XCTAssertTrue(store.repeatTrip(old))
        XCTAssertNil(store.ride)
        XCTAssertEqual(store.draft, old.request.draft)
        XCTAssertFalse(store.canRepeat(ride()))
        XCTAssertTrue(store.clearLocalHistory())
        XCTAssertTrue(try archive.load(connected: false).history.isEmpty)
    }
}
