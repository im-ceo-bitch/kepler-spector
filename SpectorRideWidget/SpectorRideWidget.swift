import ActivityKit
import Foundation
import SwiftUI
import WidgetKit

@main
struct SpectorRideWidget: Widget {
    var body: some WidgetConfiguration {
        ActivityConfiguration(for: RideActivityAttributes.self) { context in
            let model = RideDisplay(context)
            LockScreenRide(model: model)
                .rideLanguage(model.language)
                .activityBackgroundTint(Color(white: 0.065))
                .activitySystemActionForegroundColor(.white)
                .widgetURL(context.attributes.rideURL)
        } dynamicIsland: { context in
            let model = RideDisplay(context)
            return DynamicIsland {
                DynamicIslandExpandedRegion(.leading) {
                    RideBrand(model: model).rideLanguage(model.language)
                }
                DynamicIslandExpandedRegion(.trailing) {
                    RideClass(model: model).rideLanguage(model.language)
                }
                DynamicIslandExpandedRegion(.bottom) {
                    RideStatus(model: model)
                        .padding(.horizontal, 5)
                        .padding(.top, 6)
                        .padding(.bottom, 5)
                        .rideLanguage(model.language)
                }
            } compactLeading: {
                CompactBrand(model: model).rideLanguage(model.language)
            } compactTrailing: {
                CompactState(model: model).rideLanguage(model.language)
            } minimal: {
                PhaseSymbol(model: model)
                    .frame(width: 22, height: 22)
                    .accessibilityLabel(model.spokenStatus)
                    .rideLanguage(model.language)
            }
            .widgetURL(context.attributes.rideURL)
            .keylineTint(model.tint.opacity(0.58))
        }
    }
}

/// A single, immutable interpretation of an ActivityKit render. The timeline
/// conveys milestones, never a fabricated distance or a position on the road.
private struct RideDisplay {
    enum Stage: String {
        case searching, assigned, arrived, inProgress, completed, cancelled, stale

        var symbol: String {
            switch self {
            case .searching: return "magnifyingglass"
            case .assigned: return "car.side.fill"
            case .arrived: return "mappin.circle.fill"
            case .inProgress: return "location.fill"
            case .completed: return "checkmark.circle.fill"
            case .cancelled: return "xmark.circle"
            case .stale: return "clock.badge.exclamationmark"
            }
        }

        var milestone: Int? {
            switch self {
            case .searching: return 1
            case .assigned: return 2
            case .arrived: return 3
            case .inProgress: return 4
            case .completed: return 5
            case .cancelled, .stale: return nil
            }
        }
    }

    let stage: Stage
    let language: String
    let isDemo: Bool
    let fare: String
    let dateRange: ClosedRange<Date>?

    init(_ context: ActivityViewContext<RideActivityAttributes>) {
        let state = context.state
        let phase = Stage(rawValue: state.phase) ?? .stale
        let terminal = phase == .completed || phase == .cancelled
        let timed = phase == .assigned || phase == .inProgress
        let now = Date()
        let overdue = timed && (state.eta.map { $0 <= now } ?? false)
        stage = !terminal && (context.isStale || state.statusUncertain == true || overdue) ? .stale : phase
        let code = ["en", "ru", "ar"].contains(state.language) ? state.language : "en"
        language = code
        isDemo = context.attributes.isDemo
        let classID = state.fare.lowercased()
        if ["standard", "comfort", "business", "xl", "electric", "premium"].contains(classID) {
            fare = SpectorCopy.text("home.category." + classID, language: code)
        } else {
            fare = state.fare
        }
        if timed, stage != .stale, let eta = state.eta, eta > now {
            dateRange = now...eta
        } else {
            dateRange = nil
        }
    }

    func copy(_ key: String) -> String { SpectorCopy.text(key, language: language) }

    var title: String {
        copy(stage == .stale ? "activity.stale" : "ride.phase.\(stage.rawValue)")
    }

