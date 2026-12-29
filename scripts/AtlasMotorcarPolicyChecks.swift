import Foundation

/// Exercise the actual loader, including wrong versions and a damaged file.
/// Fingerprints are the expanded Python flags, independent of the Swift decoder.
@main
enum AtlasMotorcarPolicyChecks {
    static func reject(_ directory: URL, _ region: AtlasCatalog.Region, _ count: Int) throws {
        do {
            _ = try AtlasMotorcarPolicy(directory: directory, region: region, edgeCount: count)
            preconditionFailure("Invalid policy accepted")
        } catch AtlasRoutingError.unavailable {}
    }

    static func main() async throws {
        let catalog = try AtlasCatalog(root: URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true))
        let routing = URL(fileURLWithPath: CommandLine.arguments[2], isDirectory: true)
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        let scratch = root.appendingPathComponent("SpectorRouting", isDirectory: true)
        let scratchFiles = root.appendingPathComponent("SpectorVision/motorcar", isDirectory: true)
        try FileManager.default.createDirectory(at: scratch, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        try FileManager.default.createDirectory(at: scratchFiles, withIntermediateDirectories: true)
        let expected: [String:(Int, String)] = [
            "sa-riyadh-ruh": (779231, "a760bc0be0491a6cfcd8983ffb571571e923749105dfa7af4e053c0fed0b234f"),
            "uz-tashkent": (543844, "0b5f550264d207d4d3b0256c2189186415b4458afb4dc4eabbf377e45da35a26")
        ]
        var checked = 0
        for region in catalog.regions {
            guard let (count, digest) = expected[region.id] else {
                try reject(routing, region, 1)
                continue
            }
            checked += 1
            let policy = try AtlasMotorcarPolicy(directory: routing, region: region, edgeCount: count)
            precondition(policy.edgeCount == count && policy.graph == region.graph_sha256)
            var flags = Data()
            flags.reserveCapacity(count)
            for edge in 0..<count {
                var bits: UInt8 = policy.allows(edge) ? 0 : 1
                if policy.roundabout(edge) { bits |= 2 }
                if policy.link(edge) { bits |= 4 }
                if policy.motorway(edge) { bits |= 8 }
                if policy.junction(edge) { bits |= 16 }
                if policy.miniRoundabout(edge) { bits |= 32 }
                if policy.toll(edge) { bits |= 64 }
                flags.append(bits)
            }
            precondition(PassengerDigest.hex(flags) == digest)
            for edge in [Int.min, -1, count, Int.max] {
                precondition(!policy.allows(edge) && !policy.junction(edge) && !policy.roundabout(edge))
            }
            if region.id == "sa-riyadh-ruh" {
                precondition((567963...568000).allSatisfy { !policy.allows($0) }) // BRT
                // The first gate is marked unlocked with motor access.
                // The other two only have access=yes and stay closed.
                precondition(policy.allows(477980) && !policy.allows(479284) && !policy.allows(479287))
            }
            try reject(routing, region, count + 1)
            let wrong = AtlasCatalog.Region(id: region.id, bounds: region.bounds, center: region.center,
                minzoom: region.minzoom, maxzoom: region.maxzoom, locales: region.locales,
                attribution: region.attribution, archive_sha256: region.archive_sha256,
                mbtiles_sha256: region.mbtiles_sha256, graph_sha256: String(repeating: "0", count: 64))
            try reject(routing, wrong, count)
            try reject(scratch, region, count)
            let filename = region.id + ".json"
            let src = routing.deletingLastPathComponent().appendingPathComponent("SpectorVision/motorcar/" + filename)
            let dst = scratchFiles.appendingPathComponent(filename)
            var damaged = try Data(contentsOf: src)
            damaged[damaged.count-1] = 32 // valid JSON, different fingerprint
            try damaged.write(to: dst)
            try reject(scratch, region, count)
            // Missing or invalid policy must never change the route profile.
            try FileManager.default.copyItem(at: routing.appendingPathComponent(region.id + ".sgr"),
                                             to: scratch.appendingPathComponent(region.id + ".sgr"))
            do {
                let b = GeoPoint(latitude: region.anchor.latitude + 0.003, longitude: region.anchor.longitude)
                _ = try await AtlasRouting(directory: scratch).carPlan(region: region, from: region.anchor, to: b)
                preconditionFailure("Missing filter accepted")
            } catch AtlasRoutingError.unavailable {}
            try FileManager.default.removeItem(at: dst)
            try FileManager.default.createSymbolicLink(at: dst, withDestinationURL: src)
            try reject(scratch, region, count)
            print("PASS motorcar", region.id, count, "edge flags, bounds, BRT, unknown release, missing/damaged/symlink policy")
        }
        precondition(checked == expected.count)
    }
}
