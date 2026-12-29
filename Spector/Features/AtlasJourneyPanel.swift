import SwiftUI

/// Explicitly opt in to handing one pin back to the connected picker. Neither
/// the local route nor an atlas place identifier can become part of an order.
struct AtlasRidePick {
    let scope: AtlasPassengerScope
    let pickup: Bool
    let choose: (AtlasStop) -> Void
}

struct AtlasStopActions: View {
    let stop: AtlasStop
    let picker: AtlasRidePick?
    let choose: (AtlasJourney.Side) -> Void
    @Environment(\.locale) private var locale
    private func copy(_ key: String) -> String { SpectorCopy.text(key, locale: locale) }

    var body: some View {
        HStack(spacing: 10) {
            if let picker {
                let allowed = picker.scope.accepts(stop)
                let key = picker.pickup ? "journey.verifyStart" : "journey.verifyEnd"
                Button {
                    if allowed { picker.choose(stop) }
                } label: {
                    Text(verbatim: copy(allowed ? key : "journey.outside")).frame(maxWidth: .infinity)
                }
                .buttonStyle(.borderedProminent).disabled(!allowed)
                .accessibilityIdentifier("journey.verify")
            } else {
                Button { choose(.start) } label: {
                    Label(copy("journey.from"), systemImage: "circle.circle.fill")
                        .frame(maxWidth: .infinity)
                }.buttonStyle(.bordered).accessibilityIdentifier("journey.from")
                Button { choose(.end) } label: {
                    Label(copy("journey.to"), systemImage: "mappin")
                        .frame(maxWidth: .infinity)
                }.buttonStyle(.borderedProminent).accessibilityIdentifier("journey.to")
            }
        }.controlSize(.large).font(.subheadline.weight(.semibold))
            .padding(.horizontal, 16).padding(.vertical, 8)
    }
}

struct AtlasJourneyPanel: View {
    @State private var handoff: MapHandoff?
    let journey: AtlasJourney
    let withdrawn: Bool
    let blocked: Bool
    let overview: Bool
    let locating: Bool
    let locate: () -> Void
    let details: () -> Void
    let drive: () -> Void
    let taxi: ((AtlasTaxiIntent) -> Void)?
    let canSearch: Bool
    let search: () -> Void
    let nearby: () -> Void
    let favorites: () -> Void
    let prefer: (AtlasRoutePriority) -> Void
    let swap: () -> Void
    let clear: () -> Void
    let fit: () -> Void
    let retry: () -> Void
    @Environment(\.locale) private var locale
    private func copy(_ key: String) -> String { SpectorCopy.text(key, locale: locale) }

    private var format: AtlasDriveFormat { AtlasDriveFormat(locale: locale) }
    private func option(_ priority: AtlasRoutePriority) -> some View {
        let active = priority == journey.priority
        let title = copy(priority == .time ? "journey.time" : "journey.distance")
        let plan = journey.refreshingTimes ? nil : (active ? journey.route : journey.alternative)
        return Button { prefer(priority) } label: {
            VStack(spacing: 2) {
                Text(verbatim: title).font(.subheadline.weight(.semibold))
                if let plan {
                    Text(verbatim: format.summary(plan)).font(.caption.monospacedDigit())
                        .accessibilityIdentifier(active ? "journey.result" : "journey.alternative")
                } else if journey.refreshingTimes || journey.comparing || journey.pending {
                    ProgressView().controlSize(.mini)
                } else {
                    Label(copy("common.retry"), systemImage: "arrow.clockwise").font(.caption)
                }
            }
            .lineLimit(1).minimumScaleFactor(0.82)
            .frame(maxWidth: .infinity, minHeight: 48)
            .padding(.vertical, 2)
            .background(active ? Color(uiColor: .systemBackground) : .clear,
                        in: RoundedRectangle(cornerRadius: 12, style: .continuous))
            .contentShape(Rectangle())
        }
        .disabled(journey.refreshingTimes || (plan == nil && journey.comparing))
        .accessibilityLabel(title)
        .accessibilityValue(plan.map { format.summary($0) } ?? copy((journey.comparing || journey.refreshingTimes) ? "journey.calculating" : "common.retry"))
        .accessibilityAddTraits(active ? .isSelected : [])
        .accessibilityIdentifier("journey.priority." + priority.rawValue)
    }

    private func action(_ symbol: String, _ key: String, _ handler: @escaping () -> Void) -> some View {
        Button(action: handler) {
            Image(systemName: symbol).frame(width: 44, height: 44).contentShape(Rectangle())
        }.accessibilityLabel(copy(key)).accessibilityIdentifier(key)
    }

    private func endpoint(_ stop: AtlasStop?, start: Bool) -> some View {
        HStack(spacing: 8) {
            Image(systemName: start ? "circle.circle.fill" : "mappin")
                .foregroundStyle(start ? Color.accentColor : Color.primary).frame(width: 16)
            Text(verbatim: stop?.title ?? copy(start ? "journey.pickStart" : "journey.pickEnd"))
                .foregroundStyle(stop == nil ? Color.secondary : Color.primary)
                .lineLimit(1).frame(maxWidth: .infinity, alignment: .leading)
            if let number = stop?.doorNumber {
                Label(String(number), systemImage: "door.left.hand.open")
                    .font(.caption.bold()).monospacedDigit()
                    .accessibilityLabel(copy("journey.door") + " " + String(number))
            }
        }
    }

