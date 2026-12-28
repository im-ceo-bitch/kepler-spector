import SwiftUI

/// Calendar action on the home panel. Editing this list never changes the
/// current booking draft. Opening an entry explicitly transfers the route.
@MainActor
struct PlanSheet: View {
    @Environment(\.locale) private var copyLocale
    @ObservedObject var store: TripStore
    @ObservedObject var location: LocationProvider
    @Environment(\.dismiss) private var dismiss
    @Environment(\.accessibilityReduceMotion) private var reduced
    @State private var plans: [TripPlan] = []
    @State private var editor: TripPlan?
    @State private var toRemove: TripPlan?
    @State private var loading = true
    @State private var loadFailed = false
    @State private var busy = false
    @State private var issue: String?

    var body: some View {
        NavigationStack {
            Group {
                if loading {
                    ProgressView()
                } else if loadFailed {
                    ContentUnavailableView {
                        Label(SpectorCopy.text("plan.unavailable", locale: copyLocale), systemImage: "calendar.badge.exclamationmark")
                    } description: {
                        Text(verbatim: SpectorCopy.text("plan.note", locale: copyLocale))
                    } actions: {
                        Button(SpectorCopy.text("common.retry", locale: copyLocale)) { Task { await load() } }
                    }
                } else if plans.isEmpty {
                    form(for: newPlan)
                } else {
                    saved
                }
            }
            .navigationTitle(SpectorCopy.text("plan.title", locale: copyLocale))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(SpectorCopy.text("common.close", locale: copyLocale)) { dismiss() }.disabled(busy)
                }
            }
            .navigationDestination(item: $editor) { plan in
                form(for: plan)
                    .navigationTitle(SpectorCopy.text(plans.contains { $0.id == plan.id } ? "plan.edit" : "plan.add", locale: copyLocale))
                    .navigationBarBackButtonHidden(busy)
            }
            .confirmationDialog(SpectorCopy.text("plan.confirmDelete", locale: copyLocale), isPresented: Binding(
                get: { toRemove != nil }, set: { if !$0 { toRemove = nil } }
            ), titleVisibility: .visible, presenting: toRemove) { plan in
                Button(SpectorCopy.text("plan.delete", locale: copyLocale), role: .destructive) { remove(plan) }
                Button(SpectorCopy.text("common.back", locale: copyLocale), role: .cancel) { toRemove = nil }
            }
            .alert(SpectorCopy.text("common.error", locale: copyLocale), isPresented: Binding(
                get: { issue != nil }, set: { if !$0 { issue = nil } }
            )) {
                Button(SpectorCopy.text("common.ok", locale: copyLocale), role: .cancel) { issue = nil }
            } message: { Text(verbatim: SpectorCopy.text(issue ?? "plan.writeError", locale: copyLocale)) }
        }
        .interactiveDismissDisabled(busy)
        .task { if loading { await load() } }
    }

    private var newPlan: TripPlan {
        TripPlan(draft: store.draft, fare: store.selectedFare, departure: TripPlan.suggestedDeparture())
    }

    private func form(for plan: TripPlan) -> some View {
        TripPlanEditor(store: store, location: location, plan: plan, busy: $busy) { values in
            editor = nil
            plans = values
            selectionHaptic()
        }
    }

    private var saved: some View {
        List {
            Section {
                Button { editor = newPlan } label: {
                    Label(SpectorCopy.text("plan.add", locale: copyLocale), systemImage: "plus.circle.fill")
                        .font(.headline).frame(minHeight: 44)
                }.accessibilityIdentifier("plan.add")
            } footer: { Text(verbatim: SpectorCopy.text("plan.note", locale: copyLocale)) }

            ForEach(plans) { plan in
                Section {
                    Button {
                        guard store.openPlan(draft: plan.draft, fare: plan.fare) else {
                            issue = "booking.editUnavailable"
                            return
                        }
                        selectionHaptic()
                        dismiss()
                    } label: {
                        planSummary(plan)
                    }
                    .buttonStyle(SpectorPressStyle())
                    .disabled(store.ride != nil || store.actionBusy)
                    .accessibilityIdentifier("plan.open")
                    HStack(spacing: 14) {
                        Button { editor = plan } label: {
                            Label(SpectorCopy.text("plan.edit", locale: copyLocale), systemImage: "pencil")
                                .font(.subheadline.weight(.medium)).frame(minHeight: 44)
                        }.accessibilityIdentifier("plan.edit")
                        Spacer(minLength: 0)
                        Button(role: .destructive) { toRemove = plan } label: {
                            Image(systemName: "trash").frame(width: 44, height: 44)
                        }
                        .accessibilityLabel(Text(verbatim: SpectorCopy.text("plan.delete", locale: copyLocale)))
                        .accessibilityIdentifier("plan.delete")
                    }
                    .buttonStyle(.borderless)
                    .listRowInsets(EdgeInsets(top: 0, leading: 16, bottom: 0, trailing: 6))
                }
            }
        }
        .listStyle(.insetGrouped)
        .disabled(busy)
        .animation(SpectorMotion.reveal(reduceMotion: reduced), value: plans.map(\.id))
    }

    private func planSummary(_ plan: TripPlan) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(plan.departure, format: .dateTime.day().month(.abbreviated).year().hour().minute())
                .font(.headline.monospacedDigit())
            Label(plan.draft.pickup.name, systemImage: "circle.inset.filled")
            if let destination = plan.draft.destination {
                Label(destination.name, systemImage: "flag.fill")
            }
            Text(verbatim: SpectorCopy.text(plan.fare.titleKey, locale: copyLocale)).font(.subheadline).foregroundStyle(.secondary)
            HStack {
                Text(verbatim: SpectorCopy.text("plan.open", locale: copyLocale)).font(.subheadline.weight(.semibold))
                Spacer(minLength: 4)
                Image(systemName: "arrow.forward").font(.subheadline.weight(.semibold))
            }.padding(.top, 5)
        }
        .multilineTextAlignment(.leading)
        .frame(maxWidth: .infinity, alignment: .leading)
        .contentShape(Rectangle())
        .padding(.vertical, 5)
    }

    private func load() async {
        loading = true
        defer { loading = false }
        do {
            plans = try await TripPlanArchive.current.load()
            loadFailed = false
        } catch { loadFailed = true }
    }

    private func remove(_ plan: TripPlan) {
        guard !busy else { return }
        busy = true
        Task {
            defer { busy = false }
            do {
                plans = try await TripPlanArchive.current.remove(id: plan.id)
                selectionHaptic()
            } catch { issue = "plan.writeError" }
        }
    }
}

