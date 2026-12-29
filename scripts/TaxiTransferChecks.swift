import Foundation

/// In-memory wire fixture with the production DTOs, file journal and state
/// transitions. Never sends network requests or saves pairing credentials.
private actor TaxiWire: PassengerRideTransport {
    let trip: TripDraft
    let session: UUID
    let order = UUID(), quote = UUID()
    let graph: String
    private(set) var writes = 0
    private(set) var cancellations = 0
    private var booking: String?
    private var phase = "requested"
    private var revision = 1
    private var restrictPickup = true
    private var loseReply: Bool
    private let created = Int64(Date().timeIntervalSince1970 * 1000) - 10000
    init(_ trip: TripDraft, _ connection: PassengerConnection, lose: Bool) {
        self.trip = trip
        session = connection.sessionID
        graph = connection.release.version
        loseReply = lose
    }
    func allowPickup() { restrictPickup = false }
    func advance(_ next: String, _ id: Int) { phase = next; revision = id }

    typealias Body = [String: Any]
    private func decode<T: Decodable>(_ value: Any) throws -> T {
        let bytes = try JSONSerialization.data(withJSONObject: value, options: [.fragmentsAllowed])
        return try JSONDecoder().decode(T.self, from: bytes)
    }
    private var fare: Body {
        ["id": quote.uuidString, "service_class": "comfort", "total_halalas": 7125, "currency": "SAR",
         "expires_at_ms": created + 3600000, "distance_m": 35420, "driving_seconds": 2500, "plan_id": graph]
    }
    private var ride: Body {
        func point(_ p: GeoPoint) -> Body { ["lat": p.latitude, "lon": p.longitude] }
        return ["id": order.uuidString, "booking_id": booking!, "pickup": point(trip.pickup.point),
                "dropoff": point(trip.destination!.point), "state": phase, "revision": revision,
                "created_at_ms": created, "updated_at_ms": created + Int64(revision), "quote": fare]
    }
    func get<T: Decodable>(_ path: String) async throws -> T {
        switch path {
        case "/v1/mobile/session":
            let value: Body = ["mode": "sandbox", "api_version": 1, "maps06": PassengerConnection.directedVersion,
                "session_id": session.uuidString, "expires_at_ms": created + 3600000, "service_classes": ["comfort"],
                "driver_simulation_enabled": false,
                "map": ["version": graph, "graph_sha256": graph, "gazetteer_sha256": graph]]
            return try decode(value)
        case "/v1/mobile/bookings/active":
            if booking == nil || ["completed","cancelled"].contains(phase) { return try decode(NSNull()) }
            return try decode(ride)
        case "/v1/mobile/bookings/" + order.uuidString.lowercased(): return try decode(ride)
        default: fatalError("Unexpected GET \(path)")
        }
    }
    func post<T: Decodable, B: Encodable>(_ path: String, _ value: B) async throws -> T {
        let data = try JSONEncoder().encode(value)
        let body = try JSONSerialization.jsonObject(with: data) as! Body
        switch path {
        case "/v1/mobile/quotes":
            for (key, role) in [("pickup_stop", "pickup"), ("dropoff_stop", "dropoff")] {
                let selection = body[key] as! Body
                let request = selection["request"] as! Body
                precondition(request["role"] as? String == role && request["site_id"] == nil)
                precondition(Set(selection.keys) == ["selection_id","request"])
            }
            return try decode([fare])
        case "/v1/mobile/pickup":
            let p = body["coordinate"] as! Body
            precondition(p["lat"] as? Double == trip.pickup.point.latitude && body["site_id"] == nil)
            return try decode(["graph_sha256": graph, "gazetteer_sha256": graph,
              "policy_status": restrictPickup ? "sandbox_staging_not_passenger_pickup" : "no_applicable_operator_zone"])
        case "/v1/mobile/bookings":
            writes += 1
            precondition(writes == 1 && body["expected_total_halalas"] as? Int == 7125)
            precondition(body["plan_id"] as? String == graph && body["quote_id"] as? String == quote.uuidString)
            booking = body["booking_id"] as? String
            if loseReply { throw RideError.serviceUnavailable }
            return try decode(ride)
        case "/v1/mobile/bookings/" + order.uuidString.lowercased() + "/cancel":
            cancellations += 1
            precondition(phase == "assigned" && cancellations == 1)
            advance("cancelled", revision + 1)
            return try decode(ride)
        default: fatalError("Unexpected POST \(path)")
        }
    }
}

