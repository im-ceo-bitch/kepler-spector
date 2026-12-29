import Foundation
#if os(Linux)
import FoundationNetworking
#endif

extension AtlasOfflineChecks {
    // Supply the real ZIP and the app's pinned metadata via an isolated protocol.
    // No host, taxi session or IP access is needed, even with no preview site.
    @MainActor static func transfer(_ catalog: AtlasCatalog, root: URL, archive: URL) async throws {
        let id = "sa-national"
        let mock = MockStand.mock
        let base = "https://maps.invalid/fixture/"
        let model = AtlasOfflineModel(vault: AtlasOfflineVault(base: root))
        typealias Row = [String: Any]
        let config = try JSONSerialization.jsonObject(with: Data(contentsOf: catalog.root.appendingPathComponent("atlas.json"))) as! Row
        var rows = config["regions"] as! [Row]
        for i in rows.indices {
            let item = AtlasPackPolicy(rows[i]["id"] as! String)!
            let path = "releases/" + item.zipHash + "/"
            rows[i]["online"] = ["root": path, "tiles": path + "XYZ/{z}/{x}/{y}.pbf", "scheme": "xyz"]
            rows[i]["offline"] = ["bytes": item.bytes, "installed_bytes": item.installedBytes, "sha256": item.zipHash, "path": path + "offline.zip"] as Row
        }
        let listing = try PackClientChecks.encode(["schema": "spector.regions.v1", "regions": rows] as Row)
        let online = try PackClientChecks.encode(["schema": "spector.online.v1", "catalog_sha256": PassengerDigest.hex(listing),
                                                  "catalog": base + "catalog.json"])
        let settings = try PackClientChecks.encode(["base": base, "sha256": PassengerDigest.hex(online)])
        for (name, data) in [("online.json", online), ("catalog.json", listing)] {
            mock.add(name, .init(headers: ["Content-Type": "application/json", "Content-Length": String(data.count)], body: data))
        }
        model.configure(catalog, client: AtlasPackClient(catalog: catalog, settings: settings, protocolClass: MockStand.self)!)
        func row() -> AtlasOfflineRow { model.rows.first { $0.id == id }! }
        model.refresh()
        try await wait(model)
        precondition(row().state == .available && mock.complete() && mock.logs().count == 2)
        let data = try Data(contentsOf: archive)
        let cut = 1_048_576
        let tag = "\"" + PassengerDigest.hex(data) + "\""
        var headers = ["Content-Type": "application/zip", "Content-Length": "\(data.count)", "ETag": tag, "Accept-Ranges": "bytes"]
        mock.add("offline.zip", .init(headers: headers, body: data.prefix(cut), waitForCancellation: true))
        model.download(id, cellular: false)
        for _ in 0..<500 {
            if row().partialBytes > 0 { break }
            try await Task.sleep(nanoseconds: 10_000_000)
        }
        precondition(row().partialBytes > 0 && model.busyID == id)
        model.pause()
        model.pause()
        try await wait(model)
        precondition(row().state == .paused && row().canResume && row().errorKey == nil)
        let offset = Int(row().partialBytes)
        precondition((1...cut).contains(offset))
        headers["Content-Range"] = "bytes \(offset)-\(data.count-1)/\(data.count)"
        headers["Content-Length"] = "\(data.count-offset)"
        mock.add("offline.zip", .init(code: 206, headers: headers, body: data.subdata(in: offset..<data.count)))
        model.download(id, cellular: false)
        try await wait(model)
        precondition(mock.logs().last?.value(forHTTPHeaderField: "Range") == "bytes=\(offset)-")
        precondition(row().state == .installed && row().partialBytes == 0 && model.revision(id) == 1)
        var active: AtlasCatalog? = try await model.open(catalog, region: row().region)
        let retired = active!.pack!.directory
        model.remove(id)
        try await wait(model)
        precondition(row().state == .removing && fm.fileExists(atPath: retired.path))
        withExtendedLifetime(active) {}
        active = nil
        for _ in 0..<200 {
            if row().state == .available { break }
            try await Task.sleep(nanoseconds: 10_000_000)
        }
        precondition(row().state == .available && row().diskBytes == 0 && !fm.fileExists(atPath: retired.path))
        precondition(mock.complete() && mock.logs().count == 4)
        print("PASS: directory → real ZIP → pause at \(offset) → 206 → verified → mounted → deferred delete")
    }
}
