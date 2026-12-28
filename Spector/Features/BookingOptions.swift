import SwiftUI

@MainActor
struct PaymentPicker: View {
    @Environment(\.locale) private var copyLocale
    @ObservedObject var store: TripStore
    @Environment(\.dismiss) private var dismiss
    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 10) {
                    ForEach(store.isConnected ? [PaymentMethod.cash] : PaymentMethod.allCases) { method in
                        Button {
                            guard store.canEditTripOptions else { return }
                            if store.payment != method { store.payment = method; selectionHaptic() }
                            dismiss()
                        } label: {
                            TripCard(radius: SpectorDesign.Radius.compact) {
                                HStack(spacing: 12) {
                                    Image(systemName: method.symbol)
                                        .font(.title3.weight(.medium))
                                        .frame(width: 42, height: 42)
                                        .background(Color.spectorSurface, in: Circle()).accessibilityHidden(true)
                                    Text(verbatim: SpectorCopy.text(method.titleKey, locale: copyLocale))
                                        .font(.headline).fixedSize(horizontal: false, vertical: true)
                                    Spacer(minLength: 4)
                                    if store.payment == method {
                                        Image(systemName: "checkmark.circle.fill").font(.title3)
                                    }
                                }
                            }
                        }.buttonStyle(SpectorPressStyle())
                         .disabled(!store.canEditTripOptions)
                         .accessibilityAddTraits(store.payment == method ? .isSelected : [])
                    }
                    TripInlineNotice(title: store.isConnected ? "backend.cashOnly" : "payment.demoDisclaimer")
                }.padding(SpectorDesign.Space.page)
            }
            .background(Color.spectorSurface)
            .navigationTitle(SpectorCopy.text("settings.paymentMethods", locale: copyLocale))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button(SpectorCopy.text("common.close", locale: copyLocale)) { dismiss() } }
            }
        }
    }
}

@MainActor
struct PaymentSettingsList: View {
    @Environment(\.locale) private var copyLocale
    @ObservedObject var store: TripStore
    var onSelect: (() -> Void)? = nil

    var body: some View {
        SettingsCanvas {
            SettingsGroup {
                ForEach(store.isConnected ? [PaymentMethod.cash] : PaymentMethod.allCases) { method in
                    Button {
                        guard store.canEditTripOptions else { return }
                        if store.payment != method { store.payment = method; selectionHaptic() }
                        onSelect?()
                    } label: {
                        HStack(spacing: 12) {
                            Image(systemName: method.symbol).font(.title3.weight(.medium))
                                .frame(width: 40, height: 40)
                                .background(Color.spectorSurface, in: Circle()).accessibilityHidden(true)
                            Text(verbatim: SpectorCopy.text(method.titleKey, locale: copyLocale))
                            Spacer(minLength: 4)
                            if store.payment == method {
                                Image(systemName: "checkmark.circle.fill").accessibilityHidden(true)
                            }
                        }.frame(minHeight: 52).foregroundStyle(Color.primary).contentShape(Rectangle())
                    }.buttonStyle(SpectorPressStyle())
                    .disabled(!store.canEditTripOptions)
                    .accessibilityAddTraits(store.payment == method ? .isSelected : [])
                    if !store.isConnected && method != PaymentMethod.allCases.last { Divider() }
                }
            }
            SettingsStatusNotice(title: store.isConnected ? "backend.cashOnly" : "payment.demoDisclaimer", symbol: "info.circle")
        }
        .navigationTitle(SpectorCopy.text("settings.paymentMethods", locale: copyLocale))
        .navigationBarTitleDisplayMode(.inline)
    }
}

