import SwiftUI
import UIKit

/// The native enclosing sheet and map remain mounted over all lifecycle
/// states. Status, route, vehicle and payment share the booking design system.
@MainActor
struct ActiveRidePanel: View {
    @ObservedObject var store: TripStore
    let compact: Bool
    let expand: () -> Void
    let liveFailed: Bool
    let onRetryLive: () -> Void
    let onSafety: () -> Void
    @EnvironmentObject private var preferences: AppPreferences
    @Environment(\.dynamicTypeSize) private var type
    @Environment(\.accessibilityReduceMotion) private var reduced
    @State private var cancelIntent: RideCancellationIntent?
    @State private var driveLaunch: SpectorDriveLaunch?

    private var scrollAll: Bool { type >= .xxLarge }
    var body: some View {
        if let ride = store.ride {
            VStack(spacing: 0) {
                if compact && !scrollAll {
                    compactBody(ride)
                } else {
                    if !scrollAll {
                        header(ride, condensed: false)
                            .padding(.horizontal, SpectorDesign.Space.page).padding(.top, 14).padding(.bottom, 10)
                    }
                    PanelScrollContent {
                        VStack(alignment: .leading, spacing: SpectorDesign.Space.md) {
                            if scrollAll { header(ride, condensed: false).padding(.top, 14) }
                            if ride.phase == .completed && store.isDemo { rating(ride) }
                            if !ride.phase.isTerminal {
                                vehicle(ride)
                                actions(ride)
                                if SpectorDriveLaunch.permitted(ride.phase) { driveButton(ride) }
                                if liveFailed {
                                    retryCard("active.noLive", action: onRetryLive)
                                }
                            }
                            route(ride)
                            receipt(ride)
                            if ride.phase.isTerminal { LocalDataNotice(store: store) }
                            if ride.phase.canCancel { cancellationControl(ride) }
                            if scrollAll { footer(ride) }
                        }
                        .padding(.horizontal, SpectorDesign.Space.page).padding(.bottom, 14)
                    }
                    if !scrollAll {
                        footer(ride).padding(.horizontal, SpectorDesign.Space.page).padding(.vertical, 9)
                    }
                }
            }
            .background(Color.spectorSurface)
            .sheet(item: $cancelIntent) { intent in
                RideCancellationSheet(store: store, intent: intent)
            }
            .fullScreenCover(item: $driveLaunch) { launch in
                SpectorDriveView(store: store, launch: launch, close: { driveLaunch = nil })
                    .environmentObject(preferences)
            }
            .onChange(of: store.ride?.phase) { _, phase in
                if let phase, SpectorDriveLaunch.permitted(phase) { return }
                driveLaunch = nil
            }
        }
    }

    private func compactBody(_ ride: Ride) -> some View {
        VStack(spacing: 7) {
            header(ride, condensed: true)
            Spacer(minLength: 0)
            HStack(spacing: 8) {
                Button(action: expand) {
                    TripCapsuleLabel(title: "active.openDetails", symbol: "chevron.up")
                }
                .accessibilityIdentifier("active.expand")
                if SpectorDriveLaunch.permitted(ride.phase) {
                    driveButton(ride)
                }
            }
            .buttonStyle(SpectorPressStyle())
        }
        .padding(.horizontal, SpectorDesign.Space.page)
        .padding(.top, 12).padding(.bottom, 8)
    }

    private func driveButton(_ ride: Ride) -> some View {
        Button {
            let launch = SpectorDriveLaunch(id: ride.id)
            guard driveLaunch == nil, cancelIntent == nil, !store.actionBusy,
                  launch.permits(rideID: store.ride?.id, phase: store.ride?.phase,
                                 expired: store.hasExpiredPairing,
                                 changing: store.connectionChangePending) else { return }
            driveLaunch = launch
        } label: {
            TripCapsuleLabel(title: "drive.play", symbol: "gamecontroller")
        }
        .buttonStyle(SpectorPressStyle())
        .disabled(store.actionBusy || store.hasExpiredPairing || store.connectionChangePending)
        .accessibilityIdentifier("active.drive")
    }

