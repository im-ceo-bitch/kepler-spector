import Foundation

/// A live search hit and the authenticated release that produced it. The local
/// atlas never receives the passenger credential or supplies a bookable stop.
struct PassengerPlaceRequest: Identifiable, Sendable {
    let id = UUID()
    let hit: RidePlace
    let scope: AtlasPassengerScope
    let pickup: Bool
    let contextKey: String?

    init?(hit: RidePlace, scope: AtlasPassengerScope, target: AddressTarget, contextKey: String?) {
        guard target == .pickup || target == .destination,
              scope.release.contains(hit.point), hit.directedStop == nil, hit.pickupInfo == nil,
              hit.sourceGazetteer == scope.release.manifest.gazetteer_sha256,
              let source = hit.sourceID, (1...160).contains(source.utf8.count),
              source.trimmingCharacters(in: .whitespacesAndNewlines) == source,
              source.rangeOfCharacter(from: .controlCharacters) == nil else { return nil }
        self.hit = hit
        self.scope = scope
        self.pickup = target == .pickup
        self.contextKey = contextKey
    }

    struct Match: Sendable {
        let selection: AtlasSelection
        fileprivate let region: AtlasCatalog.Region
        fileprivate let requestID: UUID
        var previewed = false
        var partial = false
    }

    /// Use only a uniquely matching graph, region and exact indexed object.
    /// Keep the live result visible if the phone has a different map release.
    func resolve(root: URL, language: String, previewService: MobileMapService? = nil) async throws -> Match? {
        try Task.checkCancellation()
        let catalog = try AtlasCatalog(root: root)
        let manifest = scope.release.manifest
        let regions = catalog.regions.filter { region in
            !region.overview && region.graph_sha256 == manifest.graph_sha256 && region.contains(hit.point)
                && (manifest.region_policy.map { $0.region_id == region.id } ?? true)
                && (manifest.source.region.map { $0 == region.id } ?? true)
        }
        guard regions.count == 1, let region = regions.first else { return nil }
        #if DEBUG
        if let previewService, ProcessInfo.processInfo.arguments.contains("-spectorSelectedPlace") {
            let reply = try await previewService.selectedPlacePreview(hit, language: language, session: scope.scope)
            try Task.checkCancellation()
            return try preview(reply, region: region, atlas: catalog.display.base_atlas_sha256)
        }
        #endif
        let index = try AtlasIndex(catalog: catalog, region: region)
        guard let selection = try await index.passengerCard(hit, release: scope.release,
                                                            language: region.language(for: language)) else { return nil }
        try Task.checkCancellation()
        return Match(selection: selection, region: region, requestID: id)
    }

    #if DEBUG
    /// This preview never merges doors, contacts or policies from two releases.
    func preview(_ response: MobileMapService.PlaceSelectionReply, region: AtlasCatalog.Region,
                 atlas: String) throws -> Match? {
        let release = scope.release
        guard response.coordinate.point.represents(hit.point),
              response.graph_sha256 == release.manifest.graph_sha256,
              region.archive_sha256 == release.version,
              region.id == release.manifest.region_policy?.region_id,
              region.graph_sha256 == response.graph_sha256,
              region.contains(hit.point) else { throw RideError.conflict }
        guard let selection = response.selection else { return nil }
        guard response.gazetteer_sha256 == release.manifest.gazetteer_sha256 else { throw RideError.conflict }
        if selection.status == "not_found" && selection.card == nil { return nil }
        guard selection.status == "found", let card = selection.card, card.id == hit.sourceID,
              card.coordinate.point.represents(hit.point), card.mapped_entrances.count <= 64,
              card.mapped_entrances.isEmpty || SpectorMapRelease.fingerprint(card.access_sha256 ?? ""),
              let label = MobileMapService.SearchResult.Hit.clean(card.label) else { throw RideError.conflict }
        var seen = Set<String>()
        let doors: [AtlasDoor] = try card.mapped_entrances.map { entry in
            let point = entry.coordinate.point
            guard ["entrance", "main_entrance"].contains(entry.kind),
                  entry.id.range(of: #"^node:[1-9][0-9]{0,18}$"#, options: .regularExpression) != nil,
                  seen.insert(entry.id).inserted, region.contains(point) else { throw RideError.conflict }
            return AtlasDoor(siteID: card.id, id: entry.id, point: point, main: entry.kind == "main_entrance", linked: false)
        }
        let place = AtlasPlace(id: card.id, kind: card.category, title: label, point: hit.point,
                               source: "Spector Maps", street: MobileMapService.SearchResult.Hit.clean(card.address.street),
                               number: MobileMapService.SearchResult.Hit.clean(card.address.building_number))
        let rules = AtlasDoorRules.verified(region, atlas: atlas)
        let selectable = doors.filter {
            guard let rules, rules.access_sha256 == card.access_sha256 else { return false }
            return rules.allows(site: card.id, door: $0.id)
        }.sorted { $0.main == $1.main ? $0.id < $1.id : $0.main }
        let data = AtlasSelection(place: place, doors: selectable, nearby: [])
        return Match(selection: data, region: region, requestID: id, previewed: true, partial: card.entrances_truncated)
    }
    #endif

    /// Even two requests for the same site may belong to different sessions.
    func entrance(_ door: AtlasDoor, in match: Match) -> AtlasStop? {
        guard match.requestID == id,
              let seed = AtlasStop(match.selection, door: door, region: match.region),
              scope.accepts(seed) else { return nil }
        return seed
    }
}

#if canImport(SwiftUI) && canImport(UIKit)
import SwiftUI

@MainActor
struct PassengerPlaceCard: View {
    let request: PassengerPlaceRequest
    let enabled: Bool
    let service: (any PassengerMapService)?
    let review: (AtlasStop?) -> Void

