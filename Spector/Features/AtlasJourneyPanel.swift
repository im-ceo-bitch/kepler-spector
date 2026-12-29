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
    let journey: AtlasJourney
    let canSearch: Bool
    let search: () -> Void
    let prefer: (AtlasRoutePriority) -> Void
    let swap: () -> Void
    let clear: () -> Void
    let fit: () -> Void
    let retry: () -> Void
    @Environment(\.locale) private var locale
    private func copy(_ key: String) -> String { SpectorCopy.text(key, locale: locale) }

    private func distance(_ metres: Double) -> String {
        let km = metres >= 1000
        let value = (km ? metres / 1000 : metres).formatted(
            .number.precision(.fractionLength(km ? 1 : 0)).locale(locale))
        return value + " " + copy(km ? "booking.km" : "atlas.metres")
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
            if stop?.doorID != nil {
                Image(systemName: "door.left.hand.open").accessibilityLabel(copy("journey.door"))
            }
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            if journey.empty {
                Button(action: search) {
                    Label(copy("journey.begin"), systemImage: "point.topleft.down.to.point.bottomright.curvepath")
                        .frame(maxWidth: .infinity, minHeight: 44)
                }.disabled(!canSearch).accessibilityIdentifier("journey.begin")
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
                if journey.start != nil && journey.end != nil {
                    Picker(copy("journey.priority"), selection: Binding(get: { journey.priority }, set: prefer)) {
                        Text(verbatim: copy("journey.time")).tag(AtlasRoutePriority.time)
                        Text(verbatim: copy("journey.distance")).tag(AtlasRoutePriority.distance)
                    }.pickerStyle(.segmented).accessibilityIdentifier("journey.priority")
                }
                if let route = journey.route {
                    HStack(spacing: 4) {
                        VStack(alignment: .leading, spacing: 3) {
                            let minutes = max(1, (route.seconds / 60).rounded()).formatted(.number.locale(locale))
                            Text(verbatim: minutes + " " + copy("common.min") + " · " + distance(route.metres))
                                .font(.headline).monospacedDigit().accessibilityIdentifier("journey.result")
                            Text(verbatim: copy("journey.estimate")).font(.caption).foregroundStyle(.secondary)
                            if route.startOffset > 5 || route.endOffset > 5 {
                                Text(verbatim: copy("journey.gaps") + " " + distance(route.startOffset) + " / " + distance(route.endOffset))
                                    .font(.caption).foregroundStyle(.secondary)
                            }
                        }
                        Spacer(minLength: 0)
                        action("viewfinder", "journey.fit", fit)
                    }
                } else if let problem = journey.problem {
                    HStack {
                        Text(verbatim: copy("journey.error." + problem.rawValue)).font(.footnote)
                            .accessibilityIdentifier("journey.problem")
                        Spacer(minLength: 0)
                        if problem == .unavailable || problem == .budget {
                            action("arrow.clockwise", "common.retry", retry)
                        }
                    }
                } else if journey.pending {
                    HStack {
                        ProgressView()
                        Text(verbatim: copy("journey.calculating")).font(.footnote)
                    }
                }
            }
        }
        .font(.subheadline.weight(.medium)).buttonStyle(.plain)
        .padding(.horizontal, 16).padding(.vertical, 8)
        .background(.regularMaterial)
    }
}
