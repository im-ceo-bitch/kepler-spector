import Foundation

/// Offline car subset for known pilot releases. The SGR owns topology and
/// legal turn states. These immutable flags can only remove directed edges.
/// Loaded by AtlasRouting away from the main actor, once per graph switch.
struct AtlasMotorcarPolicy: Sendable {
    private static let pins = [
        "sa-riyadh-ruh": "b7a20c90e5263c74be83149efca1cd7b056e286da0d8bfc1c2cfc1fcf7a65bb4",
        "uz-tashkent": "d1ee3daf7dc28d8049ebf6d13ebd8960e7580cad3781572a7a5f4da535d17583"
    ]

    private struct Table: Decodable {
        let schema: Int
        let region, graph_sha256, archive_sha256: String
        let edges: Int
        let packed: Data
    }

    let graph: String
    private let flags: [UInt8]
    var edgeCount: Int { flags.count }

    /// Directory is the SpectorRouting folder used to authenticate the SGR.
    init(directory: URL, region: AtlasCatalog.Region, edgeCount: Int) throws {
        try Task.checkCancellation()
        guard directory.isFileURL, !region.overview, let digest = Self.pins[region.id],
              (1...1_000_000).contains(edgeCount) else { throw AtlasRoutingError.unavailable }
        let path = directory.deletingLastPathComponent().appendingPathComponent("SpectorVision", isDirectory: true)
            .appendingPathComponent("motorcar", isDirectory: true).appendingPathComponent(region.id + ".json")
        guard let meta = try? path.resourceValues(forKeys: [.fileSizeKey, .isRegularFileKey, .isSymbolicLinkKey]),
              meta.isRegularFile == true, meta.isSymbolicLink != true, let size = meta.fileSize,
              (1...2_000_000).contains(size), let bytes = try? Data(contentsOf: path), bytes.count == size,
              PassengerDigest.hex(bytes) == digest, let table = try? JSONDecoder().decode(Table.self, from: bytes),
              table.schema == 1, table.region == region.id, table.graph_sha256 == region.graph_sha256,
              table.archive_sha256 == region.archive_sha256, table.edges == edgeCount,
              table.packed.count <= edgeCount else { throw AtlasRoutingError.unavailable }
        // Top bit marks a run of ordinary (0) or junction (16) edges.
        // The low six bits of a run store its length minus one.
        var expanded = [UInt8](repeating: 0, count: edgeCount)
        var position = 0
        for (index, command) in table.packed.enumerated() {
            if index & 8191 == 0 { try Task.checkCancellation() }
            let count = command < 128 ? 1 : Int(command & 63) + 1
            guard position <= edgeCount - count else { throw AtlasRoutingError.unavailable }
            let value: UInt8 = command < 128 ? command : command < 192 ? 0 : 16
            if value != 0 {
                guard value == 1 || value & 1 == 0 else { throw AtlasRoutingError.unavailable }
                for j in position..<(position + count) { expanded[j] = value }
            }
            position += count
        }
        guard position == edgeCount else { throw AtlasRoutingError.unavailable }
        graph = table.graph_sha256
        flags = expanded
    }

    @inline(__always) func allows(_ edge: Int) -> Bool {
        flags.indices.contains(edge) && flags[edge] & 1 == 0
    }

    private func has(_ bit: UInt8, at edge: Int) -> Bool {
        flags.indices.contains(edge) && flags[edge] & bit != 0
    }

    func roundabout(_ edge: Int) -> Bool { has(2, at: edge) }
    func link(_ edge: Int) -> Bool { has(4, at: edge) }
    func motorway(_ edge: Int) -> Bool { has(8, at: edge) }
    // Downstream choice ignoring immediate reversal. A via-way context
    // may narrow the available choices. Never use this bit for turn access.
    func junction(_ edge: Int) -> Bool { has(16, at: edge) }
    func miniRoundabout(_ edge: Int) -> Bool { has(32, at: edge) }
    func toll(_ edge: Int) -> Bool { has(64, at: edge) }
}
