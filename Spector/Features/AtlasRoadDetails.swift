import SwiftUI

struct AtlasDriveFormat {
    let locale: Locale
    private func copy(_ key: String) -> String { SpectorCopy.text(key, locale: locale) }
    private func value(_ amount: Int, _ unit: String) -> String {
        amount.formatted(.number.locale(locale)) + " " + copy(unit)
    }

    func distance(_ metres: Double) -> String {
        guard metres >= 1_000 else { return value(Int(metres.rounded()), "atlas.metres") }
        return (metres / 1000).formatted(.number.precision(.fractionLength(1)).locale(locale)) + " " + copy("booking.km")
    }

    func duration(_ seconds: Double) -> String {
        let minutes = max(1, Int((seconds / 60).rounded()))
        if minutes < 60 { return value(minutes, "common.min") }
        let hours = value(minutes / 60, "road.hour")
        return minutes % 60 == 0 ? hours : hours + " " + value(minutes % 60, "common.min")
    }

    func summary(_ route: AtlasRoutePlan) -> String {
        duration(route.seconds) + " · " + distance(route.metres)
    }

    func gaps(_ route: AtlasRoutePlan) -> String {
        copy("road.toRoad") + " · " + copy("road.a") + " " + distance(route.startOffset) +
            " · " + copy("road.b") + " " + distance(route.endOffset)
    }
}

@MainActor
struct AtlasRoadDetails: View {
    let journey: AtlasJourney
    let traffic: AtlasTrafficStore
    let planner: AtlasRouting?
    let catalog: AtlasCatalog
    let language: String
    let selectRoad: (AtlasRoadSection) -> Void
    let country: AtlasCatalog.Region?
    let onFocus: (AtlasJourney.Side) -> Void
    let onRemove: (AtlasJourney.Side) -> Void
    let useLocation: () -> Void
    let onTest: (AtlasRoutePlan, UUID, AtlasRoutePriority) -> Void
    let onRestore: () -> Void
    @Environment(\.locale) private var locale
    @Environment(\.dismiss) private var dismiss
    @State private var detent = PresentationDetent.medium
    private var format: AtlasDriveFormat { AtlasDriveFormat(locale: locale) }
    private func copy(_ key: String) -> String { SpectorCopy.text(key, locale: locale) }

    var body: some View {
        NavigationStack {
            List {
                if journey.refreshingTimes {
                    HStack { ProgressView(); Text(verbatim: copy("traffic.updating")) }
                } else if let plan = journey.route {
                    Section {
                        Text(verbatim: format.summary(plan)).font(.title2.bold()).monospacedDigit()
                        if let end = journey.end {
                            AtlasArrivalPreview(plan: plan, regionID: end.regionID, withdrawn: traffic.withdrawn)
                        }
                        if plan.source.bundled {
                            NavigationLink {
                                AtlasRoadList(catalog: catalog, plan: plan, language: language) { section in
                                    dismiss()
                                    selectRoad(section)
                                }.onAppear { detent = .large }
                            } label: {
                                Label(copy("road.list"), systemImage: "list.bullet")
                            }
                            .accessibilityIdentifier("road.list")
                        }
                        if journey.sameRoads {
                            Text(verbatim: copy("road.same"))
                        }
                        Text(verbatim: copy(plan.trafficExpires != nil ? "traffic.caution" :
                            (plan.source == .testMotorcar ? "road.testLabel" : (plan.source == .localCar ? "guide.caution" : "road.caution"))))
                            .font(.subheadline).foregroundStyle(.secondary)
                        if plan.source == .testMotorcar {
                            Button(copy("road.restore")) { dismiss(); onRestore() }
                        }
                    }
                } else if let problem = journey.problem {
                    Section {
                        Text(verbatim: copy("journey.error." + problem.rawValue))
                        if problem == .outsideCoverage {
                            Text(verbatim: copy("road.available")).font(.footnote).foregroundStyle(.secondary)
                        }
                    }
                }
                #if DEBUG
                if let planner, let graph = journey.roadRegion(in: catalog), journey.problem != .tooClose,
                   journey.route?.source != .testMotorcar, let client = AtlasTrafficPreview() {
                    AtlasTrafficDetails(store: traffic, planner: planner, region: graph,
                                        plan: journey.route, client: client)
                }
                #endif
                if let start = journey.start { point(start, .start, journey.route?.startOffset) }
                if let end = journey.end { point(end, .end, journey.route?.endOffset) }
                #if DEBUG
                testSection
                #endif
            }
            .navigationTitle(copy("road.details")).navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button(copy("common.close")) { dismiss() }
                }
            }
        }.presentationDetents([.medium, .large], selection: $detent).presentationDragIndicator(.visible)
    }

    private func point(_ stop: AtlasStop, _ side: AtlasJourney.Side, _ gap: Double?) -> some View {
        Section {
            Button {
                dismiss()
                onFocus(side)
            } label: {
                HStack {
                    VStack(alignment: .leading, spacing: 5) {
                        Text(verbatim: stop.title).font(.headline)
                        if let number = stop.doorNumber {
                            Text(verbatim: copy("journey.door") + " " + number.formatted(.number.locale(locale)))
                        }
                        Text(verbatim: AtlasCardText.coordinates(stop.point)).font(.footnote.monospacedDigit())
                            .environment(\.layoutDirection, .leftToRight)
                        if let gap {
                            Text(verbatim: copy("road.toRoad") + " · " + format.distance(gap))
                                .font(.subheadline).foregroundStyle(.secondary)
                        }
                    }.foregroundStyle(Color.primary)
                    Spacer()
                    Image(systemName: "scope").foregroundStyle(Color.accentColor)
                }.contentShape(Rectangle())
            }
            .accessibilityHint(copy("near.map"))
            .accessibilityIdentifier("road.focus." + side.rawValue)
            if side == .start {
                Button { dismiss(); useLocation() } label: {
                    Label(copy("road.fromGPS"), systemImage: "location.fill")
                }
            }
            Button(role: .destructive) {
                dismiss()
                onRemove(side)
            } label: { Text(verbatim: copy("road.remove")) }
                .accessibilityIdentifier("road.remove." + side.rawValue)
        } header: {
            Text(verbatim: copy(side == .start ? "road.origin" : "map.destination"))
        } footer: {
            if let gap, gap > 5 {
                Text(verbatim: copy("road.walk"))
            }
        }
    }

    #if DEBUG
    @State private var running = false
    @State private var failed: String?
    @ViewBuilder private var testSection: some View {
        if let country, journey.fits(in: country), journey.problem != .tooClose,
           let client = AtlasMotorcarPreview() {
            Section {
                Text(verbatim: copy("road.send") + " " + client.host)
                    .font(.footnote).foregroundStyle(.secondary)
                if running { ProgressView() }
                else {
                    Button(copy("road.test")) { running = true }
                        .accessibilityIdentifier("road.test")
                }
                if let failed {
                    Text(verbatim: copy(failed)).font(.footnote).foregroundStyle(.secondary)
                }
            }
            .task(id: running) {
                guard running else { return }
                failed = nil
                let snapshot = journey
                do {
                    let result = try await client.plan(snapshot, country: country)
                    try Task.checkCancellation()
                    onTest(result, snapshot.revision, snapshot.priority)
                    dismiss()
                } catch {
                    guard !Task.isCancelled else { return }
                    switch error as? AtlasRoutingError {
                    case .outsideCoverage: failed = "journey.error.outsideCoverage"
                    case .noRoad: failed = "journey.error.noRoad"
                    case .noRoute: failed = "journey.error.noRoute"
                    default: failed = "journey.error.testFailed"
                    }
                }
                running = false
            }
        }
    }
    #endif
}

