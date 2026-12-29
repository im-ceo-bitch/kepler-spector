import Foundation
#if os(Linux)
import FoundationNetworking
#endif

private final class Airplane: URLProtocol {
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() { client?.urlProtocol(self, didFailWithError: URLError(.notConnectedToInternet)) }
    override func stopLoading() {}
}

@main
enum AtlasOfflineChecks {
    static let fm = FileManager.default

    static func validate(_ catalog: AtlasCatalog, _ region: AtlasCatalog.Region) async throws -> Int {
        let path = catalog.pack!.directory
        let db = try catalog.database(region)
        precondition(db.path.hasPrefix(path.path))
        let index = try AtlasIndex(catalog: catalog, region: region)
        try await index.validate()
        for scene in catalog.display.scenes where scene.region == region.id {
            let point = GeoPoint(latitude: scene.center[1], longitude: scene.center[0])
            let loaded = try await index.coverage(at: point, zoom: scene.zoom)
            precondition(loaded == .local)
        }
        if region.id == "uz-tashkent" {
            let hits = try await index.search("Fidoiylar 29")
            precondition(!hits.isEmpty)
        }
        var styles = 0
        for language in region.locales {
            for driving in (region.overview ? [false] : [false, true]) {
                for dark in [true, false] {
                    let url = try await catalog.renderStyle(region, language: language, dark: dark, driving: driving)
                    let style = try JSONSerialization.jsonObject(with: Data(contentsOf: url)) as! [String: Any]
                    let sources = style["sources"] as! [String: [String: Any]]
                    let source = sources["spector"]!["url"] as! String
                    precondition(url.isFileURL && source.hasPrefix("mbtiles://") && source.contains(path.lastPathComponent))
                    precondition((style["glyphs"] as! String).hasPrefix("file://"))
                    styles += 1
                }
            }
        }
        if !region.overview {
            let routing = catalog.root.deletingLastPathComponent().appendingPathComponent("SpectorRouting")
            try await AtlasDriveChecks.checkRoutes(catalog, routing: routing, only: region.id)
        }
        return styles
    }

    @MainActor static func wait(_ model: AtlasOfflineModel) async throws {
        for _ in 0..<3_000 {
            if !model.refreshing, model.busyID == nil { return }
            try await Task.sleep(nanoseconds: 10_000_000)
        }
        preconditionFailure("Offline job stalled")
    }

    static func releaseReaders(_ vault: AtlasOfflineVault, _ id: String) async throws {
        for _ in 0..<150 {
            if try await vault.finishRemoval(id) { return }
            try await Task.sleep(nanoseconds: 10_000_000)
        }
        preconditionFailure("Reader leaked")
    }

