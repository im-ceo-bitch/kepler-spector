import Foundation
import Observation

struct AtlasOfflineRow: Identifiable, Sendable {
    enum State: Equatable, Sendable {
        case bundled, available, unavailable, downloading, paused, checking, installed, damaged, removing
    }
    let region: AtlasCatalog.Region
    var id: String { region.id }
    var state: State
    var downloadBytes: Int64?
    var installedBytes: Int64?
    var partialBytes: Int64 = 0
    var diskBytes: Int64 = 0
    var canResume = false
    var errorKey: String?
}

/// One transfer per app, independent of the sheet. Only opening the sheet
/// asks for a remote directory. Ordinary launches consult local storage only.
@Observable @MainActor
final class AtlasOfflineModel {
    static let shared = AtlasOfflineModel(vault: .application())
    var hasStorage: Bool { vault != nil }
    private let vault: AtlasOfflineVault?
    @ObservationIgnored private var catalog: AtlasCatalog?
    @ObservationIgnored private var client: AtlasPackClient?
    @ObservationIgnored private var listing: [String: AtlasPackDescriptor] = [:]
    @ObservationIgnored private var inspection: Task<Void, Never>?
    @ObservationIgnored private var operation: Task<Void, Never>?
    @ObservationIgnored private var scanID = UUID()
    @ObservationIgnored private var jobID = UUID()
    private var changes: [String: Int] = [:]
    private(set) var rows: [AtlasOfflineRow] = []
    private(set) var freeBytes: Int64?
    private(set) var busyID: String?
    private(set) var activeRegionID: String?
    private(set) var errorKey: String?
    private(set) var refreshing = false
    private(set) var remote = false

    init(vault: AtlasOfflineVault?) { self.vault = vault }

    func configure(_ base: AtlasCatalog, client stand: AtlasPackClient? = nil) {
        guard catalog == nil, base.pack == nil else { return }
        catalog = base
        #if DEBUG
        remote = base.preview
        if remote { client = stand ?? AtlasPackClient(catalog: base) }
        #endif
        let order = ["sa-riyadh-ruh", "uz-tashkent", "sa-national"]
        rows = order.compactMap { id in
            guard let region = base.regions.first(where: { $0.id == id }) else { return nil }
            return AtlasOfflineRow(region: region, state: remote ? .checking : .bundled,
                                   installedBytes: remote ? AtlasPackPolicy(id)?.installedBytes : nil)
        }
    }

    func revision(_ id: String) -> Int { changes[id] ?? 0 }
    func beginGuidance(_ id: String) -> Bool {
        guard activeRegionID == nil, busyID != id else { return false }
        activeRegionID = id
        return true
    }
    func endGuidance(_ id: String) {
        if activeRegionID == id { activeRegionID = nil }
    }

    func open(_ base: AtlasCatalog, region: AtlasCatalog.Region) async throws -> AtlasCatalog {
        configure(base)
        guard remote, let vault, base.preview else { return base }
        do { return try await vault.open(base, region: region) }
        catch is CancellationError { throw CancellationError() }
        catch {
            // Only the pinned Spector online renderer can replace an unusable
            // local pack. Addresses and favorites still use their own indexes.
            if let index = index(region.id) {
                rows[index].state = .damaged
                rows[index].errorKey = "offline.error.integrity"
            }
            return base
        }
    }

    private func index(_ id: String) -> Int? { rows.firstIndex { $0.id == id } }

    func refresh() {
        guard remote, let catalog, busyID == nil else { return }
        guard let vault else {
            errorKey = "offline.error.storage"
            for i in rows.indices { rows[i].state = .unavailable }
            return
        }
        inspection?.cancel()
        scanID = UUID()
        let attempt = scanID
        refreshing = true
        errorKey = nil
        inspection = Task {
            defer { if scanID == attempt { refreshing = false } }
            await scan(vault, base: catalog, token: attempt)
            guard !Task.isCancelled, scanID == attempt else { return }
            guard let client else { errorKey = "offline.error.catalog"; return }
            do {
                let items = try await client.listing()
                guard scanID == attempt, !Task.isCancelled else { return }
                guard items.count == rows.count,
                      items.allSatisfy({ AtlasPackPolicy($0.regionID)?.accepts($0) == true }) else {
                    errorKey = "offline.error.catalog"
                    return
                }
                listing = Dictionary(uniqueKeysWithValues: items.map { ($0.regionID, $0) })
                await scan(vault, base: catalog, token: attempt)
            } catch {
                guard !Task.isCancelled, scanID == attempt else { return }
                errorKey = "offline.error.list"
            }
        }
    }

    private func scan(_ vault: AtlasOfflineVault, base: AtlasCatalog, token: UUID) async {
        let available = await vault.freeBytes()
        guard token == scanID, !Task.isCancelled else { return }
        freeBytes = available
        for i in rows.indices {
            let region = rows[i].region
            let item = listing[region.id]
            do {
                let facts = try await vault.inspect(base, region: region, item: item)
                guard token == scanID, !Task.isCancelled else { return }
                let state: AtlasOfflineRow.State
                if facts.removing { state = .removing }
                else if facts.damaged { state = .damaged }
                else if facts.installed { state = .installed }
                else if facts.partial > 0 { state = .paused }
                else { state = item == nil ? .unavailable : .available }
                let prior = rows[i].state
                rows[i] = .init(region: region, state: state, downloadBytes: item?.bytes,
                                installedBytes: AtlasPackPolicy(region.id)?.installedBytes,
                                partialBytes: facts.partial, diskBytes: facts.disk, canResume: facts.resumable)
                if prior == .installed && state == .damaged { changes[region.id, default: 0] += 1 }
            } catch {
                guard token == scanID, !Task.isCancelled else { return }
                rows[i].state = .unavailable
                rows[i].errorKey = "offline.error.storage"
            }
        }
    }