@MainActor
private struct AtlasRoadList: View {
    let catalog: AtlasCatalog
    let plan: AtlasRoutePlan
    let language: String
    let select: (AtlasRoadSection) -> Void
    @Environment(\.locale) private var locale
    @State private var sections: [AtlasRoadSection]?
    @State private var unavailable = false
    @State private var request = UUID()
    private func copy(_ key: String) -> String { SpectorCopy.text(key, locale: locale) }

    var body: some View {
        Group {
            if let sections {
                List {
                    Text(verbatim: copy("road.listHint")).foregroundStyle(.secondary).font(.footnote)
                        .listRowBackground(Color.clear)
                    ForEach(Array(sections.enumerated()), id: \.element.id) { index, section in
                        Button { select(section) } label: {
                            HStack(alignment: .firstTextBaseline, spacing: 10) {
                                Text(verbatim: (index + 1).formatted(.number.locale(locale)))
                                    .font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                                    .frame(minWidth: 18)
                                Text(verbatim: section.name ?? copy("road.unnamed"))
                                    .font(.body.weight(.medium)).foregroundStyle(.primary)
                                    .frame(maxWidth: .infinity, alignment: .leading)
                                Text(verbatim: AtlasDriveFormat(locale: locale).distance(section.metres))
                                    .font(.subheadline.monospacedDigit()).foregroundStyle(.secondary)
                                Image(systemName: "scope").foregroundStyle(Color.accentColor)
                            }.frame(minHeight: 44).contentShape(Rectangle())
                        }.buttonStyle(.plain)
                            .accessibilityHint(copy("near.map"))
                            .accessibilityIdentifier("road.part." + String(index))
                    }
                }
            } else if unavailable {
                ContentUnavailableView {
                    Label(copy("road.noNames"), systemImage: "road.lanes")
                } description: {
                    EmptyView()
                } actions: {
                    Button(copy("common.retry")) { unavailable = false; request = UUID() }
                }
            } else {
                ProgressView()
            }
        }
        .navigationTitle(copy("road.list")).navigationBarTitleDisplayMode(.inline)
        .task(id: request) {
            do {
                let result = try await AtlasRoadLabels.sections(for: plan, catalog: catalog, language: language)
                try Task.checkCancellation()
                sections = result
            } catch {
                if !Task.isCancelled { unavailable = true }
            }
        }
    }
}
