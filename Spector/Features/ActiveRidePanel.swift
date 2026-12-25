import SwiftUI

/// The enclosing sheet and map stay mounted through all six phases. Only the
/// small status components animate, never a new sheet for each provider event.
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
    @State private var confirmingCancel = false

    private var scrollAll: Bool { type >= .xxLarge }

    var body: some View {
        if let ride = store.ride {
            VStack(spacing: 0) {
                if !scrollAll {
                    header(ride).padding(.horizontal, 18).padding(.top, 17).padding(.bottom, 12)
                }
                PanelScrollContent {
                    VStack(alignment: .leading, spacing: 16) {
                        if scrollAll { header(ride).padding(.top, 18) }
                        if ride.phase == .completed && store.isDemo { rating(ride) }
                        if !ride.phase.isTerminal {
                            vehicle(ride)
                            actions(ride)
                            if store.statusFailed {
                                retry("active.noStatus") { Task { await store.refreshStatus() } }
                            }
                            if liveFailed { retry("active.noLive", action: onRetryLive) }
                        }
                        route(ride)
                        Divider()
                        receipt(ride)
                        if ride.phase.canCancel {
                            Button(role: .destructive) { confirmingCancel = true } label: {
                                Text("ride.cancel").font(.body.weight(.medium))
                                    .foregroundStyle(.red).frame(maxWidth: .infinity, minHeight: 46)
                            }
                            .buttonStyle(SpectorPressStyle())
                            .accessibilityIdentifier("active.cancel")
                            .disabled(store.actionBusy)
                        }
                        if scrollAll { footer(ride) }
                    }
                    .padding(.horizontal, 18).padding(.top, 4).padding(.bottom, 14)
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
                .opacity(compact && !scrollAll ? 0 : 1)
                .animation(SpectorMotion.reveal(reduceMotion: reduced), value: compact)
                .allowsHitTesting(!compact || scrollAll)
                .accessibilityHidden(compact && !scrollAll)
                if !scrollAll {
                    Group {
                        if compact {
                            Button(action: expand) {
                                HStack(spacing: 8) {
                                    if let driver = ride.assignment, !ride.phase.isTerminal {
                                        Text(verbatim: driver.plate).font(.headline.monospacedDigit())
                                    } else {
                                        Text(verbatim: ride.request.quote.fare.title).font(.headline)
                                    }
                                    if store.isDemo || store.passengerConfigured {
                                        Text("activity.demo").font(.subheadline).foregroundStyle(.secondary)
                                    }
                                    Spacer(minLength: 6)
                                    Image(systemName: "chevron.up").font(.headline)
                                }
                                .frame(minHeight: 46).contentShape(Rectangle())
                            }
                            .buttonStyle(SpectorPressStyle())
                            .accessibilityHint(Text("activity.open"))
                            .accessibilityIdentifier("active.expand")
                        } else {
                            footer(ride)
                        }
                    }.padding(.horizontal, 16).padding(.vertical, 9)
                }
            }
            .background(Color.spectorSurface)
            .onChange(of: ride.phase) { _, phase in
                if !phase.canCancel { confirmingCancel = false }
            }
            .confirmationDialog("active.cancelQuestion", isPresented: $confirmingCancel, titleVisibility: .visible) {
                Button("ride.cancel", role: .destructive) { Task { await store.cancel() } }
                    .accessibilityIdentifier("active.confirmCancel")
                Button("common.back", role: .cancel) {}
            }
        }
    }

    private func header(_ ride: Ride) -> some View {
        VStack(alignment: .leading, spacing: 11) {
            HStack(alignment: .center, spacing: 10) {
                Text(LocalizedStringKey(ride.phase.titleKey))
                    .font(.title2.weight(.bold))
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityAddTraits(.isHeader)
                    .accessibilityIdentifier("booking.activeStatus")
                    .contentTransition(reduced ? .identity : .opacity)
                    .animation(SpectorMotion.reveal(reduceMotion: reduced), value: ride.phase)
                Spacer(minLength: 0)
                if ride.phase == .searching {
                    ProgressView().tint(Color.primary).accessibilityHidden(true)
                } else if ride.phase == .arrived || ride.phase == .completed {
                    Image(systemName: "checkmark.circle.fill")
                        .font(.title2).foregroundStyle(Color.spectorGreen).accessibilityHidden(true)
                }
            }
            if ride.phase.isTerminal && (store.isDemo || store.passengerConfigured) {
                DemoNotice()
            }
            if !ride.phase.isTerminal {
                Milestones(step: ride.phase.step)
                if let eta = store.eta {
                    RideEstimate(eta: eta, pickup: ride.phase == .assigned)
                } else if ride.phase == .arrived {
                    Label(ride.request.draft.pickup.name, systemImage: "mappin.circle.fill")
                        .font(.subheadline.weight(.medium))
                        .lineLimit(type.isAccessibilitySize ? nil : 1)
                }
            }
        }
        .animation(SpectorMotion.panel(reduceMotion: reduced), value: ride.phase)
    }

    private func vehicle(_ ride: Ride) -> some View {
        let layout = type.isAccessibilitySize
            ? AnyLayout(VStackLayout(alignment: .leading, spacing: 10))
            : AnyLayout(HStackLayout(alignment: .center, spacing: 14))
        return layout {
            VehicleArtwork(fare: ride.request.quote.fare)
                .frame(width: type.isAccessibilitySize ? 155 : 116)
            VStack(alignment: .leading, spacing: 4) {
                if let driver = ride.assignment {
                    Text(verbatim: driver.plate)
                        .font(.title3.weight(.bold).monospacedDigit())
                        .environment(\.layoutDirection, .leftToRight)
                        .textSelection(.enabled)
                    Text(verbatim: driver.vehicle).font(.subheadline.weight(.medium))
                    Label(driver.driverName, systemImage: "person.fill")
                        .font(.subheadline).foregroundStyle(.secondary)
                } else {
                    Text(verbatim: ride.request.quote.fare.title).font(.headline)
                    Text(verbatim: ride.request.quote.total.display).font(.body.monospacedDigit())
                    Text(LocalizedStringKey(ride.request.payment.titleKey))
                        .font(.subheadline).foregroundStyle(.secondary)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .animation(SpectorMotion.reveal(reduceMotion: reduced), value: ride.assignment)
    }

    private func actions(_ ride: Ride) -> some View {
        let layout = type.isAccessibilitySize
            ? AnyLayout(VStackLayout(spacing: 8)) : AnyLayout(HStackLayout(spacing: 10))
        return layout {
            Button(action: onSafety) { actionLabel("safety.title", icon: "shield.checkered") }
                .accessibilityIdentifier("active.safety")
            ShareLink(item: ride.shareSummary(demo: store.isDemo || store.passengerConfigured, preferences: preferences)) {
                actionLabel("active.share", icon: "square.and.arrow.up")
            }.accessibilityIdentifier("active.share")
        }
        .buttonStyle(SpectorPressStyle())
    }

    private func actionLabel(_ title: LocalizedStringKey, icon: String) -> some View {
        Label(title, systemImage: icon)
            .font(.subheadline.weight(.semibold)).foregroundStyle(.primary)
            .multilineTextAlignment(.center)
            .padding(.horizontal, 8).padding(.vertical, 10)
            .frame(maxWidth: .infinity, minHeight: 46)
            .background(Color.spectorField, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
    }

    private func retry(_ title: LocalizedStringKey, action: @escaping () -> Void) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            Text(title).font(.subheadline).foregroundStyle(.secondary)
            Button("common.retry", action: action).font(.headline).frame(minHeight: 44)
        }
    }

    private func route(_ ride: Ride) -> some View {
        let places = ride.request.draft.places
        return VStack(alignment: .leading, spacing: 12) {
            ForEach(Array(places.enumerated()), id: \.offset) { index, place in
                let start = index == 0
                let end = index == places.count - 1
                HStack(alignment: .firstTextBaseline, spacing: 11) {
                    Group {
                        if start || end { Image(systemName: start ? "circle.inset.filled" : "flag.fill") }
                        else { Text(verbatim: "\(index)").font(.caption.bold().monospacedDigit()) }
                    }
                    .font(.subheadline.weight(.semibold)).frame(width: 21).accessibilityHidden(true)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(LocalizedStringKey(start ? "map.pickup" : (end ? "map.destination" : "map.stop")))
                            .font(.caption).foregroundStyle(.secondary)
                        Text(verbatim: place.name).font(.body.weight(.medium)).fixedSize(horizontal: false, vertical: true)
                        if !place.detail.isEmpty {
                            Text(verbatim: place.detail).font(.footnote).foregroundStyle(.secondary)
                        }
                    }
                }.accessibilityElement(children: .combine)
            }
        }
    }

    private func receipt(_ ride: Ride) -> some View {
        let request = ride.request
        return VStack(alignment: .leading, spacing: 8) {
            ViewThatFits(in: .horizontal) {
                HStack {
                    Text("settings.quotedPrice").fixedSize()
                    Spacer(minLength: 10)
                    Text(verbatim: request.quote.total.display).monospacedDigit().fixedSize()
                }
                VStack(alignment: .leading) {
                    Text("settings.quotedPrice")
                    Text(verbatim: request.quote.total.display).monospacedDigit()
                }
            }.font(.headline)
            Label(LocalizedStringKey(request.payment.titleKey), systemImage: request.payment.symbol)
            ForEach(RidePreference.allCases.filter { request.preferences.contains($0) }) { item in
                Label(LocalizedStringKey(item.titleKey), systemImage: item.symbol)
            }
            Text(verbatim: "\(request.quote.fare.title)  ·  \(ride.displayID)")
                .font(.caption.monospaced()).foregroundStyle(.secondary).textSelection(.enabled)
        }.font(.subheadline)
    }

    private func rating(_ ride: Ride) -> some View {
        VStack(alignment: .leading, spacing: 7) {
            Text(LocalizedStringKey(ride.rating == nil ? "active.rate" : "active.rated")).font(.headline)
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
        }.padding(.bottom, 3)
    }

    @ViewBuilder private func footer(_ ride: Ride) -> some View {
        if ride.phase.isTerminal {
            SpectorPrimaryButton(title: "ride.new", busy: store.actionBusy) { store.closeTrip() }
                .accessibilityIdentifier("active.new")
        } else if store.canAdvanceSandbox, let next = ride.phase.demoNext {
            VStack(spacing: 6) {
                DemoNotice()
                SpectorPrimaryButton(title: store.passengerConfigured ? "backend.advance" : LocalizedStringKey("active.next.\(next.rawValue)"), busy: store.actionBusy) {
                    Task { await store.advanceDemo(from: ride.phase) }
                }
                .accessibilityIdentifier("active.advance")
            }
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
    @State private var expired: Date?
    @Environment(\.dynamicTypeSize) private var type
    var body: some View {
        let now = Date()
        Group {
            if eta > now && expired != eta {
                HStack(spacing: 6) {
                    Text(LocalizedStringKey(pickup ? "activity.pickup" : "activity.arrival"))
                    Text(eta, style: .time).fixedSize()
                    if !type.isAccessibilitySize {
                        Spacer(minLength: 4)
                        Text(timerInterval: now...eta, countsDown: true)
                            .multilineTextAlignment(.trailing)
                            .frame(maxWidth: 88)
                    }
                }.monospacedDigit()
            } else {
                Text("active.etaExpired").foregroundStyle(.secondary)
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
                     displayID + " · " + request.quote.fare.title, preferences.localized(phase.titleKey)]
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
                        ShareLink(item: ride.shareSummary(demo: store.isDemo, preferences: preferences)) {
                            Label("active.share", systemImage: "square.and.arrow.up")
                        }
                    } footer: { Text("active.shareNote") }
                }
                Section {
                    Label("safety.checkCar", systemImage: "checkmark.shield")
                    Label("safety.emergency", systemImage: "exclamationmark.shield")
                } footer: { if store.isDemo { Text("safety.disclaimer") } }
            }
            .navigationTitle("safety.title").navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("common.done") { dismiss() }.accessibilityIdentifier("active.safetyDone")
                }
            }
        }
    }
}
