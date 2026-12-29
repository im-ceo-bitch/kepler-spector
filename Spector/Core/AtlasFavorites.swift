import Foundation

enum AtlasFavoriteError: Error, Equatable {
    case unavailable, stale, invalidLabel, full, conflict
}

/// A bookmark refers to one exact site in one release. An unindexed tap can
/// only save coordinates. No credentials, trip, address book or contact data.
struct AtlasFavorite: Codable, Equatable, Identifiable, Sendable {
    private struct Entrance: Codable, Equatable, Sendable {
        let id: String
        let point: GeoPoint
        let number: Int
    }

    let regionID: String
    private let release: String
    fileprivate let siteID: String
    fileprivate let sitePoint: GeoPoint
    private let entrance: Entrance?
    let kind: String
    let name: String
    fileprivate(set) var label: String?
    var title: String { label ?? name }
    var point: GeoPoint { entrance?.point ?? sitePoint }
    var doorID: String? { entrance?.id }
    var doorNumber: Int? {
        guard let entrance else { return nil }
        return AtlasDoorRules.badgeNumber(region: regionID, archive: release, site: siteID,
                                         door: entrance.id, stored: entrance.number)
    }

    // Stable across changes of name or language. A shared doorway must not
    // collapse two site records. Region and archive also scope local road IDs.
    var id: String {
        let prefix = regionID + "|" + release + "|"
        if kind == "pin" {
            return prefix + "|" + String(sitePoint.latitude.bitPattern) + "|" + String(sitePoint.longitude.bitPattern)
        }
        return prefix + siteID + "|" + (doorID ?? "")
    }

    init?(selection: AtlasSelection, door: AtlasDoor?, region: AtlasCatalog.Region, pinTitle: String? = nil) {
        let place = selection.place
        let pin = !selection.indexed || place.kind == "estimate" || place.kind == "pin" || place.id.isEmpty
        guard region.contains(place.point) else { return nil }
        if let door {
            guard !pin, selection.target(door) != nil, region.contains(door.point),
                  AtlasDoorRules.current(region)?.allows(site: place.id, door: door.id) == true,
                  let offset = selection.doors.firstIndex(of: door) else { return nil }
            entrance = Entrance(id: door.id, point: door.point, number: offset + 1)
        } else {
            entrance = nil
        }
        regionID = region.id
        release = region.archive_sha256
        siteID = pin ? "" : place.id
        sitePoint = place.point
        kind = pin ? "pin" : place.kind
        name = (pin ? (pinTitle ?? place.title) : place.title).trimmingCharacters(in: .whitespacesAndNewlines)
        guard valid else { return nil }
    }

    func isCurrent(in region: AtlasCatalog.Region) -> Bool {
        guard regionID == region.id, release == region.archive_sha256,
              region.contains(sitePoint), region.contains(point) else { return false }
        guard let entrance else { return true }
        return AtlasDoorRules.current(region)?.allows(site: siteID, door: entrance.id) == true
    }

