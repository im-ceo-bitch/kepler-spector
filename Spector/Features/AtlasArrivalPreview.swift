import SwiftUI

/// Departure is "now" before guidance. ETA uses the same destination clock
/// as navigation and never counts picking up a taxi or walking to the car.
struct AtlasArrivalPreview: View {
    let plan: AtlasRoutePlan
    let regionID: String
    let withdrawn: Bool
    @Environment(\.locale) private var locale
    private func copy(_ key: String) -> String { SpectorCopy.text(key, locale: locale) }

    private func source() -> String {
        if withdrawn { return copy("traffic.withdrawn") }
        if plan.source == .testMotorcar { return copy("road.testLabel") }
        if plan.trafficApplied { return copy("traffic.test") }
        return copy(plan.trafficClosures ? "traffic.avoiding" : "traffic.base")
    }

    var body: some View {
        if let clock = AtlasArrivalClock(regionID: regionID) {
            TimelineView(.periodic(from: .now, by: 15)) { context in
                let now = context.date
                let arrival = now.addingTimeInterval(plan.seconds)
                let label = clock.label(arrival, from: now, locale: locale)
                VStack(alignment: .leading, spacing: 2) {
                    if let expiry = plan.trafficExpires, now >= expiry {
                        Text(verbatim: copy("traffic.updating"))
                    } else {
                        Text(verbatim: copy("traffic.arrival") + " " + clock.time(arrival, locale: locale))
                            .font(.subheadline.weight(.semibold)).monospacedDigit()
                        Text(verbatim: [label, source()].compactMap { $0 }.joined(separator: " · "))
                            .font(.caption).foregroundStyle(.secondary)
                    }
                }
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityElement(children: .combine)
                .accessibilityIdentifier("journey.arrival")
            }
        }
    }
}

#if DEBUG
@MainActor
struct AtlasTrafficDetails: View {
    let store: AtlasTrafficStore
    let planner: AtlasRouting
    let region: AtlasCatalog.Region
    let plan: AtlasRoutePlan?
    let client: AtlasTrafficPreview
    @Environment(\.locale) private var locale
    private func copy(_ key: String) -> String { SpectorCopy.text(key, locale: locale) }

    var body: some View {
        Section {
            if store.regionID == region.id {
                if let report = store.snapshot, let clock = AtlasArrivalClock(regionID: region.id) {
                    LabeledContent(copy("traffic.since"), value: clock.time(report.asOf, locale: locale))
                    if let plan, plan.trafficApplied, plan.trafficExpires == report.expiresAt {
                        observationRows(plan)
                    } else if report.closures.isEmpty {
                        Text(verbatim: copy("traffic.empty")).foregroundStyle(.secondary)
                    }
                    if !report.closures.isEmpty {
                        Label(copy("traffic.closures"), systemImage: "minus.circle.fill")
                            .foregroundStyle(.red)
                    }
                    if store.unavailable { Text(verbatim: copy("traffic.retry")) }
                } else if store.unavailable {
                    Text(verbatim: copy(store.withdrawn ? "traffic.withdrawn" : "traffic.failed"))
                        .foregroundStyle(.secondary)
                } else {
                    HStack { ProgressView(); Text(verbatim: copy("traffic.loading")) }
                }
                Button(copy("traffic.stop")) { store.stop() }.accessibilityIdentifier("road.reports.stop")
            } else {
                Text(verbatim: copy("traffic.privacy") + " " + client.host)
                    .font(.footnote).foregroundStyle(.secondary)
                Button(copy("traffic.start")) { store.start(region, planner: planner, client: client) }
                    .accessibilityIdentifier("road.reports.start")
            }
        } header: { Text(verbatim: copy("traffic.conditions")) }
    }

    @ViewBuilder private func observationRows(_ route: AtlasRoutePlan) -> some View {
        let format = AtlasDriveFormat(locale: locale)
        LabeledContent(copy("traffic.covered"), value: format.distance(route.observedMetres))
        if route.additionalSeconds > 0 {
            LabeledContent(copy("traffic.delay"), value: route.additionalSeconds < 60
                ? copy("guide.underMinute") : format.duration(route.additionalSeconds))
        }
        ForEach([SpectorTrafficOverlay.Kind.flowing, .slow, .heavy], id: \.rawValue) { kind in
            let length = route.segments.reduce(0.0) { $0 + ($1.observation?.kind == kind ? $1.metres : 0) }
            if length > 0 {
                LabeledContent {
                    Text(verbatim: format.distance(length)).monospacedDigit()
                } label: {
                    Label {
                        Text(verbatim: copy(kind.label))
                    } icon: {
                        Image(systemName: kind == .heavy ? "exclamationmark.circle.fill" : "circle.fill")
                            .foregroundStyle(kind == .heavy ? Color.red : (kind == .slow ? Color.orange : Color.teal))
                    }
                }
            }
        }
    }
}
#endif
