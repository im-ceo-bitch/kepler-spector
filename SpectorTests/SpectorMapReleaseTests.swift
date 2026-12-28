import XCTest
@testable import Spector

final class SpectorMapReleaseTests: XCTestCase {
    func testOriginValidation() throws {
        let origin = try PassengerOrigin("https://maps.example.test/")
        XCTAssertEqual(origin.endpoint("/maps/current.json").absoluteString, "https://maps.example.test/maps/current.json")
        for invalid in ["http://maps.example.test", "https://user:pass@maps.example.test", "https://maps.example.test/path", "https://maps.example.test?token=secret", "https://maps.example.test/#fragment"] {
            XCTAssertThrowsError(try PassengerOrigin(invalid))
        }
    }
    func testVersionedPublicRelease() throws {
        let origin = try PassengerOrigin("https://maps.example.test")
        let version = String(repeating: "a", count: 64)
        let manifest = SpectorMapRelease.Manifest(schema_version: 1, graph_sha256: version, gazetteer_sha256: version,
            bounds: [46.6, 24.6, 46.8, 24.8], min_zoom: 6, max_zoom: 16, source: .init(attribution: "© OpenStreetMap contributors"))
        let valid = SpectorMapRelease(version: version, manifest: manifest,
            tilejson: origin.endpoint("/maps/\(version)/tilejson.json"), style_ar: origin.endpoint("/maps/\(version)/style-ar.json"),
            style_en: origin.endpoint("/maps/\(version)/style-en.json"), labels_available: true)
        XCTAssertNoThrow(try valid.validate(origin: origin))
        XCTAssertTrue(valid.contains(.init(latitude: 24.7, longitude: 46.7)))
        XCTAssertFalse(valid.contains(.init(latitude: 25, longitude: 46.7)))
        XCTAssertThrowsError(try valid.validate(origin: PassengerOrigin("https://other.example.test")))
    }
    func testInvalidBoundsDoNotTrapAndZoomRespectsCoverage() throws {
        let origin = try PassengerOrigin("https://maps.example.test")
        let version = String(repeating: "b", count: 64)
        let manifest = SpectorMapRelease.Manifest(schema_version: 1, graph_sha256: version, gazetteer_sha256: version,
            bounds: [47, 25, 46, 24], min_zoom: 12, max_zoom: 15, source: .init(attribution: "Test"))
        let release = SpectorMapRelease(version: version, manifest: manifest,
            tilejson: origin.endpoint("/maps/\(version)/tilejson.json"), style_ar: origin.endpoint("/maps/\(version)/style-ar.json"),
            style_en: origin.endpoint("/maps/\(version)/style-en.json"), labels_available: false)
        XCTAssertThrowsError(try release.validate(origin: origin))
        XCTAssertFalse(release.contains(.init(latitude: 24.7, longitude: 46.7)))
        XCTAssertEqual(release.displayZoom(3), 12)
        XCTAssertEqual(release.displayZoom(100), 22)
    }
    func testPinnedAssetsDarkStylesAndAttribution() throws {
        let origin = try PassengerOrigin("https://maps.example.test")
        let version = String(repeating: "a", count: 64)
        let assets = String(repeating: "b", count: 64)
        let manifest = SpectorMapRelease.Manifest(schema_version: 1, graph_sha256: version, gazetteer_sha256: version,
            bounds: [46.6, 24.6, 46.8, 24.8], min_zoom: 8, max_zoom: 16,
            source: .init(attribution: "© OpenStreetMap contributors"), fusion: .init(attribution: "Overture Maps Foundation"))
        let root = "/maps/\(version)"
        let release = SpectorMapRelease(version: version, manifest: manifest,
            tilejson: origin.endpoint(root + "/tilejson.json"),
            style_ar: origin.endpoint(root + "/style-ar.json"),
            style_en: origin.endpoint(root + "/style-en.json"), labels_available: true,
            style_ar_dark: origin.endpoint(root + "/style-ar-dark.json"),
            style_en_dark: origin.endpoint(root + "/style-en-dark.json"), assets_sha256: assets)
        XCTAssertNoThrow(try release.validate(origin: origin))
        XCTAssertEqual(release.style(arabic: true, dark: true), release.style_ar_dark)
        XCTAssertEqual(manifest.attribution, "© OpenStreetMap contributors; Overture Maps Foundation")
        let prefix = origin.endpoint("/maps/assets/\(assets)").absoluteString
        var style: [String: Any] = ["version": 8, "sources": ["spector": ["type": "vector", "url": release.tilejson.absoluteString]],
            "sprite": prefix + "/sprite", "glyphs": prefix + "/{fontstack}/{range}.pbf"]
        XCTAssertNoThrow(try release.validateStyle(style, origin: origin))
        style["sprite"] = "https://untrusted.example/sprite"
        XCTAssertThrowsError(try release.validateStyle(style, origin: origin))
    }
}

