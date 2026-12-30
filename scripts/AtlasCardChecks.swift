import Foundation
import SQLite3

@main
struct AtlasCardChecks {
    enum Failure: Error { case unexpected(String) }

    static func check(_ value: Bool, _ label: String) throws {
        if !value { throw Failure.unexpected(label) }
    }

    static func main() async throws {
        for path in CommandLine.arguments.dropFirst() {
            let root = URL(fileURLWithPath: path, isDirectory: true)
            let catalog = try AtlasCatalog(root: root)
            let sa = catalog.regions.first { $0.id == "sa-riyadh-ruh" }!
            let uz = catalog.regions.first { $0.id == "uz-tashkent" }!
            let index = try AtlasIndex(catalog: catalog, region: sa)
            let tashkent = try AtlasIndex(catalog: catalog, region: uz)
            func read(_ id: String, inTashkent: Bool = false, kind: String = "building") async throws -> AtlasSelection {
                let point = inTashkent ? uz.anchor : sa.anchor
                let site = AtlasPlace(id: id, kind: kind, title: "Test tap", point: point, source: "OpenStreetMap")
                return try await (inTashkent ? tashkent : index).inspect(site, language: "en")
            }

            let file = root.deletingLastPathComponent().appendingPathComponent("SpectorPlaces/footprints.json")
            let raw = try Data(contentsOf: file)
            let hash = catalog.display.base_atlas_sha256
            let rules = AtlasDoorRules.verified(sa, atlas: hash)
            try check(rules?.blocked.count == 2 && AtlasDoorRules.verified(uz, atlas: hash)?.blocked.isEmpty == true,
                      "door constraints bound to both releases")
            var tampered = AtlasDoorRules.bytes
            tampered[0] ^= 1
            try check(AtlasDoorRules.verified(sa, atlas: hash, data: tampered) == nil &&
                      AtlasDoorRules.verified(sa, atlas: "bad") == nil, "door constraints pin")
            try check(rules?.allows(site: "way:100", door: "node:14074434138") == true, "site-specific exclusions")
            let kafd = try await read("way:380080481")
            let allowed = ["node:14074359242","node:14074359272","node:14085145726"]
            try check(kafd.doors.map(\.id) == allowed && kafd.badges(selected: nil).map(\.number) == [1, 2, 3],
                      "filter KAFD before numbering map markers")
            for id in ["node:14074434138", "node:14074434140"] {
                let blocked = AtlasDoor(siteID: kafd.place.id, id: id, point: kafd.place.point, main: false, linked: false)
                try check(kafd.target(blocked) == nil && AtlasStop(kafd, door: blocked, region: sa) == nil,
                          "no route via a disputed exit")
            }
            try check(AtlasFootprints(bytes: raw + Data([32]), atlas: hash, region: sa) == nil, "changed file")
            try check(AtlasFootprints(bytes: raw, atlas: "bad", region: sa) == nil, "other map")
            let links = AtlasFootprints(bytes: raw, atlas: hash, region: sa)
            try check(links?.building.count == 1651 && links?.members.count == 959, "Riyadh polygon hints")
            let pampaID = "0073a194-5697-45c9-a8b5-48ca7ce2bfd7"
            let pampa = try await read(pampaID)
            try check(pampa.place.kind == "restaurant" && pampa.place.addressText != nil &&
                      pampa.place.street == nil && pampa.doors.isEmpty, "no inherited entrance or address")
            try check(pampa.footprintBuilding?.id == "way:1380326963" && pampa.footprintPlaces.count == 1, "separate hotel")
            let narcissus = try await read("way:1380326963")
            try check(narcissus.footprintPlaces.contains { $0.id == pampaID } &&
                      narcissus.doors.first?.main == true && narcissus.footprintPlaces.count == 2, "round trip")
            try check(narcissus.nearby.allSatisfy { $0.id != pampaID }, "no duplicate in nearby")
            let centre = try await read("way:264745917")
            try check(centre.footprintPlaces.count == 15 && centre.doors.count == 3, "Kingdom Centre")
            let estimated = try await read(centre.place.id, kind: "estimate")
            try check(estimated.place.id.isEmpty && estimated.doors.isEmpty && estimated.footprintPlaces.isEmpty,
                      "estimated shape acquired a real site")
            let unknown = try await read("way:330157670")
            try check(unknown.doors.isEmpty && unknown.place.address == nil, "orphan cannot supply entrance")
            let hotel = try await read("way:334204107")
            try check(hotel.place.kind == "hotel" && hotel.place.website != nil && hotel.place.phone != nil &&
                      hotel.doors.count == 1 && hotel.doors[0].main && !hotel.doors[0].linked, "Riyadh hotel")
            let first = try await read("way:80575197")
            let fourth = try await read("way:80575203")
            try check(first.doors.isEmpty && first.footprintPlaces.count == 5 &&
                      fourth.doors.count == 7 && !fourth.doors.contains(where: \.linked), "RUH terminals")
            let palace = try await read("relation:7746525", inTashkent: true)
            try check(palace.place.hours == "24/7" && palace.doors.first?.main == true && palace.doors.first?.linked == true, "City Palace")
            let large = try await read("way:32133588", inTashkent: true)
            try check(large.doors.count == 16 && large.badges(selected: large.doors.last).last?.number == 16,
                      "truncated entrance list")
            let a = try await read("relation:8721742", inTashkent: true)
            let b = try await read("way:144067242", inTashkent: true)
            let shared = a.doors.first { $0.id == "node:5919410873" }!
            try check(b.doors.contains { $0.id == shared.id } && AtlasStop(b, door: shared, region: uz) == nil,
                      "door ID shared by two sites must stay scoped to the selected site")
            let house = try await read("relation:13068899", inTashkent: true)
            let door = house.doors[0]
            try check(house.translated("ru").target(door) == door.point && door.id == "node:8990335511", "language")
            let stop = AtlasStop(house, door: door, region: uz)
            try check(stop?.point == door.point && stop?.doorID == door.id && stop?.doorNumber == 1, "entrance handed to journey")
            try check(AtlasDoorBadge.hit([(door, 24)]) == .miss, "outside touch")
            try check(AtlasDoorBadge.hit([(door, 8), (shared, 7)]) == .choose, "overlap needs a choice")
            try check(AtlasDoorBadge.hit([(shared, 19), (door, 1)]) == .select(door), "nearest visible badge")
            try cardPresentation(centre)
            var history = AtlasCardHistory()
            history.remember(.init(selection: house, door: door, center: door.point, zoom: 18.8))
            history.remember(.init(selection: b, door: shared, center: sa.anchor, zoom: 14))
            let previous = history.back()
            try check(previous?.door == door && previous?.center == door.point && previous?.zoom == 18.8 && !history.canGoBack,
                      "restore exact selection, entrance and viewport")
            let block = AtlasHit(id: "way:42", kind: "building", title: nil, point: sa.anchor)
            let name = AtlasHit(id: pampaID, kind: "place", title: "Pampa Grill", point: sa.anchor)
            let wrong = AtlasHit(id: "node:23", kind: "address", title: nil, point: sa.anchor)
            let right = AtlasHit(id: "way:42", kind: "address", title: nil, point: sa.anchor)
            try check(AtlasHit.pick(address: wrong, named: nil, footprint: block, road: nil, at: sa.anchor).kind == "building", "neighbour")
            try check(AtlasHit.pick(address: wrong, named: name, footprint: block, road: nil, at: sa.anchor).id == pampaID, "POI tap")
            try check(AtlasHit.pick(address: right, named: name, footprint: block, road: nil, at: sa.anchor).kind == "address", "same site")
            try await passenger(index, sa, pampa.place, hotel.place, kafd, hash)
            try await allSites(catalog, sa, index, expected: (50, 83, 81))
            try await allSites(catalog, uz, tashkent, expected: (846, 1898, 1898))
            print("PASS product 03: cards, exact identity, geometry, multi-entrance, history, preview and passenger checks", path)
        }
    }

