import Foundation
import XCTest
@testable import Spector

final class AtlasObservationTests: XCTestCase {
    private func sample(region: String = "uz-tashkent", zoom: Double = 18.3,
                        id: String? = "relation:13068899", name: String = " Дом 29 ",
                        lon: Double = 69.3620807, lat: Double = 41.2416695,
                        digest: String = String(repeating: "a", count: 64),
                        note: String = "  Уточнить вход\nعند المدخل  ") -> AtlasObservation {
        AtlasObservation(region: region, zoom: zoom, dark: true, id: id, name: name,
                         lon: lon, lat: lat, mapSHA256: digest, category: .entrance, note: note)
    }

    private func decode(_ observation: AtlasObservation) throws -> [String: Any] {
        let raw = try JSONSerialization.jsonObject(with: observation.data())
        let doc = try XCTUnwrap(raw as? [String: Any])
        XCTAssertEqual(Set(doc.keys), ["schema", "observations"])
        XCTAssertEqual(doc["schema"] as? String, "spector.maps.observations.v1")
        let entries = try XCTUnwrap(doc["observations"] as? [[String: Any]])
        XCTAssertEqual(entries.count, 1)
        return try XCTUnwrap(entries.first)
    }

    func testOnlySelectedMapDataIsExported() throws {
        let item = try decode(sample())
        XCTAssertEqual(Set(item.keys), ["source", "region", "zoom", "dark", "selection",
                                        "category", "note", "map_sha256"])
        XCTAssertEqual(item["source"] as? String, "ios")
        XCTAssertEqual(item["region"] as? String, "uz-tashkent")
        XCTAssertEqual(item["zoom"] as? Double, 18.3)
        XCTAssertEqual(item["dark"] as? Bool, true)
        XCTAssertEqual(item["category"] as? String, "entrance")
        XCTAssertEqual(item["note"] as? String, "Уточнить вход\nعند المدخل")
        XCTAssertEqual(item["map_sha256"] as? String, String(repeating: "a", count: 64))
        let point = try XCTUnwrap(item["selection"] as? [String: Any])
        XCTAssertEqual(Set(point.keys), ["id", "name", "lon", "lat"])
        XCTAssertEqual(point["id"] as? String, "relation:13068899")
        XCTAssertEqual(point["name"] as? String, "Дом 29")
        XCTAssertEqual(point["lon"] as? Double, 69.3620807)
        XCTAssertEqual(point["lat"] as? Double, 41.2416695)
    }

    func testAnonymousPointAndEmptyNote() throws {
        let item = try decode(sample(region: "sa-riyadh-ruh", id: nil, name: "موقع",
                                     lon: 46.67, lat: 24.69, note: ""))
        let point = try XCTUnwrap(item["selection"] as? [String: Any])
        XCTAssertEqual(Set(point.keys), ["name", "lon", "lat"])
        XCTAssertEqual(item["note"] as? String, "")
        XCTAssertNoThrow(try sample(region: "sa-national", zoom: 4.5, id: nil,
                                    name: "Jeddah", lon: 39.2, lat: 21.5).data())
    }

    func testDamagedOrOutOfRegionSelectionIsRejected() {
        for invalid in [
            sample(region: "other"), sample(region: "sa-riyadh-ruh"), sample(zoom: .nan),
            sample(zoom: 20.1), sample(id: "node:1?x=2"), sample(id: ""),
            sample(name: "  "), sample(name: "abc\u{202E}xyz"), sample(lon: 0), sample(lat: .infinity),
            sample(digest: "abc"), sample(digest: String(repeating: "G", count: 64)),
            sample(note: "a\u{0000}b"), sample(note: String(repeating: "a", count: 501))
        ] {
            XCTAssertThrowsError(try invalid.data())
        }
    }

    func testUTF16LimitsMatchLab() {
        let limit = String(repeating: "🚗", count: 250)
        XCTAssertTrue(AtlasObservation.validNote(limit))
        XCTAssertNoThrow(try sample(note: limit).data())
        XCTAssertThrowsError(try sample(note: limit + "a").data())
        XCTAssertThrowsError(try sample(name: String(repeating: "🚗", count: 129)).data())
    }
}
