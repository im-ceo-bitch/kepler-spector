import Foundation

/// Synthetic passenger responses and the real local directory. No credentials,
/// network calls or booking operations.
@main
struct PassengerDiscoveryChecks {
    enum Failure: Error { case test(String) }

    static func check(_ ok: Bool, _ message: String) throws {
        if !ok { throw Failure.test(message) }
    }

    @MainActor static func main() async throws {
        for path in CommandLine.arguments.dropFirst() {
            let root = URL(fileURLWithPath: path, isDirectory: true)
            let catalog = try AtlasCatalog(root: root)
            let sa = catalog.regions.first { $0.id == "sa-riyadh-ruh" }!
            let uz = catalog.regions.first { $0.id == "uz-tashkent" }!
            let foreign = String(repeating: "b", count: 64)
            let gazetteer = String(repeating: "e", count: 64)
            let origin = try PassengerOrigin("https://passenger.invalid")
            func release(_ region: AtlasCatalog.Region, version: String? = nil,
                         graph: String? = nil, regionID: String? = nil) -> SpectorMapRelease {
                var manifest = SpectorMapRelease.Manifest(schema_version: 2, graph_sha256: graph ?? region.graph_sha256!,
                    gazetteer_sha256: gazetteer, bounds: region.bounds, min_zoom: 8, max_zoom: 16,
                    source: .init(attribution: "Fixture", region: regionID ?? region.id))
                manifest.region_policy = .init(region_id: region.id, locales: region.locales)
                return SpectorMapRelease(version: version ?? region.archive_sha256, manifest: manifest,
                    tilejson: origin.endpoint("/tiles"), style_ar: origin.endpoint("/ar"), style_en: origin.endpoint("/en"),
                    labels_available: false)
            }
            let saRelease = release(sa)
            let uzRelease = release(uz)
            let empty = PassengerSearchResult(places: [],
                metadata: .init(status: .ok, ambiguous: false, shortlist_truncated: false))
            func propose(_ text: String, _ response: PassengerSearchResult, using map: SpectorMapRelease,
                         near: GeoPoint, airport: Bool = false, structured: Bool = false,
                         language: String = "en") async throws -> String? {
                try await PassengerDiscovery.suggestion(for: text,
                    fields: structured ? .init(street: text) : nil, airport: airport,
                    response: response, release: map, near: near, language: language, root: root)
            }
            func poisoned(_ request: SpectorMapRelease) async throws {
                try check(try await propose("Pampa Gril", empty, using: request, near: sa.anchor) == nil,
                          "foreign version, graph or region must suppress suggestions")
            }
            try await poisoned(release(sa, version: foreign))
            try await poisoned(release(sa, graph: foreign))
            try await poisoned(release(sa, regionID: uz.id))
            try check(try await propose("Pampa Gril", empty, using: saRelease, near: uz.anchor) == nil, "wrong city")
            try check(try await propose("Pampa Gril", empty, using: saRelease, near: sa.anchor,
                                        airport: true) == nil, "airport mode")
            try check(try await propose("Pampa Gril", empty, using: saRelease, near: sa.anchor,
                                        structured: true) == nil, "structured search")
            let unsupported = PassengerSearchResult(places: [],
                metadata: .init(status: .officialShortAddressUnavailable, ambiguous: false, shortlist_truncated: false))
            for response in [unsupported, PassengerSearchResult(places: [], metadata: nil)] {
                try check(try await propose("Pampa Gril", response, using: saRelease, near: sa.anchor) == nil,
                          "missing or unsupported geocoder metadata")
            }
            try check(try await propose("Pampa Gril", empty, using: saRelease, near: sa.anchor) == "Pampa Grill",
                      "same release suggestion")
            try check(try await propose("الرايض", empty, using: saRelease, near: sa.anchor, language: "ar") == "الرياض",
                      "Arabic correction")
            try check(try await propose("Fidoiyalr ٢٩", empty, using: uzRelease, near: uz.anchor,
                                        language: "ru") == "Fidoiylar ٢٩", "exact building number stays unchanged")
            try check(try await propose("ABCD 1234", empty, using: saRelease, near: sa.anchor) == nil,
                      "no short-code guessing")
            try check(PassengerDiscovery.airportWord(release: saRelease, language: "ar") == "مطار", "Arabic airports")
            try check(PassengerDiscovery.airportWord(release: saRelease, language: "ru") == "airport", "English fallback")
            try check(PassengerDiscovery.airportWord(release: uzRelease, language: "ru") == "аэропорт", "Russian airports")
            try check(PassengerDiscovery.airportWord(release: uzRelease, language: "ar") != "مطار", "regional fallback")

            func hit(_ id: String, _ category: String, _ distance: Double, _ kind: String) -> [String: Any] {
                ["id":id, "label": id, "category":category, "match_kind":kind, "distance_m":distance,
                 "coordinate":["lat":sa.anchor.latitude, "lon":sa.anchor.longitude], "address_verified":false]
            }
            @MainActor func checked(_ hits: [[String: Any]], airport: Bool = false) throws -> PassengerSearchResult {
                let body: [String: Any] = ["graph_sha256":saRelease.manifest.graph_sha256, "gazetteer_sha256":gazetteer,
                    "status":"ok", "ambiguous":false, "shortlist_truncated":false, "hits":hits]
                let result = try JSONDecoder().decode(MobileMapService.SearchResult.self,
                    from: JSONSerialization.data(withJSONObject: body))
                return try MobileMapService.checkedSearch(result, release: saRelease, airportsOnly: airport)
            }
            let exact = hit("way:1", "hotel", 10, "exact_name")
            let approximate = hit("way:2", "other", 500, "approximate")
            let fallback = try checked([approximate])
            try check(try await propose("Pampa Gril", fallback, using: saRelease, near: sa.anchor) == "Pampa Grill",
                      "approximate search may offer a second explicit search")
            try check(try await propose("Pampa Gril", checked([approximate, exact]), using: saRelease, near: sa.anchor)
                      == nil, "mixed or exact search takes precedence")
            let airports = [exact, hit("way:3", "airport", 32000, "exact_tokens"),
                            hit("way:4", "airport", 1000, "nearby_category")]
            try check(try checked(airports, airport: true).places.map(\.name) == ["way:4", "way:3"],
                      "nearby airports only, by distance")
            try check(try checked(airports).places.map(\.name) == ["way:1", "way:3", "way:4"],
                      "free text preserves other categories and server ranking")
            let cancelled = Task {
                withUnsafeCurrentTask { $0?.cancel() }
                return try await propose("Hilotn", empty, using: saRelease, near: sa.anchor)
            }
            do { _ = try await cancelled.value; throw Failure.test("cancelled result escaped") }
            catch is CancellationError {}
            print("PASS Product 04 passenger discovery: correction eligibility, release pins, locales, airport order, cancellation", path)
        }
    }
}
