import Foundation
import XCTest
@testable import Spector

final class TripPlanTests: XCTestCase {
    private let now = Date(timeIntervalSince1970: 1_800_000_000)

    private func plan(after minutes: Int, fare: FareClass = .comfort) -> TripPlan {
        let route = TripDraft(pickup: .olaya, destination: .kingdom)
        return TripPlan(draft: route, fare: fare, departure: now.addingTimeInterval(Double(minutes * 60)))
    }

    func testPersistenceOrderCorrectionsAndRemoval() async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let file = folder.appendingPathComponent("plans.json")
        defer { try? FileManager.default.removeItem(at: folder) }
        let archive = TripPlanArchive(file: file)
        let earlier = plan(after: 30)
        var later = plan(after: 75, fare: .business)
        _ = try await archive.save(later, now: now)
        let sorted = try await archive.save(earlier, now: now)
        XCTAssertEqual(sorted, [earlier, later])
        let other = TripPlanArchive(file: file)
        let restored = try await other.load()
        XCTAssertEqual(restored, sorted)
        later.departure = now.addingTimeInterval(60)
        later.draft.destination = .airport
        let corrected = try await other.save(later, now: now)
        XCTAssertEqual(corrected, [later, earlier])
        let remaining = try await archive.remove(id: later.id)
        XCTAssertEqual(remaining, [earlier])
        _ = try await archive.remove(id: earlier.id)
        XCTAssertFalse(FileManager.default.fileExists(atPath: file.path))
    }

    func testInvalidPlansCannotReplaceValidRecord() async throws {
        let archive = TripPlanArchive(file: nil)
        let good = plan(after: 20)
        _ = try await archive.save(good, now: now)
        var bad = good
        bad.departure = now
        do {
            _ = try await archive.save(bad, now: now)
            XCTFail("Past or present time accepted")
        } catch TripPlanError.invalidTime {}
        bad = good
        bad.draft.destination = bad.draft.pickup
        do {
            _ = try await archive.save(bad, now: now)
            XCTFail("Duplicate pickup accepted")
        } catch TripPlanError.invalidRoute {}
        let unchanged = try await archive.load()
        XCTAssertEqual(unchanged, [good])
    }

    func testMalformedFileDoesNotGetOverwritten() async throws {
        let file = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: file) }
        let malformed = Data("broken".utf8)
        try malformed.write(to: file)
        let archive = TripPlanArchive(file: file)
        do {
            _ = try await archive.save(plan(after: 60), now: now)
            XCTFail("Replaced an unreadable file")
        } catch TripPlanError.unreadable {}
        XCTAssertEqual(try Data(contentsOf: file), malformed)
    }

    func testConcurrentSavesKeepBothPlans() async throws {
        let archive = TripPlanArchive(file: nil)
        let first = plan(after: 5)
        let second = plan(after: 15)
        let time = now
        async let a = archive.save(first, now: time)
        async let b = archive.save(second, now: time)
        _ = try await (a, b)
        let result = try await archive.load()
        XCTAssertEqual(result, [first, second])
    }
}
