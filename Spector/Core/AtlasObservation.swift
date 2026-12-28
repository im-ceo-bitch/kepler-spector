import Foundation

/// Single, explicit export of the current map selection. No session or device data.
struct AtlasObservation: Sendable {
    enum Category: String, CaseIterable, Sendable, Encodable {
        case address, geometry, entrance, label, other
    }

    private enum Issue: Error { case invalidSelection, invalidNote }

    private struct Selection: Encodable {
        let id: String?
        let name: String
        let lon: Double
        let lat: Double
    }

    private struct Entry: Encodable {
        let source = "ios"
        let region: String
        let zoom: Double
        let dark: Bool
        let selection: Selection
        let category: Category
        let note: String
        let map_sha256: String
    }

    private struct Envelope: Encodable {
        let schema = "spector.maps.observations.v1"
        let observations: [Entry]
    }

    let region: String
    let zoom: Double
    let dark: Bool
    let id: String?
    let name: String
    let lon: Double
    let lat: Double
    let mapSHA256: String
    let category: Category
    let note: String

    // Match the bounds and UTF-16 limits used by the browser importer.
    private var inRegion: Bool {
        switch region {
        case "uz-tashkent": return (69.05...69.47).contains(lon) && (41.16...41.44).contains(lat)
        case "sa-riyadh-ruh": return (46.45...47.05).contains(lon) && (24.45...25.05).contains(lat)
        case "sa-national": return (24...66).contains(lon) && (9...40).contains(lat)
        default: return false
        }
    }

    private static func safeText(_ text: String, multiline: Bool) -> Bool {
        text.unicodeScalars.allSatisfy { scalar in
            if multiline && (scalar == "\n" || scalar == "\t") { return true }
            switch scalar.value {
            case 0...31, 127...159, 0x202A...0x202E, 0x2066...0x2069: return false
            default: return true
            }
        }
    }

    static let noteLimit = 500
    static func validNote(_ text: String) -> Bool {
        text.utf16.count <= noteLimit && safeText(text, multiline: true)
    }

    func data() throws -> Data {
        let title = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard inRegion, (0...20.01).contains(zoom),
              !title.isEmpty, title.utf16.count <= 256, Self.safeText(title, multiline: false),
              mapSHA256.utf8.count == 64,
              mapSHA256.utf8.allSatisfy({ (48...57).contains($0) || (97...102).contains($0) })
        else { throw Issue.invalidSelection }
        if let id {
            let allowed = "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789:_-"
            guard (1...140).contains(id.utf8.count), id.utf8.allSatisfy({ allowed.utf8.contains($0) })
            else { throw Issue.invalidSelection }
        }
        guard Self.validNote(note) else { throw Issue.invalidNote }
        let selection = Selection(id: id, name: title, lon: lon, lat: lat)
        let entry = Entry(region: region, zoom: zoom, dark: dark, selection: selection,
                          category: category, note: note.trimmingCharacters(in: .whitespacesAndNewlines),
                          map_sha256: mapSHA256)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .prettyPrinted]
        return try encoder.encode(Envelope(observations: [entry]))
    }
}
