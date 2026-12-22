import SwiftUI

@MainActor
struct PaymentPicker: View {
    @ObservedObject var store: TripStore
    @Environment(\.dismiss) private var dismiss
    var body: some View {
        NavigationStack {
            PaymentSettingsList(store: store, onSelect: { dismiss() })
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) { Button("common.close") { dismiss() } }
                }
        }
    }
}

@MainActor
struct PaymentSettingsList: View {
    @ObservedObject var store: TripStore
    var onSelect: (() -> Void)? = nil

    var body: some View {
        List {
            Section {
                ForEach(PaymentMethod.allCases) { method in
                    Button {
                        if store.payment != method {
                            store.payment = method
                            selectionHaptic()
                        }
                        onSelect?()
                    } label: {
                        HStack {
                            SectionRow(icon: method.symbol, title: LocalizedStringKey(method.titleKey))
                            if store.payment == method {
                                Image(systemName: "checkmark").fontWeight(.semibold)
                            }
                        }
                        .foregroundStyle(Color.primary)
                        .frame(minHeight: 44).contentShape(Rectangle())
                    }
                    .buttonStyle(SpectorPressStyle())
                    .disabled(store.actionBusy || store.ride != nil)
                    .accessibilityAddTraits(store.payment == method ? .isSelected : [])
                }
            } footer: { if store.isDemo { Text("payment.demoDisclaimer") } }
        }
        .listStyle(.insetGrouped)
        .navigationTitle("settings.paymentMethods")
        .navigationBarTitleDisplayMode(.inline)
    }
}

@MainActor
struct RidePreferencesView: View {
    @ObservedObject var store: TripStore
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            RidePreferencesList(store: store)
                .toolbar {
                    ToolbarItem(placement: .confirmationAction) { Button("common.done") { dismiss() } }
                }
        }
    }
}

@MainActor
struct RidePreferencesList: View {
    @ObservedObject var store: TripStore
    var body: some View {
        List {
            Section {
                ForEach(RidePreference.allCases) { preference in
                    Toggle(isOn: Binding(get: { store.preferences.contains(preference) }, set: { value in
                        if value { store.preferences.insert(preference) } else { store.preferences.remove(preference) }
                        selectionHaptic()
                    })) {
                        Label(LocalizedStringKey(preference.titleKey), systemImage: preference.symbol)
                    }
                    .frame(minHeight: 44)
                    .tint(.green)
                    .disabled(store.actionBusy || store.ride != nil)
                }
            } footer: { if store.isDemo { Text("preferences.disclaimer") } }
        }
        .listStyle(.insetGrouped)
        .navigationTitle("preferences.title")
        .navigationBarTitleDisplayMode(.inline)
    }
}

/// Compare published classes without changing the draft on every preview.
@MainActor
struct FareDetailView: View {
    @ObservedObject var store: TripStore
    @State private var fare: FareClass
    @Environment(\.dismiss) private var dismiss
    @Environment(\.dynamicTypeSize) private var dynamicType
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    init(store: TripStore, fare: FareClass) {
        self.store = store
        _fare = State(initialValue: fare)
    }

    private var quote: FareQuote? { store.quotes.first { $0.fare == fare } }
    private var choices: [FareClass] { store.quotes.map(\.fare) }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    if choices.count > 1 {
                        if dynamicType >= .xxLarge || choices.count > 3 {
                            classPicker.pickerStyle(.menu)
                        } else {
                            classPicker.pickerStyle(.segmented)
                        }
                    }
                    VehicleArtwork(fare: fare)
                        .id(fare)
                        .transition(.opacity)
                        .animation(SpectorMotion.reveal(reduceMotion: reduceMotion), value: fare)
                    Text(verbatim: fare.title).font(.title.bold()).accessibilityAddTraits(.isHeader)
                    if let quote, !quote.isExpired {
                        PickupETA(minutes: quote.pickupMinutes, showsLabel: true)
                            .font(.subheadline.weight(.medium)).foregroundStyle(.secondary)
                    } else if store.quoteLoading {
                        ProgressView("booking.priceLoading").controlSize(.small)
                    } else {
                        Text(LocalizedStringKey(store.quoteErrorKey ?? "booking.priceUnavailable"))
                            .font(.subheadline).foregroundStyle(.secondary)
                    }
                    Divider()
                    VStack(alignment: .leading, spacing: 14) {
                        Label(LocalizedStringKey(fare.seatTitleKey), systemImage: "person.2")
                        ForEach(fare.featureKeys, id: \.self) { key in
                            Label(LocalizedStringKey(key), systemImage: "checkmark")
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    Text("booking.vehicleIllustration").font(.footnote).foregroundStyle(.secondary)
                    if store.isDemo { DemoNotice() }
                    if dynamicType.isAccessibilitySize { choose }
                }
                .padding(16)
            }
            .background(Color.spectorSurface)
            .safeAreaInset(edge: .bottom, spacing: 0) {
                if !dynamicType.isAccessibilitySize {
                    choose.padding(16).background(Color.spectorSurface)
                }
            }
            .onChange(of: choices) { _, available in
                if !available.contains(fare), let first = available.first { fare = first }
            }
            .task(id: quote?.expiresAt) {
                guard let expiry = quote?.expiresAt else { return }
                do {
                    try await Task.sleep(for: .seconds(max(0, expiry.timeIntervalSinceNow)))
                    try Task.checkCancellation()
                    if quote?.isExpired == true { store.retryQuotes() }
                } catch { }
            }
            .navigationTitle("fare.details").navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("common.close") { dismiss() } } }
        }
    }

    private var classPicker: some View {
        Picker("fare.choose", selection: $fare) {
            ForEach(choices) { item in Text(verbatim: item.title).tag(item) }
        }
        .disabled(store.actionBusy || store.quoteLoading)
    }

    @ViewBuilder private var choose: some View {
        if !store.quoteLoading && quote?.isExpired != false {
            SpectorPrimaryButton(title: "common.retry", action: store.retryQuotes)
        } else {
            SpectorPrimaryButton(title: "booking.selectClass",
                                 detail: store.quoteLoading ? nil : quote?.total.display,
                                 busy: store.quoteLoading,
                                 enabled: !store.actionBusy && store.ride == nil) {
                guard let quote, !quote.isExpired, !store.quoteLoading, !store.actionBusy, store.ride == nil else { return }
                if store.selectedFare != fare {
                    store.selectedFare = fare
                    selectionHaptic()
                }
                dismiss()
            }
        }
    }
}
