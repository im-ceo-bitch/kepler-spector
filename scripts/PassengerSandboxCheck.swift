import Foundation

#if os(Linux) && compiler(<6.4)
#error("Use Swift 6.4.2 or newer on Linux. Older FoundationNetworking can crash on a Bearer challenge.")
#endif

/// Host executable only. All calls go through passenger services. No operator
/// credentials, local demo, test endpoints, URLProtocol or simulator in this client.
@main @MainActor
struct PassengerSandboxCheck {
    enum Scenario: String {
        case read
        case directed = "--fixture-directed"
        case complete = "--fixture-complete"
        case cancel = "--fixture-cancel"
        case airport = "--fixture-airport"
        case jobs = "--fixture-jobs"
    }

    static func main() async {
        var stage = "arguments"
        do {
            let args = CommandLine.arguments
            guard (2...3).contains(args.count),
                  let mode = Scenario(rawValue: args.count == 2 ? "read" : args[2]) else {
                throw RideError.serviceUnavailable
            }
            let origin = try PassengerOrigin(args[1])
            // Refuse a mutating scenario on public servers before reading the credential.
            guard mode == .read || origin.url.host == "127.0.0.1" else { throw RideError.serviceUnavailable }
            stage = "pairing and map"
            guard let code = readLine() else { throw RideError.unauthorized }
            let connection = try await PassengerConnection.pair(origin: origin, code: code)
            try connection.validate()
            print("PASS session, release, styles and TileJSON")
            let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false,
                                                    attributes: [.posixPermissions: 0o700])
            defer { try? FileManager.default.removeItem(at: folder) }
            let journal = PassengerBookingJournal(file: folder.appendingPathComponent("booking.json"))
            func service() -> MobileRideService {
                MobileRideService(connection: connection,
                    transport: PassengerHTTP(origin: origin, code: connection.code, expires: connection.expires),
                    journal: journal)
            }

            stage = "session and active order"
            let first = service()
            let existing = try await first.recoverActiveRide()
            if mode == .read {
                print(existing == nil ? "PASS read only, no active order" : "PASS read only, active order present")
                return
            }
            if mode == .directed {
                guard existing == nil, try journal.record() == nil else { throw RideError.conflict }
                try await checkDirected(connection, first, service, stage: &stage)
                return
            }
            stage = "empty disposable synthetic sandbox"
            guard existing == nil, try journal.record() == nil,
                  connection.driverSimulationEnabled, connection.release.manifest.source.region == "saudi-synthetic",
                  connection.fares == [.comfort] else { throw RideError.conflict }
            if mode == .jobs {
                stage = "synthetic runs"
                try await checkJobs(first)
                return
            }

            stage = "search and pin confirmation"
            let maps = MobileMapService(connection: connection)
            if mode == .airport {
                // The smoke fixture overlaps the taxi staging area at 46.6705.
                // Exercise both the forbidden centre and the passenger-only edge.
                let restricted = try await maps.pickupOptions(.init(latitude: 24.7, longitude: 46.6705), siteID: nil)
                guard restricted.policy == .staging, restricted.candidates.isEmpty else { throw RideError.invalidRoute }
                print("PASS airport staging excluded")
            }
            let a = GeoPoint(latitude: 24.7, longitude: mode == .airport ? 46.67075 : 46.6705)
            let b = GeoPoint(latitude: 24.7, longitude: 46.6718)
            let hits = try await maps.search("Synthetic Main", nearby: a, language: "en", airport: false)
            guard hits.metadata?.status == .ok, !hits.places.isEmpty else { throw RideError.invalidRoute }
            let shortAddress = try await maps.search("ABCD1234", nearby: a, language: "en", airport: false)
            guard shortAddress.metadata?.status == .officialShortAddressUnavailable,
                  shortAddress.places.isEmpty, shortAddress.noticeKeys == ["address.shortAddressUnavailable"]
            else { throw RideError.conflict }
            print("PASS official short-address unsupported status")
            let pickup = try await pin(a, pickup: true, connection: connection, maps: maps, airport: mode == .airport)
            let dropoff = try await pin(b, pickup: false, connection: connection, maps: maps, airport: false)
            let draft = TripDraft(pickup: pickup, destination: dropoff)
            stage = "supply and operator policy"
            let supply = try await first.context(for: draft, fare: .comfort)
            if mode == .airport {
                guard supply.facilities.contains(where: { $0.kind == "airport_queue" && ($0.waiting ?? 0) > 0 })
                else { throw RideError.serviceUnavailable }
            } else if supply.nearby_available == 0 { throw RideError.serviceUnavailable }
            if let demand = supply.demand, demand.expected_requests_milli == nil {
                print("PASS live supply and demand retained without a forecast")
            }
            print("PASS search, pickup, reverse, policy and supply")

            stage = "route and quote"
            let estimate = try await JourneyEstimate.fetch(id: UUID(), draft: draft, supported: connection.fares,
                isCurrent: { true }, route: { try await maps.route(for: $0) },
                quotes: { try await first.quotes(for: $0) })
            guard let quote = estimate.live(at: Date()).first, quote.fare == .comfort,
                  quote.total.currency == "SAR", (700...5000).contains(quote.total.minorUnits)
            else { throw RideError.incorrectQuote }
            print("PASS matched route and bounded synthetic quote")

            stage = "single booking and assignment"
            let request = BookingRequest(idempotencyKey: UUID(), draft: draft, quote: quote, payment: .cash, preferences: [])
            var ride = try await first.book(request)
            for _ in 0..<20 where ride.phase == .searching {
                try await Task.sleep(for: .milliseconds(250))
                ride = try await first.status(id: ride.id)
            }
            guard ride.phase == .assigned, ride.request == request,
                  try journal.record()?.rideID == ride.id else { throw RideError.conflict }
            print("PASS assigned, exact request and accepted price")

            stage = "recover assigned order and pickup telemetry"
            let restarted = service()
            guard let recovered = try await restarted.recoverActiveRide(), ride.accepts(recovered),
                  recovered.phase == .assigned else { throw RideError.conflict }
            ride = try await live(recovered, state: "assigned", service: restarted)
            print("PASS restart, pickup position and ETA")
            stage = "accept"
            ride = try await advance(ride, to: .assigned, service: restarted)
            let accepted = try await restarted.decision(for: ride)
            guard accepted.state == "accepted" else { throw RideError.invalidTransition }
            print("PASS accepted")
            if mode == .cancel {
                stage = "cancel"
                ride = try await restarted.cancel(id: ride.id, expectedRevision: ride.serverRevision)
                guard ride.phase == .cancelled else { throw RideError.invalidTransition }
            } else {
                stage = "arrival"
                ride = try await advance(ride, to: .arrived, service: restarted)
                stage = "passenger position and ETA"
                ride = try await advance(ride, to: .inProgress, service: restarted)
                ride = try await live(ride, state: "in_progress", service: restarted)
                print("PASS arrived, in progress, passenger leg position and ETA")
                stage = "complete"
                ride = try await advance(ride, to: .completed, service: restarted)
            }
            stage = "terminal recovery, archive and acknowledgment"
            let terminal = service()
            guard let restored = try await terminal.recoverActiveRide(), restored == ride,
                  restored.request == request, restored.phase.isTerminal else { throw RideError.conflict }
            let archive = PassengerLocalArchive(file: folder.appendingPathComponent("archive.json"))
            let records = PassengerLocalData.merge([], [restored, restored], connected: true)
            guard records.count == 1 else { throw RideError.conflict }
            try archive.save(.init(history: records), connected: true)
            guard try archive.load(connected: true).history == records else { throw RideError.conflict }
            try await terminal.acknowledgeTerminal(id: ride.id, bookingID: request.idempotencyKey)
            guard try journal.record() == nil, try await service().recoverActiveRide() == nil
            else { throw RideError.conflict }
            print("PASS \(ride.phase.rawValue), terminal read, history, cleared journal and empty active order")
        } catch {
            // Never output bodies, URLs, coordinates, identifiers or raw network errors.
            let kind = (error as? RideError)?.errorDescription ?? (error is DecodingError ? "decode" : "transport or storage")
            FileHandle.standardError.write(Data("FAIL \(stage) [\(kind)]\n".utf8))
            exit(1)
        }
    }

    /// Requires the separate Rust directed journey fixture and its controlled
    /// GPS feed. This exercises the app's actual pin, booking and journal paths.
    static func checkDirected(_ connection: PassengerConnection, _ first: MobileRideService,
                              _ restart: () -> MobileRideService, stage: inout String) async throws {
        guard connection.maps06Enabled, connection.driverSimulationEnabled,
              connection.release.manifest.source.region == "saudi-journey-synthetic",
              connection.fares == [.comfort] else { throw RideError.conflict }
        let maps = MobileMapService(connection: connection)
        func endpoint(_ pickup: Bool) async throws -> RidePlace {
            let p = GeoPoint(latitude: 24.69986, longitude: pickup ? 46.67208 : 46.67308)
            var source = RidePlace(name: "Synthetic entrance", point: p)
            source.sourceID = pickup ? "node:41" : "node:51"
            source.sourceGazetteer = connection.release.manifest.gazetteer_sha256
            let state = PinSelection(pickup: pickup, gazetteer: connection.release.manifest.gazetteer_sha256,
                                     source: source, directed: true, covers: connection.release.contains)
            state.settle(at: p, language: "ar")
            guard let query = state.request else { throw RideError.invalidRoute }
            await state.resolve(query, service: maps, debounce: .zero)
            guard !state.canConfirm, let choice = state.choices.first(where: { $0.directedStop?.confirmable == true }),
                  choice.directedStop?.geometric_side == "right" else { throw RideError.invalidRoute }
            state.togglePreview(choice, requestID: query.id)
            guard let preview = state.preview else { throw RideError.invalidRoute }
            await state.checkPreview(preview, service: maps)
            guard let result = state.confirm(choice, requestID: query.id, language: "ar",
                                             previewID: preview.id, isSettled: { $0 == p }),
                  PassengerLocalData.validPlace(result) else { throw RideError.invalidRoute }
            return result
        }
        stage = "directed pickup"
        let a = try await endpoint(true)
        stage = "directed dropoff"
        let b = try await endpoint(false)
        let draft = TripDraft(pickup: a, destination: b)
        print("PASS both directed pins, side, recheck and explicit confirmation")
        stage = "bound quote and road"
        let preview = try await JourneyEstimate.fetch(id: UUID(), draft: draft, supported: connection.fares,
            isCurrent: { true }, route: { try await maps.route(for: $0) }, quotes: { try await first.quotes(for: $0) })
        guard let quote = preview.offers.first, let plan = quote.planID, preview.route?.planID == plan else {
            throw RideError.incorrectQuote
        }
        let request = BookingRequest(idempotencyKey: UUID(), draft: draft, quote: quote, payment: .cash, preferences: [])
        print("PASS directed geometry and authoritative quote share plan")
        stage = "directed assignment"
        let booked = try await first.book(request)
        guard booked.phase == .assigned, booked.request == request, booked.telemetry == nil else { throw RideError.conflict }
        stage = "directed recovery"
        let second = restart()
        guard var ride = try await second.recoverActiveRide(), ride == booked else { throw RideError.conflict }
        print("PASS assigned and recovered with the same stop pair and plan")
        func sample(_ ride: Ride, previous: PassengerLeg?) async throws -> PassengerLeg {
            for _ in 0..<36 {
                if let value = try? await second.leg(for: ride, previous: previous),
                   value.frame.arrival(at: Date()) != nil, !value.geometry.isEmpty,
                   previous == nil || value.frame.playback != nil {
                    guard VehicleObservation(ride: ride, epoch: UUID(), now: Date(), frame: value.frame, planID: value.plan_id, positionID: value.position_id, previousPositionID: value.previous_position_id) != nil else { throw RideError.invalidRoute }
                    return value
                }
                try await Task.sleep(for: .milliseconds(300))
            }
            throw RideError.serviceUnavailable
        }
        ride = try await advance(ride, to: .assigned, service: second)
        for pickup in [true, false] {
            stage = pickup ? "approach ETA" : "on-trip ETA"
            let beginning = try await sample(ride, previous: nil)
            guard beginning.frame.playback == nil, beginning.previous_position_id == nil else { throw RideError.conflict }
            stage = pickup ? "confirmed approach" : "confirmed passenger leg"
            let later = try await sample(ride, previous: beginning)
            guard later.previous_position_id == beginning.position_id, later.frame.matching == "matched",
                  later.frame.recordedAt > beginning.frame.recordedAt,
                  later.frame.arrival(at: later.frame.validUntil) == nil else { throw RideError.conflict }
            print("PASS \(later.leg) separate geometry, server ETA, matching, confirmed playback and expiry")
            if pickup {
                stage = "directed pickup bend"
                let bend = try await sample(ride, previous: later)
                guard bend.frame.playback?.intervals.first?.geometry.count == 3 else { throw RideError.invalidRoute }
                stage = "last pickup frame"
                let stop = try await sample(ride, previous: bend)
                guard stop.frame.point.represents(GeoPoint(latitude: 24.7, longitude: 46.67206)) else { throw RideError.invalidRoute }
                stage = "directed phase transitions"
                ride = try await advance(ride, to: .arrived, service: second)
                guard !later.matches(ride) else { throw RideError.conflict }
                ride = try await advance(ride, to: .inProgress, service: second)
            }
        }
        stage = "directed completion"
        ride = try await advance(ride, to: .completed, service: second)
        guard PassengerLocalData.historyRecord(ride, connected: true) != nil else { throw RideError.conflict }
        try await second.acknowledgeTerminal(id: ride.id, bookingID: request.idempotencyKey)
        guard try await restart().recoverActiveRide() == nil else { throw RideError.conflict }
        print("PASS completed directed trip, cleared booking journal")
    }

    static func pin(_ point: GeoPoint, pickup: Bool, connection: PassengerConnection,
                    maps: MobileMapService, airport: Bool) async throws -> RidePlace {
        let model = PinSelection(pickup: pickup, gazetteer: connection.release.manifest.gazetteer_sha256,
                                 source: nil, covers: connection.release.contains)
        model.settle(at: point, language: "ar")
        guard let request = model.request else { throw RideError.invalidRoute }
        await model.resolve(request, service: maps, debounce: .zero)
        if pickup {
            guard let options = model.options, options.policy == (airport ? .airport : .general),
                  !options.candidates.isEmpty || options.fallbackRequired else { throw RideError.invalidRoute }
        }
        guard let address = model.address,
              let confirmed = model.confirm(address, requestID: request.id, language: "ar", isSettled: { $0 == point })
        else { throw RideError.invalidRoute }
        return confirmed
    }

    static func advance(_ ride: Ride, to phase: RidePhase, service: MobileRideService) async throws -> Ride {
        guard let revision = ride.serverRevision else { throw RideError.invalidTransition }
        let next = try await service.advance(id: ride.id, expectedRevision: revision)
        guard next.phase == phase, next.serverRevision == revision + 1 else { throw RideError.invalidTransition }
        return next
    }

    static func live(_ initial: Ride, state: String, service: MobileRideService) async throws -> Ride {
        for _ in 0..<20 {
            let value = try await service.status(id: initial.id)
            guard value.serverRevision == initial.serverRevision else { throw RideError.conflict }
            if value.telemetry?.freshPoint(at: Date()) != nil {
                let estimate = try await service.decision(for: value)
                if estimate.state == state, value.remoteArrival(decision: estimate, at: Date()) != nil { return value }
            }
            try await Task.sleep(for: .milliseconds(300))
        }
        throw RideError.serviceUnavailable
    }

    static func checkJobs(_ service: MobileRideService) async throws {
        guard await service.runsEnabled else { throw RideError.unauthorized }
        let id = UUID()
        _ = try await service.startRun(id: id, requests: 1000)
        guard try await service.runs().contains(where: { $0.id == id }) else { throw RideError.conflict }
        for _ in 0..<100 {
            let job = try await service.readRun(id: id)
            if job.status == "completed" {
                guard job.processed_requests == 1000, job.report?.synthetic == true else { throw RideError.conflict }
                print("PASS completed synthetic job and report")
                let another = UUID()
                _ = try await service.startRun(id: another, requests: 10000)
                _ = try await service.cancelRun(id: another)
                for _ in 0..<50 {
                    let stopped = try await service.readRun(id: another)
                    if stopped.status == "cancelled" {
                        print("PASS cancellation confirmed for the second synthetic job")
                        return
                    }
                    guard stopped.status == "running" else { throw RideError.conflict }
                    try await Task.sleep(for: .milliseconds(200))
                }
                throw RideError.serviceUnavailable
            }
            guard job.status == "running" else { throw RideError.conflict }
            try await Task.sleep(for: .milliseconds(200))
        }
        throw RideError.serviceUnavailable
    }
}