    static func cardPresentation(_ centre: AtlasSelection) throws {
        var place = centre.place
        let english = "Nahdi pharmacy"
        let arabic = "صيدليه النهدى"
        place.title = english + " | " + arabic
        try check(place.cardTitles(language: "en") == [english, arabic] &&
                  place.cardTitles(language: "ar") == [arabic, english], "card follows map label language")
        place.title = arabic + " | " + english
        try check(place.cardTitles(language: "en") == [english, arabic] &&
                  place.title == arabic + " | " + english, "presentation preserves source")
        for original in ["A | B", "A |", "A | B | C", "أ | ب", "A | ١٢"] {
            place.title = original
            try check(place.cardTitles(language: "ar") == [original], "preserve ambiguous name")
        }
        let restaurant = AtlasPlace(id: "example", kind: "restaurant", title: english,
                                    point: place.point, source: place.source)
        let block = AtlasPlace(id: "example", kind: "building", title: english,
                               point: place.point, source: place.source)
        try check(restaurant.selectedSymbol(hint: "building.fill") == "fork.knife" &&
                  block.selectedSymbol(hint: "building.fill") == "building.fill" &&
                  block.selectedSymbol(hint: nil) == block.categoryIcon, "marker and heading agree")

        guard let last = centre.footprintPlaces.last, let door = centre.doors.first else {
            throw Failure.unexpected("missing Kingdom Centre fixtures")
        }
        let bookmark = AtlasCardHistory.Reading(row: "atlas.occupant." + last.id, allOccupants: true, expanded: true)
        var history = AtlasCardHistory()
        history.remember(.init(selection: centre, door: door, center: door.point, zoom: 18,
                               symbolHint: "building.fill", reading: bookmark))
        let previous = history.back()
        try check(previous?.reading == bookmark && previous?.door == door && previous?.symbolHint == "building.fill",
                  "restore the last occupant, detent, symbol and entrance together")
        for zoom in 1...13 {
            history.remember(.init(selection: centre, door: nil, center: centre.place.point, zoom: Double(zoom)))
        }
        for expected in (2...13).reversed() {
            let frame = history.back()
            try check(frame?.zoom == Double(expected) && frame?.reading == AtlasCardHistory.Reading(),
                      "fresh reading state and bounded history")
        }
        try check(!history.canGoBack, "retain at most twelve cards")
    }

