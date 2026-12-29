import Foundation

/// A section is a half-open range of directed edges and the corresponding
/// inclusive range of path vertices. Never concatenate non-adjacent sections.
struct AtlasRoadSection: Sendable, Identifiable {
    let id: Int
    let lastVertex: Int
    let name: String?
    let metres: Double

    func path(in plan: AtlasRoutePlan) -> [GeoPoint] {
        guard id >= 0, lastVertex > id, lastVertex < plan.path.count else { return [] }
        return Array(plan.path[id...lastVertex])
    }
}

/// The optional index carries road names only. It cannot create routes or
/// instructions. Load it off the main actor only when opening route details.
enum AtlasRoadLabels {
    private static let pins = [
        "sa-riyadh-ruh": "00a053385c1bcf1c941b088597889748e220c8e6a50335b9eb07972af69eb78f",
        "uz-tashkent": "089c4cbb9b613ade76e68bd229629afe6b09d1e7d09e8e2fe8f73528b86c4b2f"
    ]
    private struct Table: Decodable {
        let schema, edges: Int
        let graph_sha256: String
        let names: [[String]]
        let runs: [[Int]]

        func title(for edge: Int, language: String) -> String? {
            var lower = 0, upper = runs.count
            while lower < upper {
                let mid = (lower + upper) / 2, row = runs[mid]
                if edge < row[0] { upper = mid }
                else if edge >= row[0] + row[1] { lower = mid + 1 }
                else {
                    let fields = names[row[2]]
                    let preferred = language == "ar" ? [1,0,2] : language == "en" ? [2,0,1] : [0,2,1]
                    let text = preferred.map { fields[$0] }.first { !$0.isEmpty }
                    let ref = fields[3]
                    guard let text else { return ref.isEmpty ? nil : ref }
                    return ref.isEmpty || ref == text ? text : text + " · \u{2068}" + ref + "\u{2069}"
                }
            }
            return nil
        }
    }

    static func sections(for plan: AtlasRoutePlan, catalog: AtlasCatalog, language: String) async throws -> [AtlasRoadSection] {
        guard plan.source.bundled, let graph = plan.graph,
              let region = catalog.regions.first(where: { $0.graph_sha256 == graph }),
              let pin = pins[region.id], plan.segments.count + 1 == plan.path.count, !plan.segments.isEmpty
        else { throw AtlasFailure.unavailable }
        let file = catalog.vision.appendingPathComponent("road-labels").appendingPathComponent(region.id + ".json")
        try Task.checkCancellation()
        let meta = try file.resourceValues(forKeys: [.fileSizeKey, .isSymbolicLinkKey, .isRegularFileKey])
        guard meta.isSymbolicLink != true, meta.isRegularFile == true, let size = meta.fileSize,
              (1...8_388_608).contains(size) else { throw AtlasFailure.index }
        let data = try Data(contentsOf: file)
        guard data.count == size, PassengerDigest.hex(data) == pin else { throw AtlasFailure.index }
        let table = try JSONDecoder().decode(Table.self, from: data)
        guard table.schema == 1, table.graph_sha256 == graph, (1...1_000_000).contains(table.edges),
              table.names.allSatisfy({ $0.count == 4 }) else { throw AtlasFailure.index }
        var next = 0
        for row in table.runs {
            guard row.count == 3, row[0] >= next, row[0] < table.edges, row[1] > 0,
                  row[1] <= table.edges - row[0], table.names.indices.contains(row[2]) else { throw AtlasFailure.index }
            next = row[0] + row[1]
        }
        var result = [AtlasRoadSection]()
        var start = 0, length = 0.0, title: String?
        for (i, segment) in plan.segments.enumerated() {
            if i & 255 == 0 { try Task.checkCancellation() }
            guard (0..<table.edges).contains(segment.edge), segment.metres > 0, segment.metres.isFinite else {
                throw AtlasFailure.index
            }
            let name = table.title(for: segment.edge, language: language)
            if i > 0 && name != title {
                result.append(.init(id: start, lastVertex: i, name: title, metres: length))
                start = i
                length = 0
            }
            title = name
            length += segment.metres
        }
        result.append(.init(id: start, lastVertex: plan.segments.count, name: title, metres: length))
        guard abs(result.reduce(0) { $0 + $1.metres } - plan.metres) < 0.01 else { throw AtlasFailure.index }
        return result
    }
}