    var spokenStatus: Text {
        Text(verbatim: isDemo ? copy("activity.demo") + ". " + title : title)
    }

    var tint: Color {
        switch stage {
        case .arrived, .completed: return Color(red: 0.64, green: 0.91, blue: 0.78)
        case .stale: return Color(red: 1, green: 0.82, blue: 0.49)
        default: return .white
        }
    }
}

private extension View {
    func rideLanguage(_ code: String) -> some View {
        environment(\.locale, Locale(identifier: code))
            .environment(\.layoutDirection, code == "ar" ? .rightToLeft : .leftToRight)
    }
}

private struct RideMark: View {
    var body: some View {
        Image("RideMark")
            .renderingMode(.original)
            .resizable()
            .scaledToFit()
            .frame(width: 19, height: 20)
            .flipsForRightToLeftLayoutDirection(false)
            .accessibilityLabel(Text(verbatim: "Spector"))
    }
}

private struct RideBrand: View {
    let model: RideDisplay

    var body: some View {
        HStack(spacing: 7) {
            RideMark()
            if model.isDemo {
                Text(verbatim: model.copy("activity.demo")).font(.subheadline.weight(.semibold))
                    .foregroundStyle(.white.opacity(0.8))
                    .lineLimit(1).minimumScaleFactor(0.8)
            }
        }
        .dynamicTypeSize(...DynamicTypeSize.xLarge)
    }
}

private struct RideClass: View {
    let model: RideDisplay

    var body: some View {
        Text(verbatim: model.fare)
            .font(.subheadline.weight(.semibold))
            .foregroundStyle(.white.opacity(0.82))
            .lineLimit(1).minimumScaleFactor(0.8)
            .dynamicTypeSize(...DynamicTypeSize.xLarge)
    }
}

private struct LockScreenRide: View {
    let model: RideDisplay

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                RideBrand(model: model)
                Spacer(minLength: 6)
                RideClass(model: model)
            }
            RideStatus(model: model)
        }
        .padding(14)
        .accessibilityElement(children: .combine)
        .accessibilityHint(Text(verbatim: model.copy("activity.open")))
    }
}

private struct PhaseSymbol: View {
    let model: RideDisplay
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        Image(systemName: model.stage.symbol)
            .font(.system(size: 16, weight: .semibold))
            .foregroundStyle(model.tint)
            .contentTransition(reduceMotion ? .identity : .opacity)
    }
}

private struct RideStatus: View {
    let model: RideDisplay
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        VStack(alignment: .leading, spacing: 9) {
            HStack(spacing: 8) {
                PhaseSymbol(model: model)
                    .frame(width: 22)
                    .accessibilityHidden(true)
                Text(verbatim: model.title)
                    .font(.headline.weight(.semibold))
                    .foregroundStyle(.white)
                    .lineLimit(2)
                    .minimumScaleFactor(0.82)
                    .contentTransition(reduceMotion ? .identity : .opacity)
                Spacer(minLength: 2)
                Image(systemName: "chevron.forward")
                    .font(.system(size: 12, weight: .bold))
                    .foregroundStyle(.white.opacity(0.72))
                    .accessibilityHidden(true)
            }
            if let range = model.dateRange {
                HStack(spacing: 5) {
                    Text(verbatim: model.copy(model.stage == .assigned ? "activity.pickup" : "activity.arrival"))
                    if !Calendar.current.isDateInToday(range.upperBound) {
                        Text(range.upperBound, format: .dateTime.day().month(.abbreviated))
                    }
                    Text(range.upperBound, style: .time).monospacedDigit()
                }
                .font(.subheadline.weight(.medium))
                .foregroundStyle(.white.opacity(0.82))
                .lineLimit(1).minimumScaleFactor(0.78)
                .accessibilityElement(children: .combine)
            }
            if model.dateRange == nil && (model.stage == .assigned || model.stage == .inProgress) {
                Text(verbatim: model.copy(model.stage == .assigned ? "active.etaPickupPending" : "active.etaTripPending"))
                    .font(.subheadline).foregroundStyle(.white.opacity(0.82))
                    .lineLimit(2).minimumScaleFactor(0.8)
            }
            if let milestone = model.stage.milestone {
                HStack(spacing: 4) {
                    ForEach(0..<5, id: \.self) { index in
                        Capsule()
                            .fill(index < milestone ? model.tint : Color.white.opacity(0.24))
                            .frame(height: 3)
                    }
                }
                .accessibilityHidden(true)
            }
        }
        .dynamicTypeSize(...DynamicTypeSize.xLarge)
        .animation(reduceMotion ? nil : .easeInOut(duration: 0.22), value: model.stage)
    }
}