extension SpectorMapReleaseTests {
    func testPinnedBytesRevisionAndTileJSONMustAgree() throws {
        let origin = try PassengerOrigin("https://maps.example.test")
        let version = String(repeating: "c", count: 64)
        let base = origin.url.absoluteString + "/maps/" + version
        let tileURL = base + "/tilejson.json"
        let bytes = Data("""
        {"version":8,"metadata":{"spector:style_revision":"v1"},"layers":[{"id":"background","type":"background"}],"sources":{"spector":{"type":"vector","url":"\(tileURL)"}}}
        """.utf8)
        func themes(_ root: String) -> [String: [String: String]] {
            ["en": ["day": root + "/style-en.json", "night": root + "/style-en-dark.json"]]
        }
        let manifest: [String: Any] = [
            "schema_version": 2, "profile": "regional-vector-basemap-v2",
            "region_policy": ["region_id": "region", "locales": ["en"]] as [String: Any],
            "source": ["region": "region", "attribution": "Source"], "fusion": ["attribution": "Fusion"],
            "graph_sha256": version, "gazetteer_sha256": version, "bounds": [46,24,47,25],
            "min_zoom": 8, "max_zoom": 16
        ]
        var descriptor: [String: Any] = [
            "version": version, "manifest": manifest, "tilejson": tileURL, "labels_available": false,
            "styles": themes(base), "style_revision": "v1",
            "pinned_styles": themes(base + "/styles/" + PassengerDigest.hex(bytes))
        ]
        func readRelease() throws -> SpectorMapRelease {
            let data = try JSONSerialization.data(withJSONObject: descriptor)
            let result = try JSONDecoder().decode(SpectorMapRelease.self, from: data)
            try result.validate(origin: origin)
            return result
        }
        let release = try readRelease()
        let url = release.style(language: "en", dark: false)
        try release.validateStyleData(bytes, url: url, origin: origin)
        XCTAssertThrowsError(try release.validateStyleData(bytes + Data([10]), url: url, origin: origin))
        XCTAssertThrowsError(try release.validateStyleData(bytes, url: release.style_en, origin: origin))
        descriptor["style_revision"] = "v2"
        XCTAssertThrowsError(try readRelease().validateStyleData(bytes, url: url, origin: origin))
        descriptor["pinned_styles"] = nil
        XCTAssertThrowsError(try readRelease())
        descriptor["style_revision"] = nil
        let legacy = try readRelease()
        try legacy.validateStyleData(bytes, url: legacy.style_en, origin: origin)

        let tile: [String: Any] = [
            "tilejson": "3.0.0", "bounds": [46,24,47,25], "scheme": "xyz",
            "tiles": [base + "/tiles/{z}/{x}/{y}.pbf"], "attribution": "Source; Fusion",
            "minzoom": 8, "maxzoom": 16
        ]
        try release.validateTileData(JSONSerialization.data(withJSONObject: tile), origin: origin)
        let changed: [String: Any] = [
            "tilejson": "2.2.0", "scheme": "tms", "bounds": [46,24,48,25], "tiles": [],
            "attribution": "Source", "minzoom": 7, "maxzoom": 15
        ]
        for (field, invalid) in changed {
            var wrong = tile
            wrong[field] = invalid
            let data = try JSONSerialization.data(withJSONObject: wrong)
            XCTAssertThrowsError(try release.validateTileData(data, origin: origin), field)
        }
    }

    func testRegionalPinnedStylesAreScopedAndPersisted() throws {
        let origin = try PassengerOrigin("https://maps.example.test")
        let hash = String(repeating: "c", count: 64)
        let base = origin.url.absoluteString + "/maps/" + hash
        let manifest: [String: Any] = [
            "schema_version": 2, "profile": "regional-vector-basemap-v2",
            "region_policy": ["region_id": "test", "locales": ["ru"]] as [String: Any],
            "source": ["region": "test", "attribution": "Test"],
            "graph_sha256": hash, "gazetteer_sha256": hash, "bounds": [46,24,47,25],
            "min_zoom": 8, "max_zoom": 16
        ]
        func themes(_ root: String) -> [String: [String: String]] {
            ["ru": ["day": root + "/style-ru.json", "night": root + "/style-ru-dark.json"]]
        }
        func release(_ root: String) throws -> SpectorMapRelease {
            let payload: [String: Any] = ["manifest": manifest, "version": hash, "labels_available": false,
                "tilejson": base + "/tilejson.json", "styles": themes(base), "pinned_styles": themes(root)]
            let data = try JSONSerialization.data(withJSONObject: payload)
            return try JSONDecoder().decode(SpectorMapRelease.self, from: data)
        }
        let pinned = base + "/styles/" + hash
        let current = try release(pinned)
        try current.validate(origin: origin)
        let saved = try JSONDecoder().decode(SpectorMapRelease.self, from: JSONEncoder().encode(current))
        try saved.validate(origin: origin)
        XCTAssertEqual(saved.style(language: "en", dark: true).absoluteString, pinned + "/style-ru-dark.json")
        XCTAssertThrowsError(try release("https://other.example.test/styles/" + hash).validate(origin: origin))
    }
}
