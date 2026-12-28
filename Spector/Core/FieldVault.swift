import Foundation
import CryptoKit
import Security

/// One encrypted field trip, excluded from backups. Separate service/account from pairing.
/// The manifest names only fully committed chunks and includes the current partial chunk.
/// If interrupted, the last atomically committed prefix is recoverable as incomplete.
struct FieldVault {
    enum Problem: Error { case unavailable, occupied, damaged }
    struct Manifest: Codable {
        let header: FieldJournal.Header
        var committed = 0
        var pending: [FieldJournal.Record] = []
        var count: Int { committed * FieldVault.chunkSize + pending.count }
    }
    private static let chunkSize = 16
    private static let folder = URL.applicationSupportDirectory.appending(path: "SpectorField-v1", directoryHint: .isDirectory)
    private static let head = folder.appending(path: "head.sealed")
    private static let context = Data("spector.maps.field.local.1".utf8)
    private static let keyQuery: [String: Any] = [
        kSecClass as String: kSecClassGenericPassword,
        kSecAttrService as String: "app.spector.field.v1",
        kSecAttrAccount as String: "current-local-only",
        kSecAttrSynchronizable as String: false
    ]
    private let key: SymmetricKey
    private(set) var manifest: Manifest

    static var exists: Bool { FileManager.default.fileExists(atPath: folder.path) }

    static func start(_ header: FieldJournal.Header) throws -> Self {
        guard header.localConsent, !exists else { throw Problem.occupied }
        let key = SymmetricKey(size: .bits256)
        var insert = keyQuery
        insert[kSecAttrAccessible as String] = kSecAttrAccessibleWhenUnlockedThisDeviceOnly
        insert[kSecValueData as String] = key.withUnsafeBytes { Data($0) }
        // Keychain items may outlive an app install. Only purge a key when no vault exists.
        try removeKey()
        guard SecItemAdd(insert as CFDictionary, nil) == errSecSuccess else { throw Problem.unavailable }
        do {
            var root = folder
            try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true,
                                                    attributes: [.protectionKey: FileProtectionType.complete])
            var options = URLResourceValues()
            options.isExcludedFromBackup = true
            try root.setResourceValues(options)
            return Self(key: key, manifest: Manifest(header: header))
        } catch {
            try? erase()
            throw error
        }
    }

    static func open() throws -> Self? {
        guard exists else { return nil }
        var query = keyQuery
        query[kSecReturnData as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitOne
        var item: CFTypeRef?
        guard SecItemCopyMatching(query as CFDictionary, &item) == errSecSuccess,
              let data = item as? Data, data.count == 32 else { throw Problem.unavailable }
        let key = SymmetricKey(data: data)
        let state: Manifest = try read(head, key: key, label: context)
        guard state.header.schema == 1, state.header.localConsent, state.header.lifetimeHours == 24,
              (0...(FieldJournal.maximumEntries / chunkSize)).contains(state.committed),
              state.pending.count < chunkSize, (1...FieldJournal.maximumEntries).contains(state.count)
        else { throw Problem.damaged }
        let now = Date()
        // A backwards wall-clock jump withholds the archive without destroying it.
        guard now >= state.header.started else { throw Problem.unavailable }
        guard state.header.isCurrent(at: now) else { try erase(); return nil }
        return Self(key: key, manifest: state)
    }

    static func expireIfNeeded() {
        // Never turn a transient locked-data failure into a destructive action.
        _ = try? open()
    }

    static func erase() throws {
        try removeKey()
        if exists { try FileManager.default.removeItem(at: folder) }
    }

    private static func removeKey() throws {
        let result = SecItemDelete(keyQuery as CFDictionary)
        guard result == errSecSuccess || result == errSecItemNotFound else { throw Problem.unavailable }
    }

    private static func read<T: Decodable>(_ url: URL, key: SymmetricKey, label: Data) throws -> T {
        let values = try url.resourceValues(forKeys: [.fileSizeKey, .isRegularFileKey, .isSymbolicLinkKey])
        guard values.isRegularFile == true, values.isSymbolicLink != true,
              let size = values.fileSize, (28...65536).contains(size) else { throw Problem.damaged }
        let box = try AES.GCM.SealedBox(combined: Data(contentsOf: url))
        let bytes = try AES.GCM.open(box, using: key, authenticating: label)
        return try JSONDecoder().decode(T.self, from: bytes)
    }

    private func write<T: Encodable>(_ object: T, to url: URL, label: Data) throws {
        let bytes = try JSONEncoder().encode(object)
        guard let encrypted = try AES.GCM.seal(bytes, using: key, authenticating: label).combined,
              encrypted.count <= 65536 else { throw Problem.damaged }
        try encrypted.write(to: url, options: [.atomic, .completeFileProtection])
    }

    private func chunk(_ number: Int) -> (URL, Data) {
        let label = manifest.header.session.uuidString + "/" + String(number)
        return (Self.folder.appending(path: "part-\(number).sealed"), Data(label.utf8))
    }

    mutating func save(_ record: FieldJournal.Record) throws {
        guard record.sequence == manifest.count, record.sequence < FieldJournal.maximumEntries else { throw Problem.damaged }
        var next = manifest
        next.pending.append(record)
        if next.pending.count == Self.chunkSize {
            let (file, label) = chunk(next.committed)
            try write(next.pending, to: file, label: label)
            next.pending = []
            next.committed += 1
        }
        try write(next, to: Self.head, label: Self.context)
        manifest = next
    }

    func records() throws -> [FieldJournal.Record] {
        guard manifest.header.isCurrent(at: Date()) else { throw FieldJournal.Issue.expired }
        var result = [FieldJournal.Record]()
        for number in 0..<manifest.committed {
            let (file, label) = chunk(number)
            let rows: [FieldJournal.Record] = try Self.read(file, key: key, label: label)
            guard rows.count == Self.chunkSize else { throw Problem.damaged }
            result.append(contentsOf: rows)
        }
        result.append(contentsOf: manifest.pending)
        guard result.first?.event == .start, result.enumerated().allSatisfy({ $0.offset == $0.element.sequence }) else {
            throw Problem.damaged
        }
        return result
    }
}