    @ViewBuilder private var travelActions: some View {
        if journey.route?.source == .localCar {
            Button(action: withdrawn ? details : drive) {
                Label(copy(withdrawn ? "traffic.conditions" : "guide.drive"), systemImage: withdrawn ? "info.circle" : "location.fill")
                    .fixedSize(horizontal: true, vertical: false)
                    .frame(maxWidth: .infinity, minHeight: 30)
            }
            .buttonStyle(.borderedProminent).disabled(journey.refreshingTimes).accessibilityIdentifier("drive.launch")
        }
        // A missing private-car graph does not decide the carrier's service area.
        if let taxi, let intent = AtlasTaxiIntent(journey) {
            Button { taxi(intent) } label: {
                Label(copy("taxi.request"), systemImage: "car.fill")
                    .fixedSize(horizontal: true, vertical: false)
                    .frame(maxWidth: .infinity, minHeight: 30)
            }
            .buttonStyle(.bordered).accessibilityIdentifier("taxi.start")
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            if journey.empty {
                HStack(spacing: 12) {
                    Button(action: search) {
                        Label(copy(overview ? "road.towns" : "journey.begin"), systemImage: "point.topleft.down.to.point.bottomright.curvepath")
                            .frame(maxWidth: .infinity, minHeight: 44)
                    }.accessibilityIdentifier("journey.begin")
                    if !overview {
                        Button(action: nearby) { Image(systemName: "scope").frame(width: 44, height: 44) }
                            .accessibilityLabel(copy("near.title")).accessibilityIdentifier("atlas.nearby")
                    }
                    Button(action: favorites) { Image(systemName: "star").frame(width: 44, height: 44) }
                        .accessibilityLabel(copy("favorites.title")).accessibilityIdentifier("atlas.favorites")
                }.disabled(!canSearch)
                if overview {
                    Text(verbatim: copy("journey.overview")).font(.caption).foregroundStyle(.secondary)
                }
            } else {
                HStack(spacing: 4) {
                    Button(action: search) {
                        VStack(spacing: 6) {
                            endpoint(journey.start, start: true)
                            endpoint(journey.end, start: false)
                        }.contentShape(Rectangle()).frame(minHeight: 48)
                    }.disabled(!canSearch).accessibilityIdentifier("journey.stops")
                    if journey.start != nil && journey.end != nil {
                        action("arrow.up.arrow.down", "journey.swap", swap)
                    }
                    action("xmark.circle.fill", "journey.clear", clear)
                }
                if journey.start == nil {
                    Button(action: locate) {
                        HStack {
                            if locating { ProgressView().controlSize(.small) }
                            Label(copy("road.fromGPS"), systemImage: "location.fill")
                        }.foregroundStyle(Color.accentColor).frame(maxWidth: .infinity, minHeight: 44)
                    }.disabled(locating).accessibilityIdentifier("road.fromGPS")
                }
                if let route = journey.route {
                    if route.source.bundled && !journey.sameRoads {
                        HStack(spacing: 4) {
                            option(.time)
                            option(.distance)
                        }
                        .padding(3)
                        .background(Color(uiColor: .secondarySystemFill), in: RoundedRectangle(cornerRadius: 15))
                        .accessibilityElement(children: .contain)
                        .sensoryFeedback(.selection, trigger: journey.priority)
                    }
                    HStack(spacing: 5) {
                        VStack(alignment: .leading, spacing: 2) {
                            if !journey.refreshingTimes && (journey.sameRoads || route.source == .testMotorcar) {
                                Text(verbatim: format.summary(route)).font(.headline.monospacedDigit())
                                    .accessibilityIdentifier("journey.result")
                            }
                            if journey.refreshingTimes {
                                Text(verbatim: copy("traffic.updating")).font(.caption).foregroundStyle(.secondary)
                            } else if let end = journey.end {
                                AtlasArrivalPreview(plan: route, regionID: end.regionID, withdrawn: withdrawn)
                            }
                            if route.startOffset > 5 || route.endOffset > 5 {
                                Text(verbatim: format.gaps(route)).font(.caption).foregroundStyle(.secondary)
                            }
                        }
                        Spacer(minLength: 0)
                        action("info.circle", "road.details", details)
                        action("viewfinder", "journey.fit", fit)
                    }
                } else if withdrawn {
                    Button { details() } label: {
                        Label(copy("traffic.withdrawn"), systemImage: "info.circle")
                            .font(.footnote).frame(minHeight: 44)
                    }
                } else if let problem = journey.problem {
                    HStack {
                        Text(verbatim: copy(blocked && problem == .noRoute ? "traffic.blocked" : "journey.error." + problem.rawValue)).font(.footnote)
                            .accessibilityIdentifier("journey.problem")
                        Spacer(minLength: 0)
                        action("info.circle", "road.details", details)
                        if problem == .unavailable || problem == .budget {
                            action("arrow.clockwise", "common.retry", retry)
                        }
                    }
                    if let a = journey.start, let b = journey.end, !a.point.represents(b.point) {
                        MapHandoffButton(target: .directions(a.point, b.point), pending: $handoff)
                            .buttonStyle(.bordered).controlSize(.regular)
                    }
                } else if journey.pending {
                    HStack {
                        ProgressView()
                        Text(verbatim: copy("journey.calculating")).font(.footnote)
                    }
                }
                if journey.route?.source == .localCar || (taxi != nil && AtlasTaxiIntent(journey) != nil) {
                    ViewThatFits(in: .horizontal) {
                        HStack(spacing: 8) { travelActions }
                        VStack(spacing: 6) { travelActions }
                    }
                    .font(.subheadline.weight(.semibold)).controlSize(.regular).buttonBorderShape(.capsule)
                }
            }
        }
        .font(.subheadline.weight(.medium)).buttonStyle(.plain)
        .dynamicTypeSize(...DynamicTypeSize.accessibility1)
        .padding(.horizontal, 16).padding(.vertical, 8)
        .background(.regularMaterial)
        .mapHandoff($handoff)
    }
}
