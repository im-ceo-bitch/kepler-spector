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

extension AtlasJourney {
    /// Never present an expired traffic estimate on the frame before the
    /// report subscription invalidates its route.
    var waitingForEstimate: Bool {
        if refreshingTimes { return true }
        // Either option can be the only one with a measured edge. Keep
        // an expired alternative out of the chooser until the store renews it.
        let now = Date()
        if let expiry = route?.trafficExpires, expiry <= now { return true }
        if let expiry = alternative?.trafficExpires, expiry <= now { return true }
        return false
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
    @Environment(\.dynamicTypeSize) private var type
    @State private var detent = PresentationDetent.medium
    private var format: AtlasDriveFormat { AtlasDriveFormat(locale: locale) }
    private func copy(_ key: String) -> String { SpectorCopy.text(key, locale: locale) }

    private var blue: Color { Color.atlasRouteAccent }

    private func caution(_ plan: AtlasRoutePlan) -> String {
        if plan.trafficExpires != nil { return copy("traffic.caution") }
        switch plan.source {
        case .testMotorcar: return copy("road.testLabel")
        case .localCar: return copy("guide.caution")
        case .regional: return copy("road.caution")
        }
    }

    @ViewBuilder private func summary(_ plan: AtlasRoutePlan) -> some View {
        Section {
            VStack(alignment: .leading, spacing: 6) {
                if plan.source.bundled && !journey.sameRoads {
                    Label(copy(journey.priority == .time ? "journey.time" : "journey.distance"),
                          systemImage: journey.priority == .time ? "clock" : "ruler")
                        .font(.subheadline.weight(.medium)).foregroundStyle(.secondary)
                }
                Text(verbatim: format.summary(plan))
                    .font(.title2.bold()).monospacedDigit()
                if let end = journey.end {
                    AtlasArrivalPreview(plan: plan, regionID: end.regionID, withdrawn: traffic.withdrawn)
                }
                if journey.sameRoads {
                    Text(verbatim: copy("road.same"))
                        .font(.subheadline).foregroundStyle(.secondary)
                }
            }
            .fixedSize(horizontal: false, vertical: true).padding(.vertical, 4)
            if plan.source.bundled {
                NavigationLink {
                    ScrollView {
                        AtlasRoadRows(catalog: catalog, plan: plan, language: language,
                                      revision: journey.revision, priority: journey.priority) { item in
                            dismiss()
                            selectRoad(item)
                        }
                        .padding(.horizontal, 16).padding(.top, 8).padding(.bottom, 22)
                    }
                    .scrollBounceBehavior(.basedOnSize, axes: .vertical)
                    .background(Color.spectorSurface)
                    .navigationTitle(copy("road.list")).navigationBarTitleDisplayMode(.inline)
                    .onAppear { detent = .large }
                } label: {
                    Label(copy("road.list"), systemImage: "list.bullet")
                        .font(.body.weight(.medium))
                        .frame(minHeight: 44)
                }
                .accessibilityIdentifier("road.list")
            }
            if plan.source == .testMotorcar {
                Button(copy("road.restore")) { dismiss(); onRestore() }
            }
        } footer: {
            Text(verbatim: caution(plan))
                .font(.footnote).foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .listRowBackground(Color.spectorField)
    }

    var body: some View {
        NavigationStack {
            List {
                if journey.waitingForEstimate || (journey.pending && !traffic.withdrawn) {
                    HStack(spacing: 10) {
                        ProgressView()
                        Text(verbatim: copy(journey.waitingForEstimate ? "traffic.updating" : "journey.calculating"))
                    }
                } else if let plan = journey.route {
                    summary(plan)
                } else if traffic.withdrawn {
                    Label(copy("traffic.withdrawn"), systemImage: "exclamationmark.triangle")
                } else if let problem = journey.problem {
                    Section {
                        let blocked = problem == .noRoute && traffic.snapshot?.closures.isEmpty == false
                        Label(copy(blocked ? "traffic.blocked" : "journey.error." + problem.rawValue),
                              systemImage: "exclamationmark.triangle")
                        if problem == .outsideCoverage {
                            Text(verbatim: copy("road.available")).font(.footnote).foregroundStyle(.secondary)
                        }
                    }
                    .listRowBackground(Color.spectorField)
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
            .listStyle(.insetGrouped)
            .scrollContentBackground(.hidden)
            .background(Color.spectorSurface)
            .navigationTitle(copy("road.details")).navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button(copy("common.close")) { dismiss() }
                }
            }
        }
        .presentationDetents([.medium, .large], selection: $detent)
        .onChange(of: type, initial: true) { _, next in
            if next.isAccessibilitySize { detent = .large }
        }
        .presentationDragIndicator(.visible)
        .presentationCornerRadius(SpectorDesign.Radius.sheet)
        .presentationBackground(Color.spectorSurface)
    }

    private func point(_ stop: AtlasStop, _ side: AtlasJourney.Side, _ gap: Double?) -> some View {
        Section {
            Button {
                dismiss()
                onFocus(side)
            } label: {
                HStack(spacing: 10) {
                    VStack(alignment: .leading, spacing: 4) {
                        Text(verbatim: stop.title).font(.headline)
                        if let number = stop.doorNumber {
                            Label(copy("journey.door") + " " + number.formatted(.number.locale(locale)),
                                  systemImage: "door.left.hand.open")
                                .font(.subheadline.weight(.medium))
                        }
                        Text(verbatim: AtlasCardText.coordinates(stop.point))
                            .font(.footnote.monospacedDigit())
                            .foregroundStyle(.secondary)
                            .environment(\.layoutDirection, .leftToRight)
                        if let gap {
                            Text(verbatim: copy("road.toRoad") + " · " + format.distance(gap))
                                .font(.footnote).foregroundStyle(.secondary)
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .multilineTextAlignment(.leading).fixedSize(horizontal: false, vertical: true)
                    Image(systemName: "scope").font(.title3).foregroundStyle(blue)
                        .dynamicTypeSize(...DynamicTypeSize.xxxLarge)
                        .frame(width: 36, height: 44).accessibilityHidden(true)
                }
                .padding(.vertical, 4)
                .contentShape(Rectangle())
            }
            .buttonStyle(SpectorPressStyle())
            .accessibilityHint(copy("near.map"))
            .accessibilityIdentifier("road.focus." + side.rawValue)
            if side == .start {
                Button { dismiss(); useLocation() } label: {
                    Label(copy("road.fromGPS"), systemImage: "location.fill")
                        .frame(minHeight: 44)
                }
            }
            Button(role: .destructive) {
                dismiss()
                onRemove(side)
            } label: {
                Label(copy("road.remove"), systemImage: "minus.circle").frame(minHeight: 44)
            }
            .accessibilityIdentifier("road.remove." + side.rawValue)
        } header: {
            Label {
                Text(verbatim: copy(side == .start ? "road.origin" : "map.destination"))
            } icon: {
                Image(systemName: side == .start ? "circle.circle.fill" : "mappin")
                    .foregroundStyle(side == .start ? blue : Color.primary)
            }
            .font(.subheadline.weight(.semibold)).textCase(nil)
        } footer: {
            if let gap, gap > 5 {
                Text(verbatim: copy("road.walk"))
            }
        }
        .listRowBackground(Color.spectorField)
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

/// The row numbers and offsets describe verified, contiguous stretches of a
/// route. A road name change alone is not a turn or a driving instruction.
private struct AtlasRoadRow: Identifiable, Sendable {
    let part: AtlasRoadSection
    let number: Int
    let start: Double
    var id: Int { part.id }

    static func read(_ plan: AtlasRoutePlan, catalog: AtlasCatalog, language: String) async throws -> [Self] {
        let sections = try await AtlasRoadLabels.sections(for: plan, catalog: catalog, language: language)
        try Task.checkCancellation()
        var result = [Self]()
        result.reserveCapacity(sections.count)
        var offset = 0.0
        for (i, section) in sections.enumerated() {
            if i.isMultiple(of: 256) { try Task.checkCancellation() }
            result.append(Self(part: section, number: i + 1, start: offset))
            offset += section.metres
        }
        return result
    }
}

@MainActor
struct AtlasRoadRows: View {
    let catalog: AtlasCatalog
    let plan: AtlasRoutePlan
    let language: String
    let revision: UUID
    let priority: AtlasRoutePriority
    var embedded = false
    let select: (AtlasRoadSection) -> Void

    private struct Request: Hashable {
        let revision: UUID
        let priority: AtlasRoutePriority
        let language: String
        let graph: String?
    }

    private var request: Request {
        Request(revision: revision, priority: priority, language: language, graph: plan.graph)
    }

    var body: some View {
        AtlasRoadReader(catalog: catalog, plan: plan, language: language, embedded: embedded, select: select)
            // Drop all rows and the pending task together. Their vertex ranges
            // are valid only for this version of the selected route.
            .id(request)
    }
}

@MainActor
private struct AtlasRoadReader: View {
    let catalog: AtlasCatalog
    let plan: AtlasRoutePlan
    let language: String
    let embedded: Bool
    let select: (AtlasRoadSection) -> Void
    @Environment(\.locale) private var locale
    @Environment(\.dynamicTypeSize) private var type
    @State private var rows: [AtlasRoadRow]?
    @State private var unavailable = false
    @State private var request = UUID()
    private func copy(_ key: String) -> String { SpectorCopy.text(key, locale: locale) }
    private var format: AtlasDriveFormat { AtlasDriveFormat(locale: locale) }

    private func row(_ value: AtlasRoadRow) -> some View {
        let section = value.part
        let number = value.number.formatted(.number.locale(locale))
        let name = section.name ?? copy("road.unnamed")
        let distance = format.distance(section.metres)
        let offset = copy("atlas.route.fromStart") + " · " + format.distance(value.start)
        let layout = type >= .xxLarge
            ? AnyLayout(VStackLayout(alignment: .leading, spacing: 4))
            : AnyLayout(HStackLayout(alignment: .firstTextBaseline, spacing: 8))
        return Button {
            // A road row can receive a pending tap as the report expires.
            if let deadline = plan.trafficExpires, deadline <= Date() { return }
            select(section)
        } label: {
            HStack(alignment: .top, spacing: 11) {
                Text(verbatim: number)
                    .font(.subheadline.weight(.semibold)).monospacedDigit()
                    .dynamicTypeSize(...DynamicTypeSize.xxxLarge)
                    .fixedSize()
                    .padding(.horizontal, 5).padding(.vertical, 3)
                    .frame(minWidth: 32, minHeight: 32)
                    .background(Color.spectorField, in: Capsule())
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 4) {
                    layout {
                        Text(verbatim: name).font(.body.weight(.semibold))
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .fixedSize(horizontal: false, vertical: true)
                        Text(verbatim: distance).font(.subheadline.weight(.medium))
                            .monospacedDigit().fixedSize(horizontal: type < .xxLarge, vertical: true)
                    }
                    Text(verbatim: offset).font(.footnote).monospacedDigit()
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .multilineTextAlignment(.leading)
            }
            .frame(maxWidth: .infinity, minHeight: 48, alignment: .leading)
            .padding(.vertical, 10)
            .contentShape(Rectangle())
        }
        .buttonStyle(SpectorPressStyle())
        .accessibilityLabel(Text(verbatim: [number, name, distance, offset].joined(separator: ", ")))
        .accessibilityHint(copy("near.map"))
        .accessibilityIdentifier((embedded ? "journey.part." : "road.part.") + String(value.number - 1))
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            if embedded {
                Text(verbatim: copy("road.list"))
                    .font(.title3.weight(.semibold))
                    .accessibilityAddTraits(.isHeader)
            }
            if let rows {
                Text(verbatim: copy("road.listHint")).foregroundStyle(.secondary).font(.footnote)
                    .fixedSize(horizontal: false, vertical: true)
                LazyVStack(spacing: 0) {
                    ForEach(rows) { item in
                        VStack(spacing: 0) {
                            if item.number > 1 { Divider().padding(.leading, 43) }
                            row(item)
                        }
                    }
                }
            } else if unavailable {
                VStack(alignment: .leading, spacing: 4) {
                    Label(copy("road.noNames"), systemImage: "road.lanes")
                        .font(.body.weight(.medium))
                    Button { unavailable = false; request = UUID() } label: {
                        Label(copy("common.retry"), systemImage: "arrow.clockwise")
                            .font(.subheadline.weight(.medium)).frame(minHeight: 44)
                    }
                    .buttonStyle(SpectorPressStyle())
                }
                .padding(.vertical, 8)
            } else {
                ProgressView()
                    .frame(maxWidth: .infinity, minHeight: 60)
                    .accessibilityLabel(copy("road.list"))
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .task(id: request) {
            guard rows == nil, !unavailable else { return }
            let current = request
            do {
                let result = try await AtlasRoadRow.read(plan, catalog: catalog, language: language)
                try Task.checkCancellation()
                guard current == request else { return }
                rows = result
            } catch {
                if !Task.isCancelled && current == request { unavailable = true }
            }
        }
    }
}