    @Environment(\.locale) private var locale
    @Environment(\.dismiss) private var dismiss
    @State private var match: PassengerPlaceRequest.Match?
    @State private var door: AtlasDoor?
    @State private var loading = true
    @State private var failed = false
    @State private var retry = 0

    private func copy(_ key: String) -> String { SpectorCopy.text(key, locale: locale) }

    private var seed: AtlasStop? {
        guard let match, let door else { return nil }
        return request.entrance(door, in: match)
    }

    var body: some View {
        NavigationStack {
            VStack(alignment: .leading, spacing: 0) {
                heading
                Divider()
                if loading {
                    ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity)
                } else if let match {
                    AtlasCardContent(selection: match.selection, door: door, onDoor: { door = $0 },
                                     onPlace: nil, onBrowse: nil, overview: false, onReport: nil)
                } else {
                    serverOnly
                }
                Divider()
                footer
            }
            .background(Color.spectorSurface)
            .navigationTitle(copy("rideCard.title")).navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(copy("common.close")) { dismiss() }
                }
            }
            .task(id: retry) { await load() }
        }
        .presentationDetents([.large])
        .presentationDragIndicator(.visible)
    }

    private var heading: some View {
        VStack(alignment: .leading, spacing: 6) {
            if let key = request.contextKey {
                Text(verbatim: copy(key)).font(.footnote.weight(.semibold)).foregroundStyle(.secondary)
            }
            Text(verbatim: request.hit.name).font(.title3.bold()).lineLimit(3)
                .accessibilityAddTraits(.isHeader).accessibilityIdentifier("passengerCard.name")
            if !request.hit.detail.isEmpty {
                Text(verbatim: request.hit.detail).font(.subheadline).lineLimit(3).foregroundStyle(.secondary)
            }
            if let item = match?.selection.place {
                Text(verbatim: copy(item.categoryKey) + " · " + copy(match?.previewed == true ? "rideCard.preview" : "rideCard.onDevice"))
                    .font(.caption.weight(.medium)).foregroundStyle(.secondary)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding()
    }

    private var serverOnly: some View {
        let point = request.hit.point
        return ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                Label(copy(failed ? "rideCard.loadFailure" : "rideCard.noMatch"), systemImage: "info.circle")
                    .font(.subheadline).foregroundStyle(.secondary)
                    .accessibilityIdentifier("passengerCard.serverOnly")
                if failed {
                    Button(copy("common.retry")) { retry += 1 }
                        .buttonStyle(.bordered)
                }
                Text(verbatim: String(format: "%.6f, %.6f", locale: Locale(identifier: "en_US_POSIX"),
                                      point.latitude, point.longitude))
                    .font(.body.monospacedDigit()).textSelection(.enabled)
                    .environment(\.layoutDirection, .leftToRight)
                    .accessibilityIdentifier("passengerCard.coordinates")
            }.frame(maxWidth: .infinity, alignment: .leading).padding()
        }.frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private var footer: some View {
        let selected = seed
        let blocked = door != nil && selected == nil
        let title = request.pickup ? "journey.verifyStart" : "journey.verifyEnd"
        return VStack(spacing: 8) {
            if match?.partial == true {
                Text(verbatim: copy("rideCard.partial")).font(.footnote).foregroundStyle(.secondary)
            }
            if door != nil {
                Text(verbatim: copy(blocked ? "journey.outside" : "rideCard.checkEntrance"))
                    .font(.footnote).foregroundStyle(.secondary).multilineTextAlignment(.center)
            }
            SpectorPrimaryButton(title: title, enabled: enabled && !loading && !blocked) {
                // A rejected door must never fall back to the building center.
                guard enabled, !loading, !blocked else { return }
                review(selected)
            }.accessibilityIdentifier("passengerCard.review")
        }.padding(.horizontal).padding(.vertical, 10)
    }

    private func load() async {
        loading = true
        failed = false
        match = nil
        door = nil
        do {
            guard let root = AtlasCatalog.resourceDirectory else { throw AtlasFailure.unavailable }
            let language = locale.language.languageCode?.identifier ?? "en"
            let result = try await request.resolve(root: root, language: language, previewService: service as? MobileMapService)
            try Task.checkCancellation()
            match = result
            loading = false
        } catch {
            guard !Task.isCancelled else { return }
            failed = true
            loading = false
        }
    }
}
#endif
