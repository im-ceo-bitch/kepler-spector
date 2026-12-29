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
    var collapse: () -> Void = {}
    @Environment(\.locale) private var locale
    @EnvironmentObject private var preferences: AppPreferences
    @Environment(\.dynamicTypeSize) private var type
    @Environment(\.accessibilityReduceMotion) private var reduced
    @State private var cancelIntent: RideCancellationIntent?
    @State private var driveLaunch: SpectorDriveLaunch?

    private var scrollAll: Bool { type >= .xxLarge }
    var body: some View {
        if let ride = store.ride {
            RideStatusClock(confirmedAt: store.confirmedAt) { now in
                let freshness = store.statusFreshness(at: now)
                let cue = RideStopCue(ride, freshness: freshness, release: store.connection?.release)
                VStack(spacing: 0) {
                    if compact && !scrollAll {
                        compactBody(ride, cue: cue, freshness: freshness, now: now)
                    } else {
                        if !scrollAll {
                            header(ride, condensed: false, cue: cue, freshness: freshness, now: now)
                                .padding(.horizontal, SpectorDesign.Space.page).padding(.top, 14).padding(.bottom, 10)
                        }
                        PanelScrollContent {
                            VStack(alignment: .leading, spacing: SpectorDesign.Space.md) {
                                if scrollAll {
                                    if compact { expandButton.padding(.top, 14) }
                                    header(ride, condensed: false, cue: cue, freshness: freshness, now: now).padding(.top, 14)
                                }
                                details(ride, cue: cue, freshness: freshness, now: now)
                                if scrollAll { footer(ride) }
                            }
                            .padding(.horizontal, SpectorDesign.Space.page).padding(.bottom, 14)
                        }
                        .id(ride.phase)
                        if !scrollAll {
                            footer(ride).padding(.horizontal, SpectorDesign.Space.page).padding(.vertical, 9)
                        }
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

    @ViewBuilder private func details(_ ride: Ride, cue: RideStopCue?, freshness: RideStatusFreshness, now: Date) -> some View {
        if let basis = store.passengerArrival?.basisKey {
            Text(verbatim: preferences.localized(basis))
                .font(.footnote).foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityIdentifier("active.etaBasis")
        }
        if ride.phase.isTerminal {
            if ride.phase == .completed && store.isDemo { rating(ride) }
            receipt(ride)
            route(ride)
            LocalDataNotice(store: store)
        } else {
            if let cue { stopCard(cue, ride: ride) }
            if freshness != .stale && ride.phase != .searching { vehicle(ride, now: now) }
            actions(ride, freshness: freshness)
            if ride.phase.canCancel { cancellationControl(ride, now: now) }
            if SpectorDriveLaunch.permitted(ride.phase) { driveButton(ride) }
            if liveFailed { retryCard("active.noLive", action: onRetryLive) }
            route(ride, showDirections: cue?.sideKey != nil)
            receipt(ride)
        }
    }

    private var expandButton: some View {
        Button(action: expand) {
            TripCapsuleLabel(title: "active.openDetails", symbol: "chevron.up")
        }
        .buttonStyle(SpectorPressStyle())
        .accessibilityIdentifier("active.expand")
    }

    private func compactBody(_ ride: Ride, cue: RideStopCue?, freshness: RideStatusFreshness, now: Date) -> some View {
        VStack(spacing: 7) {
            header(ride, condensed: true, cue: cue, freshness: freshness, now: now)
            Spacer(minLength: 0)
            HStack(spacing: 8) {
                expandButton
                if SpectorDriveLaunch.permitted(ride.phase) {
                    driveButton(ride)
                }
            }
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

    private func header(_ ride: Ride, condensed: Bool, cue: RideStopCue?, freshness: RideStatusFreshness,
                        now: Date) -> some View {
        let stale = freshness == .stale && !ride.phase.isTerminal
        return VStack(alignment: .leading, spacing: condensed ? 5 : 9) {
            HStack(alignment: .center, spacing: 12) {
                ZStack {
                    Circle().fill(ride.phase == .cancelled ? Color(uiColor: .systemRed).opacity(0.10) : Color.spectorField)
                        .frame(width: condensed ? 40 : 50, height: condensed ? 40 : 50)
                    if stale {
                        Image(systemName: store.networkAvailable ? "clock" : "wifi.slash")
                            .font(.headline).foregroundStyle(.secondary)
                    } else if ride.phase == .searching && !reduced {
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
                    if stale {
                        Text(verbatim: preferences.localized("active.lastKnown"))
                            .font(.caption.weight(.medium)).foregroundStyle(.secondary)
                    }
                    Text(verbatim: preferences.localized(ride.phase.titleKey))
                        .font(condensed ? .headline.weight(.bold) : .title2.weight(.bold))
                        .fixedSize(horizontal: false, vertical: true)
                        .accessibilityAddTraits(.isHeader)
                        .accessibilityIdentifier("booking.activeStatus")
                        .contentTransition(reduced ? .identity : .opacity)
                    if condensed, let cue {
                        let plate = cue.pickup && ride.phase != .searching ? ride.assignment?.plate : nil
                        let side = cue.sideKey.map { preferences.localized($0) }
                        HStack(spacing: 8) {
                            Text(verbatim: plate ?? side ?? cue.place.name).lineLimit(1)
                            if !stale, let eta = store.eta, eta > now, Calendar.current.isDateInToday(eta) {
                                HStack(spacing: 4) {
                                    Text(verbatim: preferences.localized(cue.pickup ? "activity.pickup" : "activity.arrival"))
                                    Text(eta, style: .time).monospacedDigit()
                                }
                                .lineLimit(1).layoutPriority(1)
                                .accessibilityElement(children: .combine)
                            }
                        }
                        .font(.subheadline.weight(.medium))
                        .foregroundStyle(.secondary)
                    } else if !condensed, !stale {
                        if let event = ride.statusEvent(at: now) {
                            eventTime(event.titleKey, date: event.date)
                        } else if ride.phase == .assigned || ride.phase == .inProgress {
                            if let eta = store.eta {
                                RideEstimate(eta: eta, pickup: ride.phase == .assigned)
                            } else {
                                Text(verbatim: preferences.localized(ride.phase == .assigned ?
                                                                     "active.etaPickupPending" : "active.etaTripPending"))
                                    .font(.footnote).foregroundStyle(.secondary)
                            }
                        }
                    }
                }
                Spacer(minLength: 0)
            }
            if stale && !condensed {
                TripInlineNotice(title: store.networkAvailable ?
                                  (store.statusFailed ? "active.noStatus" : "active.staleStatus") : "sync.offlineRide",
                                 symbol: store.networkAvailable ? "exclamationmark.circle" : "wifi.slash")
                if let confirmed = store.confirmedAt { eventTime("active.lastConfirmed", date: confirmed) }
            } else if !stale && !ride.phase.isTerminal {
                Milestones(step: ride.phase.step)
            }
            DemoNotice(connected: store.isConnected)
        }
        .animation(SpectorMotion.panel(reduceMotion: reduced), value: ride.phase)
    }

    private func eventTime(_ key: String, date: Date) -> some View {
        let layout = type.isAccessibilitySize
            ? AnyLayout(VStackLayout(alignment: .leading, spacing: 3))
            : AnyLayout(HStackLayout(alignment: .firstTextBaseline, spacing: 5))
        return layout {
            Text(verbatim: preferences.localized(key))
            if !Calendar.current.isDateInToday(date) { Text(date, style: .date) }
            Text(date, style: .time).monospacedDigit()
        }
        .font(.footnote).foregroundStyle(.secondary)
        .accessibilityElement(children: .combine)
    }

    @ViewBuilder private func stopCard(_ cue: RideStopCue, ride: Ride) -> some View {
        let focusable = store.passengerMapReady && store.connection?.release.contains(cue.place.point) == true
        let content = TripCard(inset: 14) {
            VStack(alignment: .leading, spacing: 7) {
                HStack(alignment: .top, spacing: 10) {
                    VStack(alignment: .leading, spacing: 3) {
                        Text(verbatim: preferences.localized(cue.pickup ? "active.boardHere" : "active.dropHere"))
                            .font(.caption.weight(.semibold)).foregroundStyle(.secondary)
                        Text(verbatim: cue.place.name)
                            .font(.headline).multilineTextAlignment(.leading)
                            .lineLimit(type.isAccessibilitySize ? nil : 3)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    Spacer(minLength: 4)
                    if focusable {
                        Image(systemName: "map.fill")
                            .font(.body.weight(.medium))
                            .frame(width: 42, height: 42)
                            .background(Color.spectorSurface, in: Circle())
                            .accessibilityHidden(true)
                    }
                }
                if let side = cue.sideKey {
                    Label(preferences.localized(side), systemImage: "road.lanes")
                        .font(.subheadline.weight(.semibold))
                    if let landmark = cue.landmarkKey {
                        Text(verbatim: preferences.localized(landmark)).font(.subheadline)
                    }
                    if let metres = cue.mappedWalk {
                        Text(verbatim: String(format: preferences.localized("pin.pathSegment"), locale: locale, metres))
                            .font(.footnote).foregroundStyle(.secondary)
                    }
                    TripInlineNotice(title: "pin.unverifiedAccess")
                } else if store.isConnected {
                    TripInlineNotice(title: "pin.sideUnknown", symbol: "road.lanes")
                }
            }
            .multilineTextAlignment(.leading)
        }
        if focusable {
            Button {
                guard let current = store.ride, current.id == ride.id,
                      current.phase == ride.phase, current.serverRevision == ride.serverRevision,
                      store.focusOnRideStop() else { return }
                selectionHaptic()
                collapse()
            } label: { content }
            .buttonStyle(SpectorPressStyle())
            .accessibilityHint(Text(verbatim: preferences.localized("active.showStop")))
            .accessibilityIdentifier("active.showStop")
        } else {
            content.accessibilityElement(children: .combine)
        }
    }

    private func vehicle(_ ride: Ride, now: Date) -> some View {
        TripCard {
            VStack(alignment: .leading, spacing: 9) {
                if let driver = ride.assignment {
                    let layout = type >= .xxLarge
                        ? AnyLayout(VStackLayout(alignment: .leading, spacing: 10))
                        : AnyLayout(HStackLayout(alignment: .center, spacing: 12))
                    layout {
                        if store.isDemo {
                            VehicleArtwork(fare: ride.request.quote.fare)
                                .frame(width: type >= .xxLarge ? nil : 108)
                        }
                        VStack(alignment: .leading, spacing: 5) {
                            Text(verbatim: driver.plate)
                                .font(.title3.weight(.bold).monospacedDigit())
                                .environment(\.layoutDirection, .leftToRight)
                                .textSelection(.enabled)
                            Text(verbatim: driver.vehicle).font(.subheadline.weight(.semibold))
                            Label(driver.driverName, systemImage: "person.fill")
                                .font(.subheadline).foregroundStyle(.secondary)
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    if store.isDemo { TripInlineNotice(title: "booking.vehicleIllustration", symbol: "car.side") }
                    if ride.phase == .arrived {
                        TripInlineNotice(title: "safety.checkCar", symbol: "checkmark.shield")
                    }
                } else {
                    Label(preferences.localized(ride.request.quote.fare.titleKey), systemImage: "car.side")
                        .font(.headline)
                    TripInlineNotice(title: "active.vehicleDetailsUnavailable")
                }
                if store.isConnected {
                    if let sample = store.visibleVehicle(at: now) {
                        if ride.phase == .assigned, store.activeLeg?.leg == "pickup", !store.visibleRoute.isEmpty {
                            Label(preferences.localized("active.approachRoute"), systemImage: "point.topleft.down.to.point.bottomright.curvepath")
                                .font(.subheadline.weight(.medium))
                                .accessibilityIdentifier("active.approachRoute")
                        }
                        Button {
                            guard store.ride?.id == ride.id, store.ride?.serverRevision == ride.serverRevision,
                                  store.focusOnVehicle() else { return }
                            selectionHaptic()
                            collapse()
                        } label: {
                            HStack(spacing: 6) {
                                Image(systemName: "location.fill").accessibilityHidden(true)
                                Text(verbatim: preferences.localized("active.positionTime"))
                                Text(sample.recordedAt, format: .dateTime.hour().minute().second()).monospacedDigit()
                            }
                            .font(.footnote.weight(.medium))
                            .multilineTextAlignment(.leading)
                            .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading).contentShape(Rectangle())
                        }
                        .buttonStyle(SpectorPressStyle())
                        .accessibilityHint(Text(verbatim: preferences.localized("active.showVehicle")))
                        .accessibilityIdentifier("active.positionTime")
                    } else if ride.phase != .arrived {
                        TripInlineNotice(title: "active.positionUnavailable", symbol: "location.slash")
                            .accessibilityIdentifier("active.positionUnavailable")
                    }
                }
            }
        }
        .animation(SpectorMotion.reveal(reduceMotion: reduced), value: ride.assignment)
    }

    private func actions(_ ride: Ride, freshness: RideStatusFreshness) -> some View {
        VStack(spacing: 8) {
            if store.networkAvailable && freshness == .stale {
                Button {
                    Task { await store.refreshStatus() }
                } label: {
                    TripCapsuleLabel(title: "active.checkStatus", symbol: "arrow.clockwise")
                }
                .buttonStyle(SpectorPressStyle())
                .disabled(store.actionBusy)
                .accessibilityIdentifier("active.refreshStatus")
            }
            let layout = type >= .xxLarge
                ? AnyLayout(VStackLayout(spacing: 8)) : AnyLayout(HStackLayout(spacing: 8))
            layout {
                Button(action: onSafety) { TripCapsuleLabel(title: "safety.title", symbol: "shield.checkered") }
                    .accessibilityIdentifier("active.safety")
                if freshness != .stale {
                    ShareLink(item: ride.shareSummary(demo: store.isSandbox, preferences: preferences)) {
                        TripCapsuleLabel(title: "active.share", symbol: "square.and.arrow.up")
                    }.accessibilityIdentifier("active.share")
                }
            }
            .buttonStyle(SpectorPressStyle())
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

    private func route(_ ride: Ride, showDirections: Bool = false) -> some View {
        VStack(alignment: .leading, spacing: SpectorDesign.Space.xs) {
            TripSectionTitle(title: "booking.routeTitle")
            TripCard(inset: 12) { TripReadOnlyRoute(draft: ride.request.draft, showDirections: showDirections) }
        }
    }

    private func receipt(_ ride: Ride) -> some View {
        let request = ride.request
        return VStack(alignment: .leading, spacing: SpectorDesign.Space.xs) {
            TripSectionTitle(title: "active.orderDetails")
            TripCard {
                VStack(alignment: .leading, spacing: 10) {
                    TripAmountRow(title: "settings.quotedPrice", amount: request.quote.total,
                                  prominent: ride.phase == .completed)
                    if ride.phase.isTerminal || ride.phase == .searching || ride.assignment != nil {
                        Label(preferences.localized(request.quote.fare.titleKey), systemImage: "car.side")
                            .font(.subheadline.weight(.medium))
                    }
                    if ride.phase != .cancelled {
                        Label(preferences.localized(request.payment.titleKey), systemImage: request.payment.symbol)
                            .font(.subheadline.weight(.medium))
                        if store.isConnected { TripInlineNotice(title: "backend.cashOnly") }
                        ForEach(RidePreference.allCases.filter { request.preferences.contains($0) }) { item in
                            Label(preferences.localized(item.titleKey), systemImage: item.symbol).font(.subheadline)
                        }
                    }
                    Divider()
                    if store.isConnected, let confirmed = store.confirmedAt {
                        eventTime("active.lastConfirmed", date: confirmed)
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

    private func cancellationControl(_ ride: Ride, now: Date) -> some View {
        let intent = RideCancellationIntent(ride)
        return VStack(spacing: 7) {
            if let issue = store.cancellationIssueKey {
                TripInlineNotice(title: issue, symbol: "exclamationmark.circle", warning: true)
                    .accessibilityIdentifier("active.cancelIssue")
            }
            SpectorDestructiveButton(title: "ride.cancel", enabled: store.canCancel(intent, at: now)) {
                guard store.canCancel(intent) else { return }
                cancelIntent = intent
            }
            .accessibilityIdentifier("active.cancel")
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

/// Reevaluate the visible state on expiry even when no read completes.
/// Timeline dates are scheduled wake-ups, which may predate a newer poll.
/// Using the actual clock avoids a false "stale" state after a good read.
@MainActor
private struct RideStatusClock<Content: View>: View {
    let confirmedAt: Date?
    @ViewBuilder let content: (Date) -> Content

    var body: some View {
        let schedule = confirmedAt.map { [$0, $0.addingTimeInterval(RideStatusFreshness.maximumAge)] } ?? [Date()]
        TimelineView(.explicit(schedule)) { _ in
            content(Date())
        }
    }
}

/// The intent belongs to one server order. A status read may refresh the
/// confirmation, but never sends a cancellation on the passenger's behalf.
@MainActor
private struct RideCancellationSheet: View {
    @ObservedObject var store: TripStore
    let intent: RideCancellationIntent
    @Environment(\.dismiss) private var dismiss
    @Environment(\.locale) private var locale
    @Environment(\.dynamicTypeSize) private var type
    @State private var openedAt = Date()
    @State private var submitting = false
    @State private var checkingStatus = false
    private var busy: Bool { submitting || checkingStatus || store.actionBusy }

    private func review(at now: Date) -> RideCancellationReview {
        .init(intent: intent, ride: store.ride, freshness: store.statusFreshness(at: now),
              confirmedAt: store.confirmedAt, openedAt: openedAt)
    }

    var body: some View {
        RideStatusClock(confirmedAt: store.confirmedAt) { now in
            let state = review(at: now)
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    HStack {
                        Image(systemName: "xmark").font(.title2.weight(.semibold))
                            .foregroundStyle(Color(uiColor: .systemRed))
                            .frame(width: 50, height: 50)
                            .background(Color(uiColor: .systemRed).opacity(0.10), in: Circle())
                            .accessibilityHidden(true)
                        if let ride = store.ride, ride.id == intent.id {
                            VStack(alignment: .leading, spacing: 3) {
                                Text(verbatim: SpectorCopy.text("active.reference", locale: locale))
                                    .font(.caption).foregroundStyle(.secondary)
                                Text(verbatim: ride.displayID).font(.headline.monospacedDigit())
                            }
                            .accessibilityElement(children: .combine)
                        }
                        Spacer()
                    }
                    Text(verbatim: SpectorCopy.text("active.cancelQuestion", locale: locale))
                        .font(.title2.bold()).accessibilityAddTraits(.isHeader)
                    if state == .ready || state == .verify {
                        Text(verbatim: SpectorCopy.text("active.cancelExplanation", locale: locale))
                            .font(.subheadline).foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    if let issue = store.cancellationIssueKey {
                        TripInlineNotice(title: issue, symbol: "exclamationmark.circle", warning: true)
                    }
                    switch state {
                    case .unavailable:
                        TripInlineNotice(title: "active.cancelUnavailable", symbol: "info.circle")
                    case .changed:
                        TripInlineNotice(title: "sync.changed", symbol: "arrow.triangle.2.circlepath")
                    case .verify:
                        if store.cancellationIssueKey == nil && store.statusFreshness(at: now) == .stale {
                            TripInlineNotice(title: store.networkAvailable ? "active.staleStatus" : "sync.offlineRide",
                                             symbol: store.networkAvailable ? "clock" : "wifi.slash")
                        }
                        SpectorPrimaryButton(title: "active.checkStatus", busy: busy, enabled: store.networkAvailable) {
                            Task { await verifyStatus() }
                        }
                        .accessibilityIdentifier("active.confirmRefresh")
                    case .ready:
                        SpectorDestructiveButton(title: "ride.cancel", enabled: !busy && store.canCancel(intent, at: now),
                                                 busy: submitting) { confirm() }
                            .accessibilityIdentifier("active.confirmCancel")
                    }
                    Button { dismiss() } label: {
                        TripCapsuleLabel(title: state == .ready ? "active.keepRide" : "common.back",
                                         symbol: "arrow.uturn.backward")
                    }
                    .buttonStyle(SpectorPressStyle())
                    .disabled(submitting)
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
        .interactiveDismissDisabled(submitting)
        .task { await verifyStatus() }
        .onChange(of: store.ride?.phase) { _, phase in
            if phase?.isTerminal == true { dismiss() }
        }
        .onChange(of: store.ride?.id) { _, id in
            if id != intent.id { dismiss() }
        }
    }

    private func verifyStatus() async {
        guard !busy, review(at: Date()) == .verify, store.networkAvailable else { return }
        checkingStatus = true
        defer { checkingStatus = false }
        await store.refreshStatus()
    }

    private func confirm() {
        guard !busy, review(at: Date()) == .ready, store.canCancel(intent) else { return }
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
                let title = Text(verbatim: SpectorCopy.text(pickup ? "activity.pickup" : "activity.arrival", locale: locale))
                let when = Text(eta, style: .time).monospacedDigit()
                ViewThatFits(in: .horizontal) {
                    if type < .xxLarge && Calendar.current.isDateInToday(eta) {
                        HStack(spacing: 6) {
                            title.fixedSize()
                            when.fixedSize()
                            Spacer(minLength: 4)
                            Text(timerInterval: now...eta, countsDown: true)
                                .multilineTextAlignment(.trailing).monospacedDigit()
                                .frame(width: 78)
                                .accessibilityHidden(true)
                        }
                    }
                    if Calendar.current.isDateInToday(eta) {
                        HStack(spacing: 6) { title.fixedSize(); when.fixedSize() }
                    }
                    VStack(alignment: .leading, spacing: 3) {
                        title
                        if !Calendar.current.isDateInToday(eta) { Text(eta, style: .date) }
                        when
                    }
                }
                .accessibilityElement(children: .combine)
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
        if let assignment, phase != .searching && !phase.isTerminal {
            lines.append(assignment.vehicle + " · " + assignment.plate)
        }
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
                if let ride = store.ride, !ride.phase.isTerminal {
                    Section {
                        RideStatusClock(confirmedAt: store.confirmedAt) { now in
                            if store.statusFreshness(at: now) == .stale {
                                TripInlineNotice(title: store.networkAvailable ? "active.noStatus" : "sync.offlineRide",
                                                 symbol: store.networkAvailable ? "clock" : "wifi.slash")
                            } else {
                                VStack(alignment: .leading, spacing: 8) {
                                    if let assignment = ride.assignment, ride.phase != .searching {
                                        Text(verbatim: assignment.plate).font(.title2.bold().monospacedDigit())
                                            .environment(\.layoutDirection, .leftToRight)
                                            .textSelection(.enabled)
                                        Label(assignment.vehicle, systemImage: "car.side")
                                        Label(assignment.driverName, systemImage: "person")
                                    } else if ride.phase != .searching {
                                        TripInlineNotice(title: "active.vehicleDetailsUnavailable")
                                    }
                                    ShareLink(item: ride.shareSummary(demo: store.isSandbox, preferences: preferences)) {
                                        Label(preferences.localized("active.share"), systemImage: "square.and.arrow.up")
                                            .frame(minHeight: 44)
                                    }
                                    .buttonStyle(.borderless)
                                }
                            }
                        }
                    } footer: { Text(verbatim: preferences.localized("active.shareNote")) }
                }
                Section {
                    Label(preferences.localized("safety.checkCar"), systemImage: "checkmark.shield")
                    Label(preferences.localized("safety.emergency"), systemImage: "exclamationmark.shield")
                } footer: { if store.isSandbox { Text(verbatim: preferences.localized("safety.disclaimer")) } }
            }
            .navigationTitle(preferences.localized("safety.title")).navigationBarTitleDisplayMode(.inline)
            .onChange(of: store.ride?.phase) { _, phase in
                if phase?.isTerminal != false { dismiss() }
            }
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button(preferences.localized("common.done")) { dismiss() }.accessibilityIdentifier("active.safetyDone")
                }
            }
        }
    }
}