    @MainActor static func main() async throws {
        let args = CommandLine.arguments
        let atlas = try AtlasCatalog(root: URL(fileURLWithPath: args[1], isDirectory: true))
        let site = URL(fileURLWithPath: args[2], isDirectory: true)
        let root = URL(fileURLWithPath: args[3], isDirectory: true)
        let overview = atlas.regions.first(where: { $0.overview })!
        precondition(atlas.preview && !fm.fileExists(atPath: root.path))
        let original = try AtlasCatalog(root: URL(fileURLWithPath: "Spector/Resources/SpectorAtlas", isDirectory: true))
        let bundled = AtlasOfflineModel(vault: nil)
        bundled.configure(original)
        bundled.refresh()
        precondition(!bundled.remote && bundled.rows.count == 3 && bundled.rows.allSatisfy { $0.state == .bundled })
        func file(_ region: AtlasCatalog.Region) -> URL {
            site.appendingPathComponent("releases/" + AtlasPackPolicy(region.id)!.zipHash + "/offline.zip")
        }

        var styles = 0
        for region in atlas.regions {
            let policy = AtlasPackPolicy(region.id)!
            let extra = policy.requiredBytes(partial: 0, importing: false) - policy.requiredBytes(partial: 0, importing: true)
            precondition(extra == policy.bytes && policy.requiredBytes(partial: policy.bytes, importing: false) > policy.installedBytes)
            let writer = AtlasOfflineVault(base: root)
            let empty = try await writer.open(atlas, region: region)
            precondition(empty.pack == nil)
            let folder = root.appendingPathComponent(region.id)
            let orphan = folder.appendingPathComponent(UUID().uuidString)
            try fm.createDirectory(at: orphan, withIntermediateDirectories: true)
            let archive = file(region)
            try await writer.importFile(archive, catalog: atlas, region: region)
            let vault = AtlasOfflineVault(base: root)
            let facts = try await vault.inspect(atlas, region: region, item: nil)
            print(region.id, facts.disk, "bytes including activation")
            precondition(facts.installed && !facts.damaged && facts.disk > policy.installedBytes && facts.partial == 0)
            precondition(!fm.fileExists(atPath: orphan.path))
            var selected: AtlasCatalog? = try await vault.open(atlas, region: region)
            let old = selected!.pack!.directory
            styles += try await validate(selected!, region)
            do {
                try await vault.importFile(file(region.overview ? atlas.regions[0] : overview), catalog: atlas, region: region)
                preconditionFailure("Wrong region accepted")
            } catch AtlasPackArchive.Failure.invalid {}
            let after = try await vault.open(atlas, region: region).pack!.directory
            precondition(after == old)
            if region.overview {
                selected = nil
                try await vault.importFile(archive, catalog: atlas, region: region)
                let next = try await vault.open(atlas, region: region).pack!.directory
                precondition(next != old)
                let manifest = next.appendingPathComponent("SpectorAtlas/atlas.json")
                var bytes = try Data(contentsOf: manifest)
                bytes[0] ^= 1
                try bytes.write(to: manifest)
                let reboot = AtlasOfflineVault(base: root)
                let recovered = try await reboot.open(atlas, region: region).pack!.directory
                precondition(recovered == old && !fm.fileExists(atPath: next.path))
                try bytes.write(to: old.appendingPathComponent("SpectorAtlas/atlas.json"))
                let broken = try await reboot.inspect(atlas, region: region, item: nil)
                precondition(broken.damaged && !broken.installed)
                try await reboot.remove(region.id)
                try await releaseReaders(reboot, region.id)
            } else {
                try await vault.remove(region.id)
                let hidden = try await vault.open(atlas, region: region)
                let released = try await vault.finishRemoval(region.id)
                precondition(hidden.pack == nil && !released && fm.fileExists(atPath: old.path))
                withExtendedLifetime(selected) {}
                selected = nil
                try await releaseReaders(vault, region.id)
            }
            precondition(!fm.fileExists(atPath: old.path) && fm.fileExists(atPath: archive.path))
            let compact = try AtlasIndex(catalog: atlas, region: region)
            try await compact.validate()
            let withoutTiles = try await compact.coverage(at: region.anchor, zoom: 16)
            precondition(withoutTiles == .onlineRequired)
        }
        precondition(styles == 28)

        try await transfer(atlas, root: root, archive: file(overview))

        // A stand with no available catalogue must still allow import from Files.
        let model = AtlasOfflineModel(vault: AtlasOfflineVault(base: root))
        let stand = try Data(contentsOf: atlas.vision.appendingPathComponent("stand.json"))
        model.configure(atlas, client: AtlasPackClient(catalog: atlas, settings: stand, protocolClass: Airplane.self)!)
        let id = overview.id
        func row() -> AtlasOfflineRow { model.rows.first { $0.id == id }! }
        model.refresh()
        try await wait(model)
        precondition(row().state == .unavailable)
        model.importPack(id, from: file(overview))
        try await wait(model)
        precondition(row().state == .installed && model.revision(id) == 1)
        precondition(model.beginGuidance(id))
        model.remove(id)
        precondition(model.busyID == nil)
        model.endGuidance(id)
        model.remove(id)
        try await wait(model)
        precondition(row().state == .unavailable && row().diskBytes == 0 && model.revision(id) == 2)
        print("PASS: \(styles) local styles, three imports, cold restarts, corruption, rollback, stale readers, deletion, offline guidance and model")
    }
}
