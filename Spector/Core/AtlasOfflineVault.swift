import Foundation

/// Private application storage. A single atomic record chooses the entire
/// version (map, fonts, sprites, styles and routing), never individual files.
actor AtlasOfflineVault {
    struct Facts: Sendable {
        var installed = false
        var damaged = false
        var removing = false
        var partial: Int64 = 0
        var disk: Int64 = 0
        var resumable = false
    }
    enum Failure: Error { case space, unavailable, corrupt, busy }
    private struct Selection: Codable {
        let current: UUID
        let previous: UUID?
    }
    private let base: URL
    private let fm = FileManager.default
    private var users: [URL: Int] = [:]
    private var retired = Set<URL>()
    private var verified: [URL: AtlasPackPolicy.Inventory] = [:]
    private var recovered = Set<String>()
    private var transferring = Set<String>()
    private var removals = Set<String>()

    init(base: URL) { self.base = base }

    static func application() -> AtlasOfflineVault? {
        guard let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first else { return nil }
        return AtlasOfflineVault(base: support.appendingPathComponent("SpectorOffline-v1", isDirectory: true))
    }

    private func ensure(_ url: URL) throws {
        guard url.isFileURL else { throw Failure.unavailable }
        try fm.createDirectory(at: url, withIntermediateDirectories: true)
        guard try fm.attributesOfItem(atPath: url.path)[.type] as? FileAttributeType == .typeDirectory else {
            throw Failure.unavailable
        }
    }

    private func folder(_ id: String) throws -> URL {
        guard AtlasPackPolicy(id) != nil else { throw Failure.unavailable }
        try ensure(base)
        #if os(iOS)
        var destination = base, flags = URLResourceValues()
        flags.isExcludedFromBackup = true
        try destination.setResourceValues(flags)
        try fm.setAttributes([.protectionKey: FileProtectionType.completeUntilFirstUserAuthentication], ofItemAtPath: base.path)
        #endif
        let directory = base.appendingPathComponent(id, isDirectory: true)
        try ensure(directory)
        return directory
    }

    private func version(_ folder: URL, _ token: UUID) -> URL {
        folder.appendingPathComponent(token.uuidString, isDirectory: true)
    }
    private func pointer(_ folder: URL) -> URL { folder.appendingPathComponent("current.json") }
    private func partial(_ folder: URL) -> URL { folder.appendingPathComponent("offline.part") }
    private func size(_ file: URL) -> Int64 {
        guard let info = try? fm.attributesOfItem(atPath: file.path),
              info[.type] as? FileAttributeType == .typeRegular else { return 0 }
        return (info[.size] as? NSNumber)?.int64Value ?? 0
    }
    private func usage(_ directory: URL) -> Int64 {
        guard let entries = fm.enumerator(at: directory, includingPropertiesForKeys: [.isRegularFileKey]) else { return 0 }
        var sum: Int64 = 0
        while let file = entries.nextObject() as? URL { sum += size(file) }
        return sum
    }
    func freeBytes() -> Int64? {
        guard (try? ensure(base)) != nil else { return nil }
        return (try? fm.attributesOfFileSystem(forPath: base.path)[.systemFreeSize] as? NSNumber)?.int64Value
    }

    private func selection(_ folder: URL) throws -> Selection? {
        let path = pointer(folder)
        guard fm.fileExists(atPath: path.path) else { return nil }
        guard (1...1024).contains(size(path)),
              let result = try? JSONDecoder().decode(Selection.self, from: Data(contentsOf: path)),
              result.current != result.previous else { throw Failure.corrupt }
        return result
    }

    private func activate(_ entry: Selection, in folder: URL) throws {
        try JSONEncoder().encode(entry).write(to: pointer(folder), options: .atomic)
    }

    private func discardTransfer(_ folder: URL) throws {
        let file = partial(folder)
        for item in [file, file.appendingPathExtension("resume")] where fm.fileExists(atPath: item.path) {
            try fm.removeItem(at: item)
        }
    }

    private func retire(_ path: URL) throws {
        if users[path, default: 0] > 0 { retired.insert(path); return }
        if fm.fileExists(atPath: path.path) { try fm.removeItem(at: path) }
        let cache = fm.temporaryDirectory.appendingPathComponent("spector-atlas").appendingPathComponent(path.lastPathComponent)
        try? fm.removeItem(at: cache)
        verified[path] = nil
        retired.remove(path)
    }

    // A crash can leave a fully or partially inflated version, but cannot
    // make it current. Only UUID directories owned by this store are pruned.
    private func recover(_ directory: URL, id: String) throws {
        guard !recovered.contains(id) else { return }
        let entry = try selection(directory)
        if !transferring.contains(id), size(partial(directory)) == 0 {
            try? discardTransfer(directory)
        }
        for name in try fm.contentsOfDirectory(atPath: directory.path) {
            guard let token = UUID(uuidString: name), token.uuidString == name,
                  token != entry?.current, token != entry?.previous else { continue }
            try retire(version(directory, token))
        }
        if entry != nil, size(partial(directory)) == AtlasPackPolicy(id)?.bytes {
            try? discardTransfer(directory)
        }
        recovered.insert(id)
    }

    private func resolve(_ directory: URL, catalog: AtlasCatalog, region: AtlasCatalog.Region,
                         policy: AtlasPackPolicy) throws -> URL? {
        try recover(directory, id: region.id)
        guard let entry = try selection(directory) else { return nil }
        let url = version(directory, entry.current)
        do {
            verified[url] = try policy.verify(url, catalog: catalog, region: region, cached: verified[url])
            return url
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            guard let prior = entry.previous else { throw Failure.corrupt }
            let fallback = version(directory, prior)
            verified[fallback] = try policy.verify(fallback, catalog: catalog, region: region)
            try Task.checkCancellation()
            try activate(Selection(current: prior, previous: nil), in: directory)
            try? retire(url)
            return fallback
        }
    }

    func open(_ catalog: AtlasCatalog, region: AtlasCatalog.Region) throws -> AtlasCatalog {
        try Task.checkCancellation()
        guard let policy = AtlasPackPolicy(region.id), catalog.regions.contains(region),
              !removals.contains(region.id) else { return catalog }
        let directory = try folder(region.id)
        guard let url = try resolve(directory, catalog: catalog, region: region, policy: policy) else { return catalog }
        users[url, default: 0] += 1
        return catalog.using(AtlasPackLease(regionID: region.id, directory: url) { [weak self] in
            Task { await self?.release(url) }
        })
    }

    private func release(_ path: URL) {
        guard let count = users[path] else { return }
        if count > 1 { users[path] = count - 1; return }
        users[path] = nil
        if retired.contains(path) {
            try? retire(path)
            let id = path.deletingLastPathComponent().lastPathComponent
            if removals.contains(id) { _ = try? finishRemoval(id) }
        }
    }

    func inspect(_ catalog: AtlasCatalog, region: AtlasCatalog.Region, item: AtlasPackDescriptor?) throws -> Facts {
        let directory = try folder(region.id)
        guard let policy = AtlasPackPolicy(region.id) else { throw Failure.unavailable }
        var result = Facts()
        if removals.contains(region.id) {
            result.removing = try !finishRemoval(region.id)
            result.disk = usage(directory)
            return result
        }
        do {
            result.installed = try resolve(directory, catalog: catalog, region: region, policy: policy) != nil
        } catch is CancellationError { throw CancellationError() }
        catch { result.damaged = true }
        result.disk = usage(directory)
        result.partial = size(partial(directory))
        if let item, policy.accepts(item) {
            result.resumable = result.partial == policy.bytes || AtlasPackClient.canResume(item, at: partial(directory))
        }
        if result.disk > 0 && !result.installed && result.partial == 0 && !transferring.contains(region.id) {
            result.damaged = true
        }
        return result
    }

    func download(_ item: AtlasPackDescriptor, client: AtlasPackClient, catalog: AtlasCatalog, region: AtlasCatalog.Region,
                  cellular: Bool, progress: @escaping @Sendable (Int64) -> Void,
                  checking: @escaping @Sendable () -> Void) async throws {
        guard let policy = AtlasPackPolicy(region.id), policy.accepts(item),
              catalog.regions.contains(region), !removals.contains(region.id),
              transferring.insert(region.id).inserted else { throw Failure.busy }
        defer { transferring.remove(region.id) }
        let directory = try folder(region.id)
        let file = partial(directory)
        let offset = size(file)
        let usable = offset == item.bytes || AtlasPackClient.canResume(item, at: file) ? offset : 0
        try requireSpace(policy.requiredBytes(partial: usable, importing: false))
        if usable != item.bytes {
            do { try await client.download(item, to: file, cellular: cellular, progress: progress) }
            catch {
                if size(file) == 0 { try? discardTransfer(directory) }
                throw error
            }
        }
        try Task.checkCancellation()
        checking()
        do {
            try install(file, catalog: catalog, region: region, policy: policy, directory: directory)
        } catch AtlasPackArchive.Failure.invalid {
            try? discardTransfer(directory)
            throw Failure.corrupt
        }
    }

    /// A local copy from Files must pass the same pin and all inner checks as
    /// a network response. The original document is never moved or modified.
    func importFile(_ file: URL, catalog: AtlasCatalog, region: AtlasCatalog.Region) throws {
        guard let policy = AtlasPackPolicy(region.id), catalog.regions.contains(region),
              !removals.contains(region.id), transferring.insert(region.id).inserted else { throw Failure.busy }
        defer { transferring.remove(region.id) }
        guard file.isFileURL else { throw Failure.unavailable }
        #if os(iOS)
        let access = file.startAccessingSecurityScopedResource()
        defer { if access { file.stopAccessingSecurityScopedResource() } }
        #endif
        try install(file, catalog: catalog, region: region, policy: policy, directory: folder(region.id))
    }

    private func requireSpace(_ minimum: Int64) throws {
        guard let free = freeBytes(), free >= minimum else { throw Failure.space }
    }

    private func install(_ file: URL, catalog: AtlasCatalog, region: AtlasCatalog.Region,
                         policy: AtlasPackPolicy, directory: URL) throws {
        try Task.checkCancellation()
        try requireSpace(policy.requiredBytes(partial: 0, importing: true))
        let token = UUID()
        let stage = version(directory, token)
        var committed = false
        defer { if !committed { try? retire(stage) } }
        try AtlasPackArchive.extract(file, to: stage, regionID: region.id, bytes: policy.bytes,
                                     installedBytes: policy.installedBytes, sha256: policy.zipHash)
        let inventory = try policy.verify(stage, catalog: catalog, region: region)
        let old = try? selection(directory)
        var backup: UUID?
        if let old {
            for candidate in [old.current, old.previous].compactMap({ $0 }) {
                let url = version(directory, candidate)
                if (try? policy.verify(url, catalog: catalog, region: region, cached: verified[url])) != nil {
                    backup = candidate
                    break
                }
            }
        }
        try Task.checkCancellation()
        try activate(Selection(current: token, previous: backup), in: directory)
        committed = true
        verified[stage] = inventory
        try? discardTransfer(directory)
        recovered.remove(region.id)
        try? recover(directory, id: region.id)
    }

    // First unpublish. Readers already holding the old directory keep it
    // until their renderer is dismantled, including an in-flight style load.
    func remove(_ id: String) throws {
        guard !transferring.contains(id) else { throw Failure.busy }
        let directory = try folder(id)
        let current = pointer(directory)
        if fm.fileExists(atPath: current.path) { try fm.removeItem(at: current) }
        removals.insert(id)
        recovered.remove(id)
        try discardTransfer(directory)
        try finishRemoval(id)
    }

    @discardableResult func finishRemoval(_ id: String) throws -> Bool {
        guard removals.contains(id) else { return true }
        let directory = try folder(id)
        var waiting = false
        for item in try fm.contentsOfDirectory(atPath: directory.path) {
            guard let token = UUID(uuidString: item), token.uuidString == item else { throw Failure.corrupt }
            let path = version(directory, token)
            try retire(path)
            if retired.contains(path) { waiting = true }
        }
        if !waiting {
            try fm.removeItem(at: directory)
            removals.remove(id)
        }
        return !waiting
    }
}