@MainActor
struct RidePreferencesView: View {
    @Environment(\.locale) private var copyLocale
    @ObservedObject var store: TripStore
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: 12) {
                    if store.isConnected {
                        TripCard { TripInlineNotice(title: "backend.optionsUnavailable") }
                    } else {
                        TripCard {
                            VStack(spacing: 12) {
                                ForEach(RidePreference.allCases) { preference in
                                    Toggle(isOn: Binding(get: { store.preferences.contains(preference) }, set: { value in
                                        if value { store.preferences.insert(preference) }
                                        else { store.preferences.remove(preference) }
                                        selectionHaptic()
                                    })) {
                                        Label(SpectorCopy.text(preference.titleKey, locale: copyLocale), systemImage: preference.symbol)
                                            .font(.subheadline.weight(.medium))
                                    }
                                    .frame(minHeight: 44)
                                    .tint(.primary)
                                    .disabled(!store.canEditTripOptions)
                                    if preference != RidePreference.allCases.last { Divider() }
                                }
                            }
                        }
                        TripInlineNotice(title: "preferences.disclaimer")
                    }
                }.padding(SpectorDesign.Space.page)
            }
            .background(Color.spectorSurface)
            .navigationTitle(SpectorCopy.text("preferences.title", locale: copyLocale))
            .navigationBarTitleDisplayMode(.inline)
            .safeAreaInset(edge: .bottom) {
                SpectorPrimaryButton(title: "common.done") { dismiss() }
                    .padding(SpectorDesign.Space.page).background(Color.spectorSurface)
            }
        }
    }
}

@MainActor
struct RidePreferencesList: View {
    @Environment(\.locale) private var copyLocale
    @ObservedObject var store: TripStore
    var body: some View {
        SettingsCanvas {
            if store.isConnected {
                SettingsStatusNotice(title: "backend.optionsUnavailable", symbol: "info.circle")
            } else {
                SettingsGroup {
                    ForEach(RidePreference.allCases) { preference in
                        Toggle(isOn: Binding(get: { store.preferences.contains(preference) }, set: { value in
                            guard store.canEditTripOptions else { return }
                            if value { store.preferences.insert(preference) } else { store.preferences.remove(preference) }
                            selectionHaptic()
                        })) {
                            Label(SpectorCopy.text(preference.titleKey, locale: copyLocale), systemImage: preference.symbol)
                        }
                        .frame(minHeight: 52).tint(.primary).disabled(!store.canEditTripOptions)
                        if preference != RidePreference.allCases.last { Divider() }
                    }
                }
                TripInlineNotice(title: "preferences.disclaimer")
            }
        }
        .navigationTitle(SpectorCopy.text("preferences.title", locale: copyLocale))
        .navigationBarTitleDisplayMode(.inline)
    }
}

