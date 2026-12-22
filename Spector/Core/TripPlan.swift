import Foundation

/// A passenger's local reminder of an intended route. There is deliberately no
/// provider booking, price, payment method or notification token in this file.
struct TripPlan: Codable, Hashable, Identifiable, Sendable {
    var id = UUID()
    var draft: TripDraft
    var fare: FareClass
    var departure: Date

    static func suggestedDeparture(after now: Date = Date()) -> Date {
        // Give the native picker an initial time on a five-minute boundary.
        Date(timeIntervalSince1970: ceil((now.timeIntervalSince1970 + 1800) / 300) * 300)
    }

    var hasRoute: Bool {
        draft.isValid && draft.places.allSatisfy {
            !$0.name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        }
    }
}

enum TripPlanError: Error, Equatable {
    case invalidRoute, invalidTime, unreadable
}

/// All changes are serialized off the main actor. A failed write cannot replace
/// the last good file or publish an optimistic change to the passenger.
actor TripPlanArchive {
    #if os(iOS)
    static let current: TripPlanArchive = {
        #if DEBUG
        if ProcessInfo.processInfo.arguments.contains("-isolatedUITest") {
            return TripPlanArchive(file: nil)
        }
        #endif
        let directory = URL.applicationSupportDirectory.appending(path: "SpectorPlans", directoryHint: .isDirectory)
        return TripPlanArchive(file: directory.appending(path: "plans.json"))
    }()
    #endif

    private let file: URL?
    private var memory: [TripPlan] = []
    init(file: URL?) { self.file = file }

    func load() throws -> [TripPlan] {
        guard let file else { return memory }
        let data: Data
        do { data = try Data(contentsOf: file) }
        catch CocoaError.fileReadNoSuchFile { return [] }
        catch let error as NSError where error.domain == NSPOSIXErrorDomain &&
            error.code == Int(POSIXErrorCode.ENOENT.rawValue) { return [] }
        guard let plans = try? JSONDecoder().decode([TripPlan].self, from: data),
              Set(plans.map(\.id)).count == plans.count,
              plans.allSatisfy({ $0.hasRoute && $0.departure.timeIntervalSince1970.isFinite }) else {
            throw TripPlanError.unreadable
        }
        return plans
    }

    func save(_ plan: TripPlan, now: Date = Date()) throws -> [TripPlan] {
        guard plan.hasRoute else { throw TripPlanError.invalidRoute }
        guard plan.departure > now, plan.departure.timeIntervalSince1970.isFinite else {
            throw TripPlanError.invalidTime
        }
        var plans = try load().filter { $0.id != plan.id }
        plans.append(plan)
        plans.sort { $0.departure < $1.departure }
        return try write(plans)
    }

    func remove(id: UUID) throws -> [TripPlan] {
        try write(load().filter { $0.id != id })
    }

    private func write(_ plans: [TripPlan]) throws -> [TripPlan] {
        guard let file else { memory = plans; return plans }
        if plans.isEmpty {
            if FileManager.default.fileExists(atPath: file.path) { try FileManager.default.removeItem(at: file) }
            return []
        }
        let data = try JSONEncoder().encode(plans)
        var directory = file.deletingLastPathComponent()
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        #if os(iOS)
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        try directory.setResourceValues(values)
        try data.write(to: file, options: [.atomic, .completeFileProtection])
        #else
        try data.write(to: file, options: .atomic)
        #endif
        return plans
    }
}
