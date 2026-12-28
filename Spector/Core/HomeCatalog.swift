import Foundation

/// Artwork index belongs to the atlas, independent from the quotation order.
/// Airport changes what is searched for, never the class or the price.
enum HomeCategory: Int, CaseIterable, Identifiable, Hashable, Sendable {
    case comfort, business, xl, airport, standard, electric

    var id: Int { rawValue }
    var fare: FareClass? {
        switch self {
        case .comfort: return .comfort
        case .business: return .business
        case .xl: return .xl
        case .airport: return nil
        case .standard: return .standard
        case .electric: return .electric
        }
    }
    var identifier: String { fare?.rawValue ?? "airport" }
    var titleKey: String { "home.category." + identifier }
    var column: Int { rawValue % 2 }
    var row: Int { rawValue / 2 }
}

/// The initial screen has no auto-selected trip. Applying a category is a
/// single operation after a place is chosen, so cancelling changes no settings.
struct HomeChoice: Equatable, Sendable {
    let place: RidePlace
    let category: HomeCategory?
    init(place: RidePlace, category: HomeCategory? = nil) {
        self.place = place
        self.category = category
    }
    func resolve(in draft: TripDraft, selected: FareClass, pickupConfirmed: Bool = true) throws -> (draft: TripDraft, fare: FareClass) {
        guard draft.destination == nil, draft.stops.isEmpty else { throw DraftEditError.unavailable }
        guard !place.name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw DraftEditError.invalidPoint
        }
        let route = try draft.editing(.destination, place: place, pickupConfirmed: pickupConfirmed)
        return (route, category?.fare ?? selected)
    }
}

enum HomeShortcut: String, CaseIterable, Identifiable, Codable, Sendable {
    case home, work
    var id: String { rawValue }
    var titleKey: String { "home." + rawValue }
    var icon: String { self == .home ? "house" : "briefcase" }
}

struct ShortcutBook: Codable, Equatable, Sendable {
    var home: RidePlace?
    var work: RidePlace?

    subscript(_ slot: HomeShortcut) -> RidePlace? {
        get { slot == .home ? home : work }
        set {
            switch slot {
            case .home: home = newValue
            case .work: work = newValue
            }
        }
    }
    var isEmpty: Bool { home == nil && work == nil }
    var isValid: Bool {
        [home, work].compactMap { $0 }.allSatisfy {
            $0.point.isValid && !$0.name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        }
    }
}

actor ShortcutArchive {
    private let file: URL?
    private var memory = ShortcutBook()
    init(file: URL?) { self.file = file }

    #if os(iOS)
    static func passenger() -> ShortcutArchive {
        #if DEBUG
        if ProcessInfo.processInfo.arguments.contains("-isolatedUITest") { return .init(file: nil) }
        #endif
        let directory = URL.applicationSupportDirectory.appending(path: "SpectorFavorites", directoryHint: .isDirectory)
        return .init(file: directory.appending(path: "shortcuts.json"))
    }
    #endif

    func load() throws -> ShortcutBook {
        guard let file else { return memory }
        let data: Data
        do { data = try Data(contentsOf: file) }
        catch CocoaError.fileReadNoSuchFile { return ShortcutBook() }
        catch let error as NSError where error.domain == NSPOSIXErrorDomain &&
            error.code == Int(POSIXErrorCode.ENOENT.rawValue) { return ShortcutBook() }
        let book = try JSONDecoder().decode(ShortcutBook.self, from: data)
        guard book.isValid else { throw DraftEditError.invalidPoint }
        return book
    }

    func save(_ book: ShortcutBook) throws {
        guard book.isValid else { throw DraftEditError.invalidPoint }
        guard let file else { memory = book; return }
        if book.isEmpty {
            do { try FileManager.default.removeItem(at: file) }
            catch CocoaError.fileNoSuchFile { }
            return
        }
        var folder = file.deletingLastPathComponent()
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let data = try JSONEncoder().encode(book)
        #if os(iOS)
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        try folder.setResourceValues(values)
        try data.write(to: file, options: [.atomic, .completeFileProtection])
        #else
        try data.write(to: file, options: .atomic)
        #endif
    }
}

/// The home panel measures its own header. The initial estimate covers the
/// search and quick actions at the standard text size.
/// Leave enough room for two rows and the handle without stretching photos.
struct HomeGridLayout: Equatable {
    static let gap: CGFloat = 10
    static let inset: CGFloat = 18
    let columns: Int
    let tileHeight: CGFloat

    init(width: CGFloat, height: CGFloat, enlarged: Bool, header: CGFloat = 144) {
        let single = enlarged || width < 315
        columns = single ? 1 : 2
        let inner = max(0, width - 2 * Self.inset)
        if single {
            tileHeight = min(235, max(154, inner * 0.59))
        } else {
            let tileWidth = (inner - Self.gap) / 2
            // Leave a small margin after the second row. The third row
            // stays just below the fold until the sheet is lifted.
            let space = (height - header - Self.gap - 6) / 2
            tileHeight = ceil(min(tileWidth / 1.04, max(tileWidth / 1.64, space)))
        }
    }
}