/// Compare published classes without changing the draft on every preview.
@MainActor
struct FareDetailView: View {
    @Environment(\.locale) private var copyLocale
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
    private var choices: [FareClass] {
        let live = store.quotes.map(\.fare)
        // Preserve which class the passenger opened if that particular offer expires.
        return store.supportedFares.filter { $0 == fare || live.contains($0) }
    }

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
                    TripCard(radius: SpectorDesign.Radius.hero) {
                        VStack(alignment: .leading, spacing: 12) {
                            VehicleArtwork(fare: fare)
                                .id(fare)
                                .transition(.opacity)
                                .animation(SpectorMotion.reveal(reduceMotion: reduceMotion), value: fare)
                            Text(verbatim: SpectorCopy.text(fare.titleKey, locale: copyLocale))
                                .font(.title.bold()).accessibilityAddTraits(.isHeader)
                            if let quote, !quote.isExpired, !store.quoteLoading {
                                TripAmountRow(title: "settings.quotedPrice", amount: quote.total, prominent: true)
                                if let route = quote.quotedRouteMetrics { RouteMetrics(route: route) }
                                PickupETA(minutes: quote.pickupMinutes, showsLabel: true)
                            } else if store.quoteLoading {
                                ProgressView(SpectorCopy.text("booking.priceLoading", locale: copyLocale)).controlSize(.small)
                            } else {
                                TripInlineNotice(title: store.quoteErrorKey ?? "booking.priceUnavailable", symbol: "exclamationmark.circle")
                            }
                            TripInlineNotice(title: "booking.vehicleIllustration", symbol: "car.side")
                        }
                    }
                    if store.isConnected {
                        if let quote, !quote.isExpired, let service = store.mobileService {
                            FareContextSection(service: service, draft: store.draft, fare: fare)
                                .id(quote.id)
                        }
                        TripCard { TripInlineNotice(title: "active.vehicleDetailsUnavailable") }
                    } else {
                        TripCard {
                            VStack(alignment: .leading, spacing: 12) {
                                Label(SpectorCopy.text(fare.seatTitleKey, locale: copyLocale), systemImage: "person.2")
                                ForEach(fare.featureKeys, id: \.self) { key in
                                    Label(SpectorCopy.text(key, locale: copyLocale), systemImage: "checkmark")
                                }
                            }.font(.subheadline)
                        }
                    }
                    DemoNotice(connected: store.isConnected)
                    if dynamicType >= .xxLarge { choose }
                }
                .padding(16)
            }
            .background(Color.spectorSurface)
            .safeAreaInset(edge: .bottom, spacing: 0) {
                if dynamicType < .xxLarge {
                    choose.padding(16).background(Color.spectorSurface)
                }
            }
            .navigationTitle(SpectorCopy.text("fare.details", locale: copyLocale)).navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button(SpectorCopy.text("common.close", locale: copyLocale)) { dismiss() } } }
        }
    }

    private var classPicker: some View {
        Picker(SpectorCopy.text("fare.choose", locale: copyLocale), selection: $fare) {
            ForEach(choices) { item in Text(verbatim: SpectorCopy.text(item.titleKey, locale: copyLocale)).tag(item) }
        }
        .disabled(store.actionBusy || store.quoteLoading)
    }

    @ViewBuilder private var choose: some View {
        let shown = quote
        if !store.quoteLoading && shown?.isExpired != false {
            SpectorPrimaryButton(title: "common.retry", enabled: store.canEditTripOptions, action: store.retryQuotes)
        } else {
            SpectorPrimaryButton(title: "booking.selectClass",
                                 detail: store.quoteLoading ? nil : shown?.total.display,
                                 busy: store.quoteLoading,
                                 enabled: !store.actionBusy && store.ride == nil) {
                let changed = store.selectedFare != fare
                guard let shown, shown.fare == fare, store.selectOffer(shown) else { return }
                if changed { selectionHaptic() }
                dismiss()
            }
        }
    }
}

/// Advisory only. Counts are never used to infer a price multiplier or pickup ETA.
@MainActor
private struct FareContextSection: View {
    let service: MobileRideService
    let draft: TripDraft
    let fare: FareClass
    @Environment(\.locale) private var locale
    @Environment(\.scenePhase) private var phase
    @State private var context: PassengerContext?

    var body: some View {
        VStack(spacing: 0) {
            if let context, phase == .active {
                TimelineView(.periodic(from: .now, by: 1)) { tick in
                    if context.current(at: tick.date) {
                        TripCard {
                            VStack(alignment: .leading, spacing: 8) {
                                LabeledContent(SpectorCopy.text("mobile.nearby", locale: locale),
                                    value: String(context.nearby_available) + (context.count_capped ? "+" : ""))
                                if let demand = context.demand {
                                    LabeledContent(SpectorCopy.text("mobile.demand", locale: locale),
                                                   value: String(demand.current_requests))
                                }
                                ForEach(context.facilities.indices, id: \.self) { index in
                                    let facility = context.facilities[index]
                                    Text(verbatim: facility.label)
                                    if facility.kind == "airport_queue", let count = facility.waiting {
                                        LabeledContent(SpectorCopy.text("mobile.queue", locale: locale), value: String(count))
                                    }
                                }
                            }.font(.subheadline)
                        }
                    }
                }
            }
        }
        .task(id: phase) {
            context = nil
            guard phase == .active else { return }
            while !Task.isCancelled {
                let snapshot = try? await service.context(for: draft, fare: fare)
                guard !Task.isCancelled else { return }
                context = snapshot
                do { try await Task.sleep(for: .seconds(25)) } catch { return }
            }
        }
    }
}
