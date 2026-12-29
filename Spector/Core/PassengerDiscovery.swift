import Foundation

/// Only return suggested text. The passenger client must search again when the
/// user taps it. Local POI IDs, addresses and coordinates never become a hit.
enum PassengerDiscovery {
    /// Rust indexes category terms in the languages enabled by the region.
    /// Keep this text query category-scoped and biased by the pickup point.
    /// A radius-only query scans every category before finding airports.
    static func airportWord(release: SpectorMapRelease?, language: String) -> String {
        switch release?.language(language) ?? language {
        case "ar": return "مطار"
        case "ru" where release != nil: return "аэропорт"
        case "uz-Cyrl": return "аэропорт"
        case "uz-Latn": return "aeroport"
        default: return "airport"
        }
    }

    static func suggestion(for input: String, fields: PassengerAddressFields?, airport: Bool,
                           response: PassengerSearchResult, release: SpectorMapRelease,
                           near point: GeoPoint, language: String, root: URL) async throws -> String? {
        try Task.checkCancellation()
        guard !airport, fields == nil, (4...64).contains(input.count),
              response.metadata?.status == .ok, release.contains(point),
              response.places.allSatisfy({ response.contextKeys[$0.id] == "address.approximate" &&
                  $0.sourceGazetteer == release.manifest.gazetteer_sha256 }) else { return nil }
        let catalog = try AtlasCatalog(root: root)
        let manifest = release.manifest
        let candidates = catalog.regions.filter { region in
            !region.overview && region.archive_sha256 == release.version &&
                region.graph_sha256 == manifest.graph_sha256 && region.contains(point) &&
                (manifest.region_policy.map { $0.region_id == region.id } ?? true) &&
                (manifest.source.region.map { $0 == region.id } ?? true)
        }
        guard candidates.count == 1, let region = candidates.first else { return nil }
        let index = try AtlasIndex(catalog: catalog, region: region)
        let query = AtlasAddressQuery(text: input, language: region.language(for: language))
        let choices = try await index.suggestions(query, near: point)
        try Task.checkCancellation()
        return choices.first {
            $0 != input && (2...160).contains($0.count) && $0.utf8.count <= 256 &&
                $0.rangeOfCharacter(from: .controlCharacters) == nil
        }
    }
}
