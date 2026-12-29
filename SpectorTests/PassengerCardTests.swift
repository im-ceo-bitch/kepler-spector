import Foundation
import XCTest
@testable import Spector

final class PassengerCardTests: XCTestCase {
    private let center = GeoPoint(latitude: 24.6771258, longitude: 46.6236055)
    private let gazetteer = String(repeating: "a", count: 64)

    private func scope(graph: String? = nil, bounds: [Double]? = nil, regionID: String = "sa-riyadh-ruh") throws -> AtlasPassengerScope {
        let root = try XCTUnwrap(AtlasCatalog.resourceDirectory)
        let catalog = try AtlasCatalog(root: root)
        let city = try XCTUnwrap(catalog.regions.first { $0.id == "sa-riyadh-ruh" })
        let graphID = try XCTUnwrap(graph ?? city.graph_sha256)
        let origin = try PassengerOrigin("https://passenger.invalid")
        let base = origin.url.absoluteString + "/maps/" + city.archive_sha256
        let manifest: [String: Any] = [
            "schema_version": 2, "profile": "regional-vector-basemap-v2",
            "graph_sha256": graphID, "gazetteer_sha256": gazetteer,
            "source": ["attribution": "Synthetic release", "region": regionID],
            "region_policy": ["region_id": regionID, "locales": ["ar", "en"]] as [String: Any],
            "bounds": bounds ?? city.bounds, "min_zoom": 8, "max_zoom": 16
        ]
        let document: [String: Any] = [
            "version": city.archive_sha256, "manifest": manifest, "labels_available": false,
            "tilejson": base + "/tilejson.json",
            "styles": ["ar": ["day": base + "/style-ar.json", "night": base + "/style-ar-dark.json"],
                       "en": ["day": base + "/style-en.json", "night": base + "/style-en-dark.json"]]
        ]
        let release = try JSONDecoder().decode(SpectorMapRelease.self, from: JSONSerialization.data(withJSONObject: document))
        try release.validate(origin: origin)
        let connection = PassengerConnection(origin: origin, code: "", sessionID: UUID(), expires: .distantFuture,
            fares: [.standard], driverSimulationEnabled: false, release: release)
        return AtlasPassengerScope(connection)
    }

    private func hit(_ point: GeoPoint? = nil) -> RidePlace {
        var result = RidePlace(name: "7054", point: point ?? center)
        result.sourceID = "way:330086856"
        result.sourceGazetteer = gazetteer
        return result
    }

    func testOnlyCurrentSearchHitsHaveCards() throws {
        let scope = try scope()
        func request(_ place: RidePlace, _ target: AddressTarget = .pickup) -> PassengerPlaceRequest? {
            PassengerPlaceRequest(hit: place, scope: scope, target: target, contextKey: nil)
        }
        XCTAssertNotNil(request(hit()))
        XCTAssertNil(request(hit(), .saved))
        XCTAssertNil(request(hit(), .newStop))
        XCTAssertNil(request(hit(.init(latitude: 41, longitude: 69))))
        var missing = hit()
        missing.sourceID = nil
        XCTAssertNil(request(missing))
        missing.sourceID = "way:330086856"
        missing.sourceGazetteer = String(repeating: "b", count: 64)
        XCTAssertNil(request(missing))
    }

    func testNoDoorsFromDifferentPointRegionOrGraph() async throws {
        let root = try XCTUnwrap(AtlasCatalog.resourceDirectory)
        let wrongPoint = hit(.init(latitude: center.latitude + 0.00001, longitude: center.longitude))
        var wrongID = hit()
        wrongID.sourceID = "way:9999999999999999"
        let cases = try [(scope(), wrongPoint), (scope(), wrongID),
                         (scope(graph: String(repeating: "f", count: 64)), hit()),
                         (scope(regionID: "different-region"), hit())]
        for (source, place) in cases {
            let request = try XCTUnwrap(PassengerPlaceRequest(hit: place, scope: source, target: .pickup, contextKey: nil))
            let match = try await request.resolve(root: root, language: "en")
            XCTAssertNil(match)
        }
    }

    func testDoorIsOnlyASeedAndBoundToRequest() async throws {
        let root = try XCTUnwrap(AtlasCatalog.resourceDirectory)
        let normal = try scope()
        let request = try XCTUnwrap(PassengerPlaceRequest(hit: hit(), scope: normal, target: .destination, contextKey: nil))
        let resolved = try await request.resolve(root: root, language: "ar")
        let match = try XCTUnwrap(resolved)
        XCTAssertEqual(match.selection.doors.count, 2)
        let door = try XCTUnwrap(match.selection.doors.first)
        let seed = try XCTUnwrap(request.entrance(door, in: match))
        XCTAssertEqual(seed.point, door.point)
        XCTAssertNotEqual(seed.point, request.hit.point)
        XCTAssertEqual(seed.doorID, door.id)
        XCTAssertEqual(request.hit.sourceID, "way:330086856")
        XCTAssertNil(request.hit.directedStop)
        let another = try XCTUnwrap(PassengerPlaceRequest(hit: request.hit, scope: normal, target: .destination, contextKey: nil))
        XCTAssertNil(another.entrance(door, in: match))

        // Both real doors fall outside this synthetic carrier extent.
        let restricted = try scope(bounds: [46.62360, 24.67712, 46.62361, 24.67713])
        let limited = try XCTUnwrap(PassengerPlaceRequest(hit: hit(), scope: restricted, target: .pickup, contextKey: nil))
        if let narrow = try await limited.resolve(root: root, language: "en") {
            for item in narrow.selection.doors { XCTAssertNil(limited.entrance(item, in: narrow)) }
        }
    }
}
