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