@MainActor
private struct TripPlanEditor: View {
    @Environment(\.locale) private var copyLocale
    @ObservedObject var store: TripStore
    @ObservedObject var location: LocationProvider
    @Binding var busy: Bool
    @State private var plan: TripPlan
    private enum Endpoint: String, Identifiable {
        case pickup, destination
        var id: String { rawValue }
        var target: AddressTarget { self == .pickup ? .pickup : .destination }
        var edit: DraftAddressEdit { self == .pickup ? .pickup : .destination }
        var caption: String { self == .pickup ? "address.pickup" : "address.destination" }
    }

    @State private var lookup: Endpoint?
    @State private var issue: String?
    @Environment(\.dynamicTypeSize) private var type
    @Environment(\.calendar) private var calendar
    let saved: ([TripPlan]) -> Void

    init(store: TripStore, location: LocationProvider, plan: TripPlan, busy: Binding<Bool>,
         saved: @escaping ([TripPlan]) -> Void) {
        self.store = store
        self.location = location
        _busy = busy
        var initial = plan
        if initial.departure <= Date() { initial.departure = TripPlan.suggestedDeparture() }
        _plan = State(initialValue: initial)
        self.saved = saved
    }

    var body: some View {
        Form {
            Section {
                address(.pickup, place: plan.draft.pickup)
                ForEach(plan.draft.stops) { stop in
                    LabeledContent(SpectorCopy.text("address.stop", locale: copyLocale), value: stop.name)
                }
                address(.destination, place: plan.draft.destination)
                Picker(selection: $plan.fare) {
                    ForEach(FareClass.demoFares) { fare in
                        Text(verbatim: SpectorCopy.text(fare.titleKey, locale: copyLocale)).tag(fare)
                    }
                } label: {
                    VStack(alignment: .leading, spacing: 3) {
                        Text(verbatim: SpectorCopy.text("fare.details", locale: copyLocale))
                        Text(verbatim: SpectorCopy.text(plan.fare.descriptionKey, locale: copyLocale))
                            .font(.caption).foregroundStyle(.secondary)
                    }
                }
                .pickerStyle(.menu)
                .onChange(of: plan.fare) { _, _ in selectionHaptic() }
                .accessibilityIdentifier("plan.fare")
            } footer: { Text(verbatim: SpectorCopy.text("plan.note", locale: copyLocale)) }
            Section {
                DatePicker(SpectorCopy.text("plan.date", locale: copyLocale), selection: $plan.departure,
                           in: calendar.startOfDay(for: Date())..., displayedComponents: .date)
                    .datePickerStyle(.graphical)
                    .accessibilityIdentifier("plan.date")
                DatePicker(SpectorCopy.text("plan.time", locale: copyLocale), selection: $plan.departure, displayedComponents: .hourAndMinute)
                    .datePickerStyle(.compact)
                    .accessibilityIdentifier("plan.time")
            }
            if type >= .xxLarge {
                Section { saveButton.listRowBackground(Color.clear).listRowInsets(EdgeInsets()) }
            }
        }
        .disabled(busy)
        .safeAreaInset(edge: .bottom, spacing: 0) {
            if type < .xxLarge {
                saveButton.padding(.horizontal, 16).padding(.vertical, 10)
                    .background(Color(uiColor: .systemGroupedBackground))
            }
        }
        .sheet(item: $lookup) { endpoint in
            AddressSearchView(store: store, location: location, target: endpoint.target, onPick: { place in
                guard !busy else { return .unavailable }
                guard !place.name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return .invalidPoint }
                do {
                    plan.draft = try plan.draft.editing(endpoint.edit, place: place)
                    return nil
                } catch let error as DraftEditError { return error }
                catch { return .unavailable }
            })
        }
        .alert(SpectorCopy.text("common.error", locale: copyLocale), isPresented: Binding(
            get: { issue != nil }, set: { if !$0 { issue = nil } }
        )) {
            Button(SpectorCopy.text("common.ok", locale: copyLocale), role: .cancel) { issue = nil }
        } message: { Text(verbatim: SpectorCopy.text(issue ?? "plan.writeError", locale: copyLocale)) }
    }

    private func address(_ endpoint: Endpoint, place: RidePlace?) -> some View {
        Button { lookup = endpoint } label: {
            HStack(spacing: 12) {
                Image(systemName: endpoint == .pickup ? "circle.inset.filled" : "mappin.and.ellipse")
                    .frame(width: 22).accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 3) {
                    Text(verbatim: SpectorCopy.text(endpoint.caption, locale: copyLocale)).font(.caption).foregroundStyle(.secondary)
                    if let place {
                        Text(verbatim: place.name)
                    } else {
                        Text(verbatim: SpectorCopy.text("address.chooseDestination", locale: copyLocale))
                    }
                }
                Spacer(minLength: 0)
                Image(systemName: "chevron.forward")
                    .font(.footnote.weight(.semibold)).foregroundStyle(.tertiary)
                    .accessibilityHidden(true)
            }
            .multilineTextAlignment(.leading)
            .frame(minHeight: 44)
            .contentShape(Rectangle())
        }
        .accessibilityIdentifier("plan.\(endpoint.rawValue)")
    }

    private var saveButton: some View {
        SpectorPrimaryButton(title: "plan.save", busy: busy, enabled: plan.hasRoute) {
            guard !busy else { return }
            var request = plan
            if let minute = calendar.dateInterval(of: .minute, for: plan.departure) {
                request.departure = minute.start
            }
            busy = true
            Task {
                defer { busy = false }
                do {
                    let values = try await TripPlanArchive.current.save(request)
                    saved(values)
                } catch TripPlanError.invalidTime { issue = "plan.invalidTime" }
                catch TripPlanError.invalidRoute { issue = "error.invalidRoute" }
                catch { issue = "plan.writeError" }
            }
        }
        .accessibilityIdentifier("plan.save")
    }
}