    private func header(_ ride: Ride, condensed: Bool) -> some View {
        TimelineView(.periodic(from: .now, by: 15)) { context in
            let freshness = store.statusFreshness(at: context.date)
            VStack(alignment: .leading, spacing: condensed ? 6 : 9) {
                HStack(alignment: .center, spacing: 12) {
                    ZStack {
                        Circle().fill(ride.phase == .cancelled ? Color(uiColor: .systemRed).opacity(0.10) : Color.spectorField)
                            .frame(width: condensed ? 40 : 50, height: condensed ? 40 : 50)
                        if ride.phase == .searching && freshness != .stale {
                            ProgressView().tint(Color.primary)
                        } else {
                            Image(systemName: ride.phase.presentationSymbol)
                                .font(.system(size: condensed ? 18 : 21, weight: .semibold))
                                .foregroundStyle(ride.phase == .cancelled ? Color(uiColor: .systemRed) :
                                    (ride.phase == .completed || ride.phase == .arrived ? Color.spectorGreen : Color.primary))
                        }
                    }
                    .accessibilityHidden(true)
                    VStack(alignment: .leading, spacing: 3) {
                        Text(verbatim: preferences.localized(ride.phase.titleKey))
                            .font(condensed ? .headline.weight(.bold) : .title2.weight(.bold))
                            .fixedSize(horizontal: false, vertical: true)
                            .accessibilityAddTraits(.isHeader)
                            .accessibilityIdentifier("booking.activeStatus")
                            .contentTransition(reduced ? .identity : .opacity)
                        if !condensed && (freshness != .stale || ride.phase.isTerminal) {
                            Text(verbatim: preferences.localized(ride.phase.presentationDetailKey))
                                .font(.footnote).foregroundStyle(.secondary)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                    }
                    Spacer(minLength: 0)
                }
                if freshness == .stale && !ride.phase.isTerminal {
                    TripInlineNotice(title: store.networkAvailable ?
                                        (store.statusFailed ? "active.noStatus" : "active.staleStatus") : "sync.offlineRide",
                                     symbol: store.networkAvailable ? "exclamationmark.circle" : "wifi.slash")
                } else if !ride.phase.isTerminal {
                    Milestones(step: ride.phase.step)
                    if !condensed {
                        if let eta = store.eta { RideEstimate(eta: eta, pickup: ride.phase == .assigned) }
                        else if ride.phase == .arrived {
                            Label(ride.request.draft.pickup.name, systemImage: "mappin.circle.fill")
                                .font(.subheadline.weight(.medium))
                                .lineLimit(type.isAccessibilitySize ? nil : 1)
                        } else if ride.phase == .assigned || ride.phase == .inProgress {
                            TripInlineNotice(title: "active.etaExpired", symbol: "clock")
                        }
                    }
                }
                if !condensed && store.isConnected, let confirmed = store.confirmedAt {
                    HStack(spacing: 4) {
                        Text(verbatim: preferences.localized("active.lastConfirmed"))
                        Text(confirmed, style: .time).monospacedDigit()
                    }
                    .font(.caption2).foregroundStyle(.secondary)
                    .accessibilityElement(children: .combine)
                }
                DemoNotice(connected: store.isConnected)
            }
            .animation(SpectorMotion.panel(reduceMotion: reduced), value: ride.phase)
        }
    }

    private func vehicle(_ ride: Ride) -> some View {
        TripCard {
            VStack(alignment: .leading, spacing: 10) {
                let layout = type.isAccessibilitySize
                    ? AnyLayout(VStackLayout(alignment: .leading, spacing: 10))
                    : AnyLayout(HStackLayout(alignment: .center, spacing: 12))
                layout {
                    VehicleArtwork(fare: ride.request.quote.fare)
                        .frame(width: type.isAccessibilitySize ? nil : 120)
                    VStack(alignment: .leading, spacing: 5) {
                        if let driver = ride.assignment {
                            Text(verbatim: driver.plate)
                                .font(.title3.weight(.bold).monospacedDigit())
                                .environment(\.layoutDirection, .leftToRight)
                                .textSelection(.enabled)
                            Text(verbatim: driver.vehicle).font(.subheadline.weight(.semibold))
                            Label(driver.driverName, systemImage: "person.fill")
                                .font(.subheadline).foregroundStyle(.secondary)
                        } else {
                            Text(verbatim: preferences.localized(ride.request.quote.fare.titleKey))
                                .font(.headline)
                            Text(verbatim: preferences.localized(ride.phase == .searching ? "active.assignmentPending" : "active.vehicleDetailsUnavailable"))
                                .font(.footnote).foregroundStyle(.secondary)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
                if store.isConnected, ride.phase != .searching {
                    if let sample = store.visibleVehicle() {
                        if ride.phase == .assigned, store.activeLeg?.leg == "pickup", !store.visibleRoute.isEmpty {
                            Label(preferences.localized("active.approachRoute"), systemImage: "point.topleft.down.to.point.bottomright.curvepath")
                                .font(.subheadline.weight(.medium))
                                .accessibilityIdentifier("active.approachRoute")
                        }
                        HStack(spacing: 6) {
                            Image(systemName: "location.fill").accessibilityHidden(true)
                            Text(verbatim: preferences.localized("active.positionTime"))
                            Text(sample.recordedAt, format: .dateTime.hour().minute().second()).monospacedDigit()
                        }
                        .font(.caption).foregroundStyle(.secondary)
                        .accessibilityElement(children: .combine)
                        .accessibilityIdentifier("active.positionTime")
                    } else {
                        TripInlineNotice(title: "active.positionUnavailable", symbol: "location.slash")
                            .accessibilityIdentifier("active.positionUnavailable")
                    }
                }
                TripInlineNotice(title: "booking.vehicleIllustration", symbol: "car.side")
            }
        }
        .animation(SpectorMotion.reveal(reduceMotion: reduced), value: ride.assignment)
    }

    private func actions(_ ride: Ride) -> some View {
        VStack(spacing: 8) {
            let layout = type.isAccessibilitySize
                ? AnyLayout(VStackLayout(spacing: 8)) : AnyLayout(HStackLayout(spacing: 8))
            layout {
                Button(action: onSafety) { TripCapsuleLabel(title: "safety.title", symbol: "shield.checkered") }
                    .accessibilityIdentifier("active.safety")
                ShareLink(item: ride.shareSummary(demo: store.isSandbox, preferences: preferences)) {
                    TripCapsuleLabel(title: "active.share", symbol: "square.and.arrow.up")
                }.accessibilityIdentifier("active.share")
            }
            .buttonStyle(SpectorPressStyle())
            TimelineView(.periodic(from: .now, by: 15)) { context in
                if store.networkAvailable && store.statusFreshness(at: context.date) == .stale {
                    Button {
                        Task { await store.refreshStatus() }
                    } label: {
                        TripCapsuleLabel(title: "active.checkStatus", symbol: "arrow.clockwise")
                    }
                    .buttonStyle(SpectorPressStyle())
                    .disabled(store.actionBusy)
                    .accessibilityIdentifier("active.refreshStatus")
                }
            }
        }
    }

    private func retryCard(_ title: String, action: @escaping () -> Void) -> some View {
        TripCard(radius: SpectorDesign.Radius.compact) {
            VStack(alignment: .leading, spacing: 8) {
                TripInlineNotice(title: title, symbol: "exclamationmark.circle")
                Button(action: action) { TripCapsuleLabel(title: "common.retry", symbol: "arrow.clockwise") }
                    .buttonStyle(SpectorPressStyle())
            }
        }
    }

    private func route(_ ride: Ride) -> some View {
        VStack(alignment: .leading, spacing: SpectorDesign.Space.xs) {
            TripSectionTitle(title: "booking.routeTitle")
            TripCard(inset: 12) { TripReadOnlyRoute(draft: ride.request.draft) }
        }
    }

    private func receipt(_ ride: Ride) -> some View {
        let request = ride.request
        return VStack(alignment: .leading, spacing: SpectorDesign.Space.xs) {
            TripSectionTitle(title: "active.orderDetails")
            TripCard {
                VStack(alignment: .leading, spacing: 10) {
                    TripAmountRow(title: "settings.quotedPrice", amount: request.quote.total)
                    Divider()
                    Label(preferences.localized(request.payment.titleKey), systemImage: request.payment.symbol)
                        .font(.subheadline.weight(.medium))
                    if store.isConnected { TripInlineNotice(title: "backend.cashOnly") }
                    ForEach(RidePreference.allCases.filter { request.preferences.contains($0) }) { item in
                        Label(preferences.localized(item.titleKey), systemImage: item.symbol).font(.subheadline)
                    }
                    HStack(spacing: 6) {
                        Text(verbatim: preferences.localized("active.reference")).foregroundStyle(.secondary)
                        Spacer(minLength: 4)
                        Text(verbatim: ride.displayID).monospacedDigit().textSelection(.enabled)
                    }
                    .font(.caption)
                    .accessibilityElement(children: .combine)
                }
            }
        }
    }

    private func cancellationControl(_ ride: Ride) -> some View {
        TimelineView(.periodic(from: .now, by: 15)) { context in
            let intent = RideCancellationIntent(ride)
            VStack(spacing: 7) {
                if let issue = store.cancellationIssueKey {
                    TripInlineNotice(title: issue, symbol: "exclamationmark.circle", warning: true)
                        .accessibilityIdentifier("active.cancelIssue")
                }
                SpectorDestructiveButton(title: "ride.cancel", enabled: store.canCancel(intent, at: context.date)) {
                    guard store.canCancel(intent) else { return }
                    cancelIntent = intent
                }
                .accessibilityIdentifier("active.cancel")
            }
        }
    }

    private func rating(_ ride: Ride) -> some View {
        TripCard {
            VStack(alignment: .leading, spacing: 9) {
                Text(verbatim: preferences.localized(ride.rating == nil ? "active.rate" : "active.rated")).font(.headline)
                HStack(spacing: 2) {
                    ForEach(1...5, id: \.self) { value in
                        Button {
                            guard ride.rating != value, !store.actionBusy else { return }
                            Task { await store.rate(value) }
                        } label: {
                            Image(systemName: value <= (ride.rating ?? 0) ? "star.fill" : "star")
                                .font(.system(size: 25, weight: .medium))
                                .frame(maxWidth: .infinity, minHeight: 48).contentShape(Rectangle())
                        }
                        .buttonStyle(SpectorPressStyle())
                        .disabled(store.actionBusy)
                        .accessibilityLabel(Text(verbatim: "\(value) / 5"))
                        .accessibilityAddTraits(ride.rating == value ? .isSelected : [])
                        .accessibilityIdentifier("active.rate.\(value)")
                    }
                }
                .animation(SpectorMotion.selection(reduceMotion: reduced), value: ride.rating)
                .onChange(of: ride.rating) { _, new in if new != nil { selectionHaptic() } }
            }
        }
    }

    @ViewBuilder private func footer(_ ride: Ride) -> some View {
        if ride.phase.isTerminal {
            SpectorPrimaryButton(title: "ride.new", busy: store.actionBusy) { store.closeTrip() }
                .accessibilityIdentifier("active.new")
        } else if store.canSimulateDriver {
            SpectorPrimaryButton(title: "backend.simulateDriver", busy: store.actionBusy) {
                Task { await store.simulateDriverStep() }
            }
        } else if store.isDemo, let next = ride.phase.demoNext {
            SpectorPrimaryButton(title: "active.next.\(next.rawValue)", busy: store.actionBusy) {
                Task { await store.advanceDemo(from: ride.phase) }
            }
            .accessibilityIdentifier("active.advance")
        }
    }
}

/// Explicit, branded confirmation. The intent belongs to one server order;
/// a refresh after a lost reply is not a second cancellation request.
@MainActor
private struct RideCancellationSheet: View {
    @ObservedObject var store: TripStore
    let intent: RideCancellationIntent
    @Environment(\.dismiss) private var dismiss
    @Environment(\.locale) private var locale
    @Environment(\.dynamicTypeSize) private var type
    @State private var submitting = false
    @State private var checkingStatus = false
    private var busy: Bool { submitting || checkingStatus || store.actionBusy }

    var body: some View {
        TimelineView(.periodic(from: .now, by: 15)) { context in
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    HStack {
                        Image(systemName: "xmark").font(.title2.weight(.semibold))
                            .foregroundStyle(Color(uiColor: .systemRed))
                            .frame(width: 50, height: 50)
                            .background(Color(uiColor: .systemRed).opacity(0.10), in: Circle())
                            .accessibilityHidden(true)
                        Spacer()
                    }
                    Text(verbatim: SpectorCopy.text("active.cancelQuestion", locale: locale))
                        .font(.title2.bold()).accessibilityAddTraits(.isHeader)
                    Text(verbatim: SpectorCopy.text("active.cancelExplanation", locale: locale))
                        .font(.subheadline).foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                    if let issue = store.cancellationIssueKey {
                        TripInlineNotice(title: issue, symbol: "exclamationmark.circle", warning: true)
                    } else if store.ride?.phase.canCancel != true || store.ride?.id != intent.id {
                        TripInlineNotice(title: "active.cancelUnavailable", symbol: "info.circle")
                    } else if store.ride?.serverRevision != intent.revision {
                        TripInlineNotice(title: "sync.changed", symbol: "arrow.triangle.2.circlepath")
                    } else if store.statusFreshness(at: context.date) == .stale {
                        TripInlineNotice(title: store.networkAvailable ? "active.staleStatus" : "sync.offlineRide",
                                         symbol: store.networkAvailable ? "clock" : "wifi.slash")
                    }
                    if store.statusFreshness(at: context.date) == .stale && store.ride?.id == intent.id {
                        SpectorPrimaryButton(title: "active.checkStatus", busy: busy, enabled: store.networkAvailable) {
                            guard !busy else { return }
                            checkingStatus = true
                            Task {
                                defer { checkingStatus = false }
                                await store.refreshStatus()
                            }
                        }
                        .accessibilityIdentifier("active.confirmRefresh")
                    } else {
                        SpectorDestructiveButton(title: "ride.cancel", enabled: store.canCancel(intent, at: context.date),
                                                 busy: submitting) { confirm() }
                            .accessibilityIdentifier("active.confirmCancel")
                    }
                    Button { dismiss() } label: {
                        TripCapsuleLabel(title: "active.keepRide", symbol: "arrow.uturn.backward")
                    }
                    .buttonStyle(SpectorPressStyle())
                    .disabled(busy)
                    .accessibilityIdentifier("active.keepRide")
                }
                .padding(SpectorDesign.Space.lg)
            }
            .scrollBounceBehavior(.basedOnSize)
        }
        .background(Color.spectorSurface)
        .presentationDetents(type >= .xxLarge ? [.large] : [.height(380), .large])
        .presentationDragIndicator(.visible)
        .presentationCornerRadius(SpectorDesign.Radius.sheet)
        .presentationBackground(Color.spectorSurface)
        .interactiveDismissDisabled(busy)
        .onChange(of: store.ride?.phase) { _, phase in
            if phase?.isTerminal == true { dismiss() }
        }
        .onChange(of: store.ride?.id) { _, id in
            if id != intent.id { dismiss() }
        }
    }

    private func confirm() {
        guard !busy, store.canCancel(intent) else { return }
        submitting = true
        Task {
            defer { submitting = false }
            if await store.cancel(intent) == .cancelled { dismiss() }
        }
    }
}

private struct Milestones: View {
    let step: Int
    @Environment(\.accessibilityReduceMotion) private var reduced
    var body: some View {
        HStack(spacing: 5) {
            ForEach(1...5, id: \.self) { index in
                Capsule().fill(index <= step ? Color.primary : Color.spectorLine)
                    .frame(maxWidth: .infinity).frame(height: 4)
            }
        }
        .animation(SpectorMotion.selection(reduceMotion: reduced), value: step)
        .accessibilityHidden(true)
    }
}

/// System timer text updates without publishing a tick to the map or store.
/// A single wake-up retires the estimate. It never changes the trip phase.
private struct RideEstimate: View {
    let eta: Date
    let pickup: Bool
    @Environment(\.scenePhase) private var scene
    @Environment(\.locale) private var locale
    @State private var expired: Date?
    @Environment(\.dynamicTypeSize) private var type
    var body: some View {
        let now = Date()
        Group {
            if eta > now && expired != eta {
                HStack(spacing: 6) {
                    Text(verbatim: SpectorCopy.text(pickup ? "activity.pickup" : "activity.arrival", locale: locale))
                    Text(eta, style: .time).fixedSize()
                    if !type.isAccessibilitySize {
                        Spacer(minLength: 4)
                        Text(timerInterval: now...eta, countsDown: true)
                            .multilineTextAlignment(.trailing)
                            .frame(maxWidth: 88)
                    }
                }.monospacedDigit()
            } else {
                Text(verbatim: SpectorCopy.text("active.etaExpired", locale: locale)).foregroundStyle(.secondary)
            }
        }
        .font(.subheadline.weight(.medium))
        .task(id: scene == .active ? eta : nil) {
            guard scene == .active else { return }
            do {
                try await Task.sleep(for: .seconds(max(0, eta.timeIntervalSinceNow)))
                try Task.checkCancellation()
                expired = eta
            } catch { }
        }
    }
}

private extension Ride {
    /// Deliberately shares a static reference only. No phone number, passenger
    /// address, coordinates or misleading public tracking URL in the message.
    @MainActor func shareSummary(demo: Bool, preferences: AppPreferences) -> String {
        var lines = [demo ? "SPECTOR · " + preferences.localized("activity.demo") : "SPECTOR",
                     displayID + " · " + preferences.localized(request.quote.fare.titleKey), preferences.localized(phase.titleKey)]
        if let assignment { lines.append(assignment.vehicle + " · " + assignment.plate) }
        return lines.joined(separator: "\n")
    }
}

@MainActor
struct SafetyView: View {
    @ObservedObject var store: TripStore
    @EnvironmentObject private var preferences: AppPreferences
    @Environment(\.dismiss) private var dismiss
    var body: some View {
        NavigationStack {
            List {
                if let ride = store.ride {
                    Section {
                        if let assignment = ride.assignment {
                            Text(verbatim: assignment.plate).font(.title2.bold().monospacedDigit()).textSelection(.enabled)
                            Label(assignment.vehicle, systemImage: "car.side")
                            Label(assignment.driverName, systemImage: "person")
                        }
                        ShareLink(item: ride.shareSummary(demo: store.isSandbox, preferences: preferences)) {
                            Label(preferences.localized("active.share"), systemImage: "square.and.arrow.up")
                        }
                    } footer: { Text(verbatim: preferences.localized("active.shareNote")) }
                }
                Section {
                    Label(preferences.localized("safety.checkCar"), systemImage: "checkmark.shield")
                    Label(preferences.localized("safety.emergency"), systemImage: "exclamationmark.shield")
                } footer: { if store.isSandbox { Text(verbatim: preferences.localized("safety.disclaimer")) } }
            }
            .navigationTitle(preferences.localized("safety.title")).navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button(preferences.localized("common.done")) { dismiss() }.accessibilityIdentifier("active.safetyDone")
                }
            }
        }
    }
}