    static func allSites(_ catalog: AtlasCatalog, _ region: AtlasCatalog.Region, _ index: AtlasIndex,
                         expected: (Int,Int,Int)) async throws {
        var db: OpaquePointer?
        let file = try catalog.database(region)
        guard sqlite3_open_v2(file.path, &db, SQLITE_OPEN_READONLY, nil) == SQLITE_OK else { throw Failure.unexpected("index") }
        defer { sqlite3_close(db) }
        var statement: OpaquePointer?
        let sql = "SELECT d.site_id,count(*) FROM doors d JOIN cards c ON c.id=d.site_id GROUP BY d.site_id"
        guard sqlite3_prepare_v2(db, sql, -1, &statement, nil) == SQLITE_OK else { throw Failure.unexpected("sites") }
        defer { sqlite3_finalize(statement) }
        var sites = 0, source = 0, total = 0
        while sqlite3_step(statement) == SQLITE_ROW {
            let id = String(cString: sqlite3_column_text(statement, 0))
            let item = AtlasPlace(id: id, kind: "building", title: "tap", point: region.anchor, source: "OpenStreetMap")
            let data = try await index.inspect(item)
            let count = Int(sqlite3_column_int(statement, 1))
            source += count
            let blocked = region.id == "sa-riyadh-ruh" && id == "way:380080481" ? 2 : 0
            try check(data.doors.count == count - blocked, "missing entrance for " + id)
            for door in data.doors {
                let stop = AtlasStop(data, door: door, region: region)
                try check(door.siteID == id && stop?.point == door.point && stop?.doorID == door.id, "bad handoff for " + id)
                total += 1
            }
            sites += 1
        }
        try check((sites, source, total) == expected, "regional count")
        print("PASS", region.id, sites, "parent cards,", total, "selectable of", source, "site-to-entrance links")
    }