private struct CompactBrand: View {
    let model: RideDisplay

    var body: some View {
        if model.isDemo {
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 4) {
                    RideMark()
                    Image(systemName: "flask.fill")
                        .font(.system(size: 11, weight: .medium))
                        .foregroundStyle(.white.opacity(0.8))
                        .accessibilityLabel(Text(verbatim: model.copy("activity.demo")))
                }
                .fixedSize()
                RideMark()
            }
        } else {
            RideMark()
        }
    }
}

private struct CompactState: View {
    let model: RideDisplay

    var body: some View {
        // WidgetKit archives the layout. Keep the timer's width fixed and
        // offer a symbol for narrower presentations and long ETAs.
        ViewThatFits(in: .horizontal) {
            if let range = model.dateRange, range.upperBound.timeIntervalSince(range.lowerBound) < 3600 {
                Text(timerInterval: range, countsDown: true, showsHours: false)
                    .font(.system(size: 15, weight: .semibold, design: .rounded))
                    .monospacedDigit()
                    .lineLimit(1)
                    .minimumScaleFactor(0.85)
                    .multilineTextAlignment(.center)
                    .frame(width: 46)
                    .foregroundStyle(.white)
                    .accessibilityLabel(Text(verbatim: model.copy(model.stage == .assigned ? "activity.pickup" : "activity.arrival")))
                    .accessibilityValue(Text(range.upperBound, style: .time))
            }
            PhaseSymbol(model: model)
                .frame(width: 22, height: 22)
                .accessibilityLabel(model.spokenStatus)
        }
    }
}

#if DEBUG
private enum RidePreview {
    static let attributes = RideActivityAttributes(rideID: UUID(), isDemo: true)
    static func state(_ phase: String, minutes: Int? = nil, language: String = "ru") -> RideActivityAttributes.ContentState {
        .init(phase: phase, fare: "Comfort",
              eta: minutes.map { Date().addingTimeInterval(TimeInterval($0 * 60)) },
              language: language)
    }
}

#Preview("Lock screen", as: .content, using: RidePreview.attributes) {
    SpectorRideWidget()
} contentStates: {
    RidePreview.state("searching")
    RidePreview.state("assigned", minutes: 4)
    RidePreview.state("arrived")
    RidePreview.state("inProgress", minutes: 17)
    RidePreview.state("completed")
    RidePreview.state("cancelled")
}

#Preview("Expanded · RTL", as: .dynamicIsland(.expanded), using: RidePreview.attributes) {
    SpectorRideWidget()
} contentStates: {
    RidePreview.state("assigned", minutes: 3, language: "ar")
    RidePreview.state("arrived", language: "ar")
    RidePreview.state("inProgress", language: "ar")
}

#Preview("Compact", as: .dynamicIsland(.compact), using: RidePreview.attributes) {
    SpectorRideWidget()
} contentStates: {
    RidePreview.state("searching", language: "en")
    RidePreview.state("assigned", minutes: 3, language: "en")
    RidePreview.state("arrived", language: "en")
}

#Preview("Minimal", as: .dynamicIsland(.minimal), using: RidePreview.attributes) {
    SpectorRideWidget()
} contentStates: {
    RidePreview.state("inProgress")
    RidePreview.state("cancelled")
}
#endif