    func matches(_ query: String) -> Bool {
        let input = query.trimmingCharacters(in: .whitespacesAndNewlines)
        if input.isEmpty { return true }
        guard input.count <= 180, input.range(of: #"[0-9٠-٩۰-۹][/-](?:$|[\s,،/-])"#, options: .regularExpression) == nil else { return false }
        let terms = AtlasTerms.fold(input).split(separator: " ")
        // Check the original name and the user's label independently. A
        // number from a nickname cannot complete a different street address.
        return [name, label].compactMap { $0 }.contains { field in
            if terms.isEmpty { return field.localizedCaseInsensitiveContains(input) }
            let source = AtlasTerms.fold(field)
            let words = source.split(separator: " ")
            return terms.allSatisfy { word in
                word.contains(where: \.isNumber) ? words.contains(word) : source.contains(word)
            }
        }
    }

    private static func safeText(_ value: String) -> Bool {
        !value.isEmpty && !value.unicodeScalars.contains { scalar in
            if scalar.value == 0x200C || scalar.value == 0x200D { return false } // Arabic and emoji joins
            return CharacterSet.controlCharacters.contains(scalar) || CharacterSet.newlines.contains(scalar)
        }
    }

    static func cleaned(_ text: String) throws -> String? {
        let value = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if value.isEmpty { return nil }
        guard value.utf8.count <= 512, value.count <= 64, safeText(value) else {
            throw AtlasFavoriteError.invalidLabel
        }
        return value
    }

    fileprivate var valid: Bool {
        func identifier(_ id: String) -> Bool { id.utf8.count <= 160 && !id.contains("|") && Self.safeText(id) }
        guard identifier(regionID), AtlasCatalog.digest(release), identifier(kind),
              name.utf8.count <= 1024, Self.safeText(name), sitePoint.isValid, point.isValid else { return false }
        if let label, (try? Self.cleaned(label)) != label { return false }
        if kind == "pin" { return siteID.isEmpty && entrance == nil }
        guard identifier(siteID), kind != "estimate" else { return false }
        if let entrance { return identifier(entrance.id) && entrance.number > 0 }
        return true
    }
}

extension AtlasIndex {
    /// Resolve again before opening. Missing IDs, moved sites or entrances and
    /// changed releases must never open a different object or a building centre.
    func resolveFavorite(_ item: AtlasFavorite, language: String, pinTitle: String? = nil) throws
        -> (selection: AtlasSelection, door: AtlasDoor?) {
        guard item.valid, item.isCurrent(in: region) else { throw AtlasFavoriteError.stale }
        let pin = item.kind == "pin"
        let candidate = AtlasPlace(id: item.siteID, kind: item.kind,
            title: pin ? (pinTitle ?? item.name) : item.name, point: item.sitePoint, source: "Spector")
        let selection = try inspect(candidate, language: language)
        guard selection.indexed == !pin, selection.place.id == item.siteID,
              selection.place.kind == item.kind, selection.place.point.represents(item.sitePoint)
        else { throw AtlasFavoriteError.stale }
        guard let id = item.doorID else { return (selection, nil) }
        guard let number = item.doorNumber, number > 0, number <= selection.doors.count else {
            throw AtlasFavoriteError.stale
        }
        let door = selection.doors[number - 1]
        guard door.id == id, door.siteID == item.siteID, door.point.represents(item.point) else {
            throw AtlasFavoriteError.stale
        }
        return (selection, door)
    }
}

/// Device-local map bookmarks, independent of any carrier and passenger session.
/// The shared actor serializes read-modify-write transactions across app scenes.
actor AtlasFavorites {
    static let limit = 250
    static let shared: AtlasFavorites = {
        #if DEBUG
        let args = ProcessInfo.processInfo.arguments
        if args.contains("-isolatedUnpairedUITest") || args.contains("-isolatedUITest") {
            return AtlasFavorites(file: nil, isolated: true)
        }
        #endif
        let root = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
        let file = root?.appendingPathComponent("SpectorMapFavorites", isDirectory: true)
            .appendingPathComponent("places.json")
        return AtlasFavorites(file: file, isolated: false)
    }()

    private struct Archive: Codable {
        let version: Int
        let payload: Data
        let checksum: String
    }

    private let file: URL?
    private let isolated: Bool
    private var memory: [AtlasFavorite] = []
    private var removed: (item: AtlasFavorite, next: String?)?
    private static let maxBytes = 1_500_000

    private init(file: URL?, isolated: Bool) {
        self.file = file
        self.isolated = isolated
    }

    #if DEBUG
    init(testFile: URL?) {
        file = testFile
        isolated = testFile == nil
    }
    #endif

    func list(region: AtlasCatalog.Region? = nil) throws -> [AtlasFavorite] {
        let items = try read()
        if let region { return items.filter { $0.regionID == region.id } }
        return items
    }

    func save(_ item: AtlasFavorite, index: AtlasIndex) async throws {
        _ = try await index.resolveFavorite(item, language: "en")
        // No suspension from this point to the atomic commit. A second save
        // preserves an existing label and its original order.
        try Task.checkCancellation()
        var items = try read()
        if items.contains(where: { $0.id == item.id }) { return }
        guard items.count < Self.limit else { throw AtlasFavoriteError.full }
        items.insert(item, at: 0)
        try write(items)
        if removed?.item.id == item.id { removed = nil }
    }

    func rename(_ item: AtlasFavorite, label: String) throws {
        let value = try AtlasFavorite.cleaned(label)
        var items = try read()
        guard let index = items.firstIndex(of: item) else { throw AtlasFavoriteError.conflict }
        items[index].label = value
        try write(items)
    }

    func remove(_ item: AtlasFavorite) throws {
        var items = try read()
        guard let index = items.firstIndex(of: item) else { throw AtlasFavoriteError.conflict }
        items.remove(at: index)
        try write(items)
        removed = (item, items.indices.contains(index) ? items[index].id : nil)
    }

    func undo(_ item: AtlasFavorite) throws {
        var items = try read()
        guard let removal = removed, removal.item == item, !items.contains(where: { $0.id == item.id }) else {
            throw AtlasFavoriteError.conflict
        }
        guard items.count < Self.limit else { throw AtlasFavoriteError.full }
        let offset = items.firstIndex { $0.id == removal.next } ?? items.count
        items.insert(item, at: offset)
        try write(items)
        removed = nil
    }

    private func read() throws -> [AtlasFavorite] {
        if isolated { return memory }
        guard let file, file.isFileURL else { throw AtlasFavoriteError.unavailable }
        do {
            let manager = FileManager.default
            let folder = try manager.attributesOfItem(atPath: file.deletingLastPathComponent().path)
            guard folder[.type] as? FileAttributeType == .typeDirectory else { throw AtlasFavoriteError.unavailable }
            let info = try manager.attributesOfItem(atPath: file.path)
            guard info[.type] as? FileAttributeType == .typeRegular, let size = info[.size] as? NSNumber,
                  (1...Self.maxBytes).contains(size.intValue) else { throw AtlasFavoriteError.unavailable }
            let bytes = try Data(contentsOf: file)
            guard bytes.count <= Self.maxBytes else { throw AtlasFavoriteError.unavailable }
            let archive = try JSONDecoder().decode(Archive.self, from: bytes)
            guard archive.version == 1, PassengerDigest.hex(archive.payload) == archive.checksum else {
                throw AtlasFavoriteError.unavailable
            }
            let items = try JSONDecoder().decode([AtlasFavorite].self, from: archive.payload)
            guard items.count <= Self.limit, items.allSatisfy(\.valid), Set(items.map(\.id)).count == items.count
            else { throw AtlasFavoriteError.unavailable }
            return items
        } catch CocoaError.fileReadNoSuchFile {
            return []
        } catch CocoaError.fileNoSuchFile {
            return []
        } catch let error as NSError where error.domain == NSPOSIXErrorDomain &&
            error.code == Int(POSIXErrorCode.ENOENT.rawValue) {
            return []
        } catch {
            // A locked device, unreadable format or corrupt file never becomes an empty list.
            throw AtlasFavoriteError.unavailable
        }
    }

    private func write(_ items: [AtlasFavorite]) throws {
        try Task.checkCancellation()
        if isolated { memory = items; return }
        guard let file, file.isFileURL else { throw AtlasFavoriteError.unavailable }
        do {
            var folder = file.deletingLastPathComponent()
            let payload = try JSONEncoder().encode(items)
            let archive = Archive(version: 1, payload: payload, checksum: PassengerDigest.hex(payload))
            let bytes = try JSONEncoder().encode(archive)
            guard bytes.count <= Self.maxBytes else { throw AtlasFavoriteError.unavailable }
            #if os(iOS)
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true,
                attributes: [.protectionKey: FileProtectionType.complete])
            var attributes = URLResourceValues()
            attributes.isExcludedFromBackup = true
            try folder.setResourceValues(attributes)
            try bytes.write(to: file, options: [.atomic, .completeFileProtection])
            #else
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            try bytes.write(to: file, options: .atomic)
            #endif
        } catch {
            throw AtlasFavoriteError.unavailable
        }
    }
}