    static func passenger(_ index: AtlasIndex, _ region: AtlasCatalog.Region, _ venue: AtlasPlace,
                          _ hotel: AtlasPlace, _ kafd: AtlasSelection, _ atlas: String) async throws {
        let access = "eb553bada4555cc52e8be53e661894dc8a061c5a4e0f96cf75c1371765c4bdb6"
        let graph = region.graph_sha256!
        let gazetteer = String(repeating: "a", count: 64)
        let origin = try PassengerOrigin("https://passenger.invalid")
        var manifest = SpectorMapRelease.Manifest(schema_version: 2, graph_sha256: graph, gazetteer_sha256: gazetteer,
            bounds: region.bounds, min_zoom: 8, max_zoom: 16, source: .init(attribution: "Synthetic", region: region.id))
        manifest.region_policy = .init(region_id: region.id, locales: region.locales, country_iso: "SA")
        let release = SpectorMapRelease(version: region.archive_sha256, manifest: manifest, tilejson: origin.endpoint("/tiles"),
            style_ar: origin.endpoint("/ar"), style_en: origin.endpoint("/en"), labels_available: false)
        let connection = PassengerConnection(origin: origin, code: "", sessionID: UUID(), expires: .distantFuture,
            fares: [.standard], driverSimulationEnabled: false, release: release)
        var station = RidePlace(name: kafd.place.title, point: kafd.place.point)
        station.sourceID = kafd.place.id
        station.sourceGazetteer = gazetteer
        let local = try await index.passengerCard(station, release: release, language: "ar")
        try check(local?.doors == kafd.doors, "passenger uses the filtered site")
        guard let stationRequest = PassengerPlaceRequest(hit: station, scope: AtlasPassengerScope(connection),
                                                        target: .destination, contextKey: nil) else {
            throw Failure.unexpected("station request")
        }
        let centre = ["lat": station.point.latitude, "lon": station.point.longitude]
        let blocked = [
            AtlasDoor(siteID: kafd.place.id, id: "node:14074434138", point: .init(latitude: 24.7666262, longitude: 46.6432736), main: false, linked: false),
            AtlasDoor(siteID: kafd.place.id, id: "node:14074434140", point: .init(latitude: 24.7667282, longitude: 46.6435628), main: false, linked: false)
        ]
        let rawDoors = (kafd.doors + blocked).reversed().map { door -> [String: Any] in
            ["id": door.id, "kind": "entrance", "coordinate": ["lat": door.point.latitude, "lon": door.point.longitude]]
        }
        let stationCard: [String: Any] = ["id": kafd.place.id, "label": kafd.place.title, "category": "transport",
            "coordinate": centre, "address": [String: String](), "access_sha256": access,
            "mapped_entrances": rawDoors, "entrances_truncated": false]
        let reply: [String: Any] = ["coordinate": centre, "graph_sha256": graph, "gazetteer_sha256": gazetteer,
            "selection": ["status": "found", "card": stationCard] as [String: Any]]
        let message = try JSONDecoder().decode(MobileMapService.PlaceSelectionReply.self,
                                                from: JSONSerialization.data(withJSONObject: reply))
        guard let preview = try stationRequest.preview(message, region: region, atlas: atlas) else {
            throw Failure.unexpected("station preview")
        }
        try check(preview.selection.doors == kafd.doors &&
                  blocked.allSatisfy { stationRequest.entrance($0, in: preview) == nil },
                  "passenger preview cannot reintroduce excluded doors")
        let fallback = try stationRequest.preview(message, region: region, atlas: "bad")
        try check(fallback?.selection.doors.isEmpty == true && fallback?.selection.place.point == station.point,
                  "unverified policy retains original place only")
        var hit = RidePlace(name: venue.title, point: venue.point)
        hit.sourceID = "overture:" + venue.id
        hit.sourceGazetteer = gazetteer
        let actual = try await index.passengerCard(hit, release: release, language: "en")
        try check(actual?.place.id == venue.id && actual?.doors.isEmpty == true, "namespaced Overture ID")
        hit.sourceID = "overture:" + hotel.id
        try check(try await index.passengerCard(hit, release: release, language: "en") == nil, "forged source")
        hit = RidePlace(name: hotel.title, point: hotel.point)
        hit.sourceID = hotel.id
        hit.sourceGazetteer = gazetteer
        guard let req = PassengerPlaceRequest(hit: hit, scope: AtlasPassengerScope(connection), target: .pickup, contextKey: nil)
            else { throw Failure.unexpected("request") }
        let point = ["lat": hotel.point.latitude, "lon": hotel.point.longitude]
        let body = MobileMapService.PlaceSelectionBody(coordinate: PassengerPoint(hit.point),
                                                       selected_place_id: hotel.id, language: "en")
        let encoded = try JSONSerialization.jsonObject(with: JSONEncoder().encode(body)) as? [String: Any]
        try check(encoded?.count == 3 && encoded?["selected_place_id"] as? String == "way:334204107"
                  && encoded?["coordinate"] as? [String:Double] == ["lat":24.7851974,"lon":46.728193]
                  && encoded?["language"] as? String == "en", "selected place request")
        let legacy = try JSONDecoder().decode(MobileMapService.PlaceSelectionReply.self, from:
            JSONSerialization.data(withJSONObject: ["coordinate":point, "graph_sha256":graph, "label":"Nearby"] as [String:Any]))
        try check(try req.preview(legacy, region: region, atlas: atlas) == nil, "nearby label cannot become an exact card")
        func response(_ variant: Int) throws -> MobileMapService.PlaceSelectionReply {
            // Synthetic payloads only, no request or dispatch.
            let door: [String: Any] = ["id":"node:14411698500", "kind": variant == 3 ? "taxi_stand" : "main_entrance",
                                      "coordinate":["lat":24.7854673,"lon":46.7273506]]
            let card: [String: Any] = ["id": variant == 1 ? "way:11" : hotel.id, "label": hotel.title, "category":"hotel",
                "coordinate":point, "address":[String:String](), "access_sha256":variant == 7 ? gazetteer : access,
                "mapped_entrances": variant == 2 ? [door,door] : [door], "entrances_truncated":variant == 6]
            var selection: [String: Any] = ["status":"found","card":card]
            if variant == 5 { selection = ["status":"not_found"] }
            let body: [String: Any] = ["coordinate":point, "graph_sha256": graph,
                "gazetteer_sha256": variant == 4 ? graph : gazetteer,
                "selection": selection]
            return try JSONDecoder().decode(MobileMapService.PlaceSelectionReply.self, from: JSONSerialization.data(withJSONObject: body))
        }
        let result = try req.preview(response(0), region: region, atlas: atlas)
        try check(result?.previewed == true && result?.selection.doors.first?.main == true, "candidate")
        try check(try req.preview(response(5), region: region, atlas: atlas) == nil, "missing card")
        try check(try req.preview(response(6), region: region, atlas: atlas)?.partial == true, "partial card")
        try check(try req.preview(response(7), region: region, atlas: atlas)?.selection.doors.isEmpty == true,
                  "mismatched access layer cannot supply entrances")
        for variant in 1...4 {
            do { _ = try req.preview(response(variant), region: region, atlas: atlas); throw Failure.unexpected("mismatched response") }
            catch RideError.conflict {}
        }
    }
}