    func download(_ id: String, cellular: Bool) {
        guard let client, let item = listing[id] else { return }
        start(id, task: .network(client, item, cellular))
    }

    func importPack(_ id: String, from url: URL) { start(id, task: .file(url)) }
    func remove(_ id: String) { start(id, task: .remove) }
    func pause() {
        guard let id = busyID, let i = index(id), rows[i].state == .downloading else { return }
        operation?.cancel()
    }

    private enum Action {
        case network(AtlasPackClient, AtlasPackDescriptor, Bool)
        case file(URL)
        case remove
    }

    private func start(_ id: String, task: Action) {
        guard remote, let vault, let catalog, busyID == nil, activeRegionID != id,
              let i = index(id) else { return }
        let region = rows[i].region
        let initial: AtlasOfflineRow.State
        switch task {
        case .network:
            guard [.paused, .available, .damaged].contains(rows[i].state) else { return }
            initial = .downloading
        case .file:
            guard [.paused, .available, .damaged, .unavailable].contains(rows[i].state) else { return }
            initial = .checking
        case .remove:
            guard [.paused, .installed, .damaged].contains(rows[i].state) else { return }
            initial = .removing
        }
        inspection?.cancel()
        refreshing = false
        errorKey = nil
        scanID = UUID()
        jobID = UUID()
        let job = jobID
        busyID = id
        rows[i].state = initial
        rows[i].errorKey = nil
        let other = max(0, rows[i].diskBytes - rows[i].partialBytes)
        operation = Task {
            var failure: String?
            do {
                switch task {
                case .network(let client, let item, let cellular):
                    try await vault.download(item, client: client, catalog: catalog, region: region, cellular: cellular,
                        progress: { [weak self] amount in
                            Task { @MainActor [weak self] in
                                guard let self, self.jobID == job, self.rows[i].state == .downloading else { return }
                                self.rows[i].partialBytes = amount
                                self.rows[i].diskBytes = other + amount
                            }
                        }, checking: { [weak self] in
                            Task { @MainActor [weak self] in
                                guard let self, self.jobID == job else { return }
                                self.rows[i].state = .checking
                            }
                        })
                    changes[id, default: 0] += 1
                case .file(let url):
                    try await vault.importFile(url, catalog: catalog, region: region)
                    changes[id, default: 0] += 1
                case .remove:
                    try await vault.remove(id)
                    changes[id, default: 0] += 1
                    // Avoid occupying the only transfer slot while a map in
                    // another sheet still owns this version.
                    if try await !vault.finishRemoval(id) { watchRemoval(id, vault: vault) }
                }
            } catch is CancellationError {
                // A user pause is an ordinary state, not a network warning.
            } catch {
                if !Task.isCancelled { failure = Self.message(error) }
            }
            finish(job, key: failure, index: i, vault: vault, base: catalog)
        }
    }

    private func watchRemoval(_ id: String, vault: AtlasOfflineVault) {
        Task { [weak self] in
            do {
                repeat {
                    try await Task.sleep(nanoseconds: 500_000_000)
                } while try await !vault.finishRemoval(id)
                guard let self, let i = self.index(id) else { return }
                while self.busyID != nil || self.refreshing {
                    try await Task.sleep(nanoseconds: 200_000_000)
                }
                guard self.rows[i].state == .removing, let base = self.catalog else { return }
                await self.scan(vault, base: base, token: self.scanID)
            } catch {
                guard let self, let i = self.index(id), self.rows[i].state == .removing else { return }
                self.rows[i].state = .damaged
                self.rows[i].errorKey = Self.message(error)
            }
        }
    }

    private func finish(_ job: UUID, key: String?, index: Int, vault: AtlasOfflineVault, base: AtlasCatalog) {
        guard jobID == job else { return }
        jobID = UUID()
        if rows[index].state == .downloading { rows[index].state = .checking }
        let token = scanID
        // Even a cancelled transfer must re-read the real partial length.
        operation = Task {
            await scan(vault, base: base, token: token)
            rows[index].errorKey = key
            busyID = nil
            operation = nil
        }
    }

    private static func message(_ error: Error) -> String {
        if (error as? POSIXError)?.code == .ENOSPC || (error as? CocoaError)?.code == .fileWriteOutOfSpace {
            return "offline.error.space"
        }
        switch error {
        case AtlasOfflineVault.Failure.space:
            return "offline.error.space"
        case AtlasPackClient.Failure.network, AtlasPackClient.Failure.unavailable: return "offline.error.network"
        case AtlasPackClient.Failure.invalidCatalog: return "offline.error.catalog"
        case AtlasPackClient.Failure.invalidResponse, AtlasPackArchive.Failure.invalid,
             AtlasFailure.index, AtlasFailure.catalog, AtlasOfflineVault.Failure.corrupt: return "offline.error.integrity"
        default: return "offline.error.storage"
        }
    }
}