@main
struct TaxiTransferChecks {
    static func main() async throws {
        let catalog = try AtlasCatalog(root: URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true))
        let ksa = catalog.regions.first { $0.id == "sa-riyadh-ruh" }!
        let uz = catalog.regions.first { $0.id == "uz-tashkent" }!
        let now = Date()
        func mark(_ lat: Double, _ lon: Double, _ region: AtlasCatalog.Region, _ title: String) -> AtlasStop {
            AtlasStop(fix: .init(latitude: lat, longitude: lon), accuracy: 8, timestamp: now,
                      now: now, region: region, title: title)!
        }
        let a = mark(24.69065, 46.67533, ksa, "الرياض")
        let b = mark(24.9628409, 46.7005984, ksa, "RUH T1")
        let t = mark(41.31058, 69.27238, uz, "Ташкент")
        let index = try AtlasIndex(catalog: catalog, region: uz)
        let house = try await index.search("Fidoiylar 29").first { $0.id == "relation:13068899" }!
        let card = try await index.inspect(house)
        let door = card.doors.first { $0.id == "node:8990335511" }!
        let f = AtlasStop(card, door: door, region: uz)!
        precondition(f.point.represents(.init(latitude: 41.2415535, longitude: 69.3619801)))
        var guest = PassengerDraft()
        precondition(!guest.editing && guest.next == .destination && guest.intent == nil)
        guest.choose(.business)
        guest.choose(.electric)
        precondition(guest.fare == .business)
        guest.set(.end, stop: b)
        precondition(guest.editing && guest.next == .pickup && guest.intent == nil)
        guest.set(.start, stop: b)
        precondition(guest.next == .separate && guest.intent == nil)
        guest.set(.start, stop: a)
        let requested = guest.intent!
        precondition(requested.preferredFare == .business && requested.origin == a && requested.destination == b)
        let priorRevision = guest.journey.revision
        guest.reverse()
        precondition(guest.intent?.origin == b && guest.intent?.destination == a)
        precondition(!guest.finish(.failure(AtlasRoutingError.noRoute), revision: priorRevision))
        guest.importStops(requested)
        precondition(guest.intent == requested)
        guest.back()
        precondition(!guest.editing && guest.intent == nil && guest.journey.start == a)
        guest.set(.end, stop: f)
        precondition(guest.next == .pickup && guest.journey.end?.doorID == door.id)
        guest.set(.start, stop: t)
        precondition(guest.intent?.destination.doorID == door.id)
        print("PASS guest preflight, class, entrance, A/B, reversal, stale callbacks and regional isolation")
        var journey = AtlasJourney()
        precondition(AtlasTaxiIntent(journey) == nil)
        journey.set(.end, b)
        precondition(AtlasTaxiIntent(journey)?.origin == nil && AtlasTaxiIntent(journey)?.destination == b)
        journey.set(.start, a)
        let intent = AtlasTaxiIntent(journey)!
        precondition(intent.destination == b && intent.origin == a && journey.route == nil)
        journey.set(.start, b)
        precondition(AtlasTaxiIntent(journey) == nil)
        journey = AtlasJourney()
        journey.set(.start, t)
        journey.set(.end, f)
        let uzIntent = AtlasTaxiIntent(journey)!
        precondition(uzIntent.destination.doorID == door.id && uzIntent.destination.point == door.point)
        let origin = try PassengerOrigin("https://fixture.invalid")
        let hash = String(repeating: "a", count: 64)
        let release = SpectorMapRelease(version: hash,
            manifest: .init(schema_version: 1, graph_sha256: hash, gazetteer_sha256: hash,
                bounds: [46.30,24.30,47.20,25.1], min_zoom: 6, max_zoom: 16, source: .init(attribution: "Synthetic")),
            tilejson: origin.endpoint("/tilejson"), style_ar: origin.endpoint("/ar"),
            style_en: origin.endpoint("/en"), labels_available: true)
        func pair(_ session: UUID = UUID()) -> PassengerConnection {
            .init(origin: origin, code: hash, sessionID: session, expires: now.addingTimeInterval(3600),
                  fares: [.comfort], driverSimulationEnabled: false, release: release,
                  maps06: PassengerConnection.directedVersion)
        }
        let connection = pair()
        // The exact request/response examples supplied to Maps must also
        // pass the shipping decoder. Run this script from the repository root.
        let doc = try String(contentsOfFile: "docs/PRODUCT_07.md", encoding: .utf8)
        let fence = String(repeating: "\u{0060}", count: 3)
        let examples = doc.components(separatedBy: fence + "json\n").dropFirst().map {
            Data($0.components(separatedBy: "\n" + fence)[0].utf8)
        }
        precondition(examples.count == 2)
        let example = try JSONDecoder().decode(DirectedStop.Request.self, from: examples[0])
        let response = try JSONDecoder().decode(DirectedEndpointResponse.self, from: examples[1])
        let options = try response.options(for: example, release: release)
        precondition(example.coordinate.point == b.point && options.policy == .airport && options.candidates.count == 1)
        var sample = options.candidates[0]
        sample.pickupInfo?.selectedPolicy = options.policy.rawValue
        try sample.requireTaxiReview(pickup: true, release: release)
        print("PASS example RUH endpoint • documented payload accepted by mobile decoder")
        let draft = TripDraft(destination: nil)
        precondition(!AtlasTaxiTransfer(intent: uzIntent, connection: connection, draft: draft, confirmed: false).insideRelease)
        var transfer = AtlasTaxiTransfer(intent: intent, connection: connection, draft: draft, confirmed: false)
        precondition(transfer.insideRelease && transfer.current(connection, draft: draft, confirmed: false, editable: true))
        precondition(!transfer.current(connection, draft: draft, confirmed: false, editable: false))
        precondition(!transfer.current(pair(), draft: draft, confirmed: false, editable: true))
        precondition(!transfer.current(connection, draft: draft, confirmed: true, editable: true))
        precondition(!transfer.current(connection, draft: draft, confirmed: false, editable: true, now: connection.expires))
        precondition(!transfer.current(connection, draft: TripDraft(), confirmed: false, editable: true))
        func place(_ mark: AtlasStop, _ role: String, _ side: String = "right", _ access: String? = nil) -> RidePlace {
            let road = GeoPoint(latitude: mark.point.latitude + 0.00004, longitude: mark.point.longitude)
            var p = RidePlace(name: mark.title, point: road)
            p.directedStop = DirectedStop(selection_id: String(repeating: role == "pickup" ? "b" : "c", count: 64),
                request: .init(role: role, coordinate: .init(mark.point), site_id: nil, horizontal_accuracy_m: nil),
                road: road, graph_sha256: hash, gazetteer_sha256: hash, access_sha256: access,
                geometric_side: side, driving_side: "right", fallback_reasons: [])
            let policy = PickupOptions.Policy.general.rawValue
            p.sourceGazetteer = hash
            p.pickupInfo = PickupInfo(evidence: "mapped_taxi_stand", confidence: "mapped_evidence_with_path",
                entry_kind: nil, linked_site_ids: [], passenger_offset_m: 4.45,
                walking: .init(status: "mapped_path", distance_m: 7, passenger_gap_m: 1, road_gap_m: 2),
                requires_local_confirmation: true, fallback_required: false, site_status: "not_requested",
                policy_status: policy, selectedPolicy: policy, stopping_permission_verified: false,
                pedestrian_access_verified: false, curb_side_verified: false)
            return p
        }
        try transfer.select(place(b, "dropoff"), pickup: false)
        precondition((try? transfer.reviewed()) == nil && draft.destination == nil)
        var unconfirmed = place(a, "pickup")
        unconfirmed.pickupInfo?.selectedPolicy = nil
        var blocked = place(a, "pickup")
        blocked.pickupInfo?.selectedPolicy = PickupOptions.Policy.staging.rawValue
        var missing = place(a, "pickup")
        missing.pickupInfo = nil
        for bad in [unconfirmed, blocked, missing, place(a, "dropoff"), place(a, "pickup", "left"), place(t, "pickup"),
                    place(b, "pickup"), place(a, "pickup", "right", hash), RidePlace.olaya] {
            do { try transfer.select(bad, pickup: true); fatalError("Invalid pickup accepted") } catch {}
            precondition(transfer.pickup == nil && transfer.dropoff?.name == b.title)
        }
        try transfer.select(place(a, "pickup"), pickup: true)
        let verified = try transfer.reviewed()
        precondition(verified.pickup.point != a.point && verified.destination?.point != b.point)
        precondition(verified.pickup.passengerPin.point == a.point && verified.destination?.passengerPin.point == b.point)
        var legacy = connection
        legacy.maps06 = nil
        precondition(!transfer.current(legacy, draft: draft, confirmed: false, editable: true))
        var old = AtlasTaxiTransfer(intent: intent, connection: legacy, draft: draft, confirmed: false)
        do { try old.select(verified.pickup, pickup: true); fatalError("Directed downgrade") } catch {}
        try old.select(RidePlace(name: a.title, point: a.point), pickup: true)
        try old.select(RidePlace(name: b.title, point: b.point), pickup: false)
        let legacyTrip = try old.reviewed()
        precondition(legacyTrip.pickup.directedStop == nil)
        try await exercise(verified, connection, cancel: false)
        try await exercise(verified, connection, cancel: true)
        print("PASS taxi handoff • Riyadh → RUH T1 • Tashkent → Fidoiylar 29 door isolated from Saudi scope")
        print("PASS synthetic sandbox • staging • quote/plan • lost reply • relaunch • revision • cancellation • completion • journal")
    }

    private static func exercise(_ trip: TripDraft, _ connection: PassengerConnection, cancel: Bool) async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        let journal = PassengerBookingJournal(file: folder.appendingPathComponent("booking.json"))
        let wire = TaxiWire(trip, connection, lose: !cancel)
        func service() -> MobileRideService {
            MobileRideService(connection: connection, transport: wire, journal: journal)
        }
        let client = service()
        let empty = try await client.recoverActiveRide()
        precondition(empty == nil)
        let offer = try await client.quotes(for: trip).first!
        let request = BookingRequest(idempotencyKey: UUID(), draft: trip, quote: offer, payment: .cash, preferences: [])
        do { _ = try await client.book(request); fatalError("Staging accepted") }
        catch PickupSubmissionFailure.staging {}
        let blocked = await wire.writes
        let record = try journal.record()
        precondition(blocked == 0 && record == nil)
        await wire.allowPickup()
        if cancel {
            let first = try await client.book(request)
            let replay = try await client.book(request)
            precondition(first.phase == .searching && first.id == replay.id)
        } else {
            do { _ = try await client.book(request); fatalError("Expected lost response") }
            catch RideError.serviceUnavailable {}
            let pending = try await client.hasPendingSubmission()
            precondition(pending)
        }
        let connected = service()
        let active = try await connected.recoverActiveRide()!
        precondition(active.request == request && active.phase == .searching)
        await wire.advance("assigned", 2)
        let assigned = try await connected.status(id: active.id)
        precondition(assigned.phase == .assigned)
        do { _ = try await connected.cancel(id: active.id, expectedRevision: 1); fatalError("Stale cancellation") }
        catch RideError.conflict {}
        if cancel {
            let closed = try await connected.cancel(id: active.id, expectedRevision: 2)
            precondition(closed.phase == .cancelled)
        } else {
            await wire.advance("arrived", 3)
            let arrived = try await connected.status(id: active.id)
            precondition(arrived.phase == .arrived)
            await wire.advance("in_progress", 4)
            let riding = try await connected.status(id: active.id)
            precondition(riding.phase == .inProgress)
            await wire.advance("completed", 5)
        }
        let resumed = service()
        let final = try await resumed.recoverActiveRide()!
        precondition(final.phase == (cancel ? .cancelled : .completed) && final.request == request)
        try await resumed.acknowledgeTerminal(id: final.id, bookingID: UUID())
        let before = try journal.record()
        precondition(before?.rideID == final.id)
        try await resumed.acknowledgeTerminal(id: final.id, bookingID: request.idempotencyKey)
        let after = try journal.record()
        let writes = await wire.writes
        let cancellations = await wire.cancellations
        precondition(after == nil && writes == 1 && cancellations == (cancel ? 1 : 0))
    }
}
