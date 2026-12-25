import Foundation

/// Local, bounded records only. The server remains the authority for an active
/// ride. This archive is not a server history feed or a payment receipt.
struct PassengerLocalData: Codable, Equatable, Sendable {
    static let historyLimit = 50
    static let placeLimit = 40
    var version = 1
    var savedPlaces: [RidePlace] = []
    var history: [Ride] = []

    static func validPlace(_ place: RidePlace) -> Bool {
        place.point.isValid && !place.name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            && place.name.count <= 512 && place.detail.count <= 1024
    }

    static func historyRecord(_ ride: Ride, connected: Bool) -> Ride? {
        guard ride.phase.isTerminal, ride.request.draft.isValid,
              ride.request.draft.places.allSatisfy(validPlace),
              ride.request.quote.total.minorUnits >= 0,
              (connected ? (ride.serverRevision ?? 0) > 0 : ride.serverRevision == nil) else { return nil }
        var copy = ride
        // No vehicle/driver or telemetry data is necessary in a local summary.
        copy.telemetry = nil
        copy.assignment = nil
        return copy
    }

    static func merge(_ existing: [Ride], _ incoming: [Ride], connected: Bool) -> [Ride] {
        var byID: [UUID: Ride] = [:]
        for value in existing + incoming {
            guard let record = historyRecord(value, connected: connected) else { continue }
            if let previous = byID[record.id], !previous.accepts(record) { continue }
            byID[record.id] = record
        }
        return Array(byID.values.sorted {
            if $0.createdAt == $1.createdAt { return $0.id.uuidString < $1.id.uuidString }
            return $0.createdAt > $1.createdAt
        }.prefix(historyLimit))
    }

    func isValid(connected: Bool) -> Bool {
        version == 1 && savedPlaces.count <= Self.placeLimit
            && savedPlaces.allSatisfy(Self.validPlace)
            && Set(savedPlaces.map(\.point)).count == savedPlaces.count
            && Set(savedPlaces.map(\.id)).count == savedPlaces.count
            && history == Self.merge([], history, connected: connected)
    }
}

/// The caller supplies a per-mode, per-origin/session path. Nil is an isolated
/// test/preview archive. Atomic protected writes never overwrite unread data.
struct PassengerLocalArchive: Sendable {
    let file: URL?
    func load(connected: Bool) throws -> PassengerLocalData {
        guard let file else { return .init() }
        let data: Data
        do { data = try Data(contentsOf: file) }
        catch CocoaError.fileReadNoSuchFile { return .init() }
        catch let error as NSError where error.domain == NSPOSIXErrorDomain
                && error.code == Int(POSIXErrorCode.ENOENT.rawValue) { return .init() }
        guard data.count <= 2_000_000 else { throw RideError.serviceUnavailable }
        let value = try JSONDecoder().decode(PassengerLocalData.self, from: data)
        guard value.isValid(connected: connected) else { throw RideError.serviceUnavailable }
        return value
    }

    func save(_ value: PassengerLocalData, connected: Bool) throws {
        guard value.isValid(connected: connected) else { throw RideError.serviceUnavailable }
        guard let file else { return }
        var folder = file.deletingLastPathComponent()
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let data = try JSONEncoder().encode(value)
        guard data.count <= 2_000_000 else { throw RideError.serviceUnavailable }
        #if os(iOS)
        var attributes = URLResourceValues()
        attributes.isExcludedFromBackup = true
        try folder.setResourceValues(attributes)
        try data.write(to: file, options: [.atomic, .completeFileProtection])
        #else
        try data.write(to: file, options: .atomic)
        #endif
    }
}


enum HistoryFilter: String, CaseIterable, Sendable {
    case all, completed, cancelled
    var titleKey: String {
        switch self {
        case .all: return "history.all"
        case .completed: return "ride.phase.completed"
        case .cancelled: return "ride.phase.cancelled"
        }
    }
    func includes(_ phase: RidePhase) -> Bool {
        switch self {
        case .all: return phase.isTerminal
        case .completed: return phase == .completed
        case .cancelled: return phase == .cancelled
        }
    }
}
