import SwiftUI

@MainActor
struct RidePanel: View {
    @Environment(\.locale) private var copyLocale
    @ObservedObject var store: TripStore
    let address: (AddressTarget) -> Void
    let pay: () -> Void
    let wishes: () -> Void
    let details: (FareClass) -> Void
    let review: () -> Void
    var home: (() -> Void)? = nil
    var compact = false
    var expand: (() -> Void)? = nil
    @Environment(\.dynamicTypeSize) private var dynamicType
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var scrollAll: Bool { dynamicType >= .xxLarge }
    var body: some View {
        VStack(spacing: 0) {
            if !scrollAll {
                heading.padding(.horizontal, SpectorDesign.Space.page).padding(.top, 12).padding(.bottom, 8)
            }
            if !compact || scrollAll {
                PanelScrollContent {
                    VStack(alignment: .leading, spacing: SpectorDesign.Space.md) {
                        if scrollAll { heading.padding(.top, 14) }
                        routeEditor
                        if store.draft.destination != nil {
                            FarePicker(store: store, details: details)
                            options
                        }
                        if scrollAll { checkout }
                    }
                    .padding(.horizontal, SpectorDesign.Space.page).padding(.bottom, 14)
                }
            } else {
                Spacer(minLength: 0)
            }
            if !scrollAll {
                checkout
                    .padding(.horizontal, SpectorDesign.Space.page)
                    .padding(.vertical, 8)
                    .background(Color.spectorSurface)
            }
        }
        .background(Color.spectorSurface)
    }

    private var heading: some View {
        HStack(spacing: SpectorDesign.Space.xs) {
            if let home {
                Button(action: home) {
                    Image(systemName: "chevron.backward")
                        .font(.headline).frame(width: 44, height: 44)
                        .background(Color.spectorField, in: Circle())
                        .contentShape(Circle())
                }
                .buttonStyle(SpectorPressStyle())
                .disabled(store.actionBusy)
                .accessibilityLabel(Text(verbatim: SpectorCopy.text("home.back", locale: copyLocale)))
                .accessibilityIdentifier("booking.home")
            }
            VStack(alignment: .leading, spacing: 3) {
                Text(verbatim: store.draft.destination?.name ?? SpectorCopy.text("address.chooseDestination", locale: copyLocale))
                    .font(.title3.weight(.bold))
                    .lineLimit(scrollAll ? nil : 1)
                    .accessibilityAddTraits(.isHeader)
                if let route = store.displayRouteMetrics {
                    RouteMetrics(route: route)
                    if store.isConnected && !compact {
                        Text(verbatim: SpectorCopy.text("traffic.quote", locale: copyLocale))
                            .font(.caption).foregroundStyle(.secondary)
                    }
                } else if store.routeLoading {
                    Text(verbatim: SpectorCopy.text("booking.routeLoading", locale: copyLocale))
                        .font(.caption).foregroundStyle(.secondary)
                } else if !store.pickupConfirmed {
                    Text(verbatim: SpectorCopy.text("backend.pickupRequired", locale: copyLocale))
                        .font(.caption).foregroundStyle(.secondary)
                } else if store.draft.destination != nil {
                    Text(verbatim: SpectorCopy.text(store.quoteErrorKey ?? "route.unavailable", locale: copyLocale))
                        .font(.caption).foregroundStyle(.secondary)
                }
            }
            Spacer(minLength: 0)
            if compact, let expand {
                Button(action: expand) {
                    Image(systemName: "chevron.up").font(.headline)
                        .frame(width: 44, height: 44).background(Color.spectorField, in: Circle())
                }
                .buttonStyle(SpectorPressStyle())
                .accessibilityLabel(Text(verbatim: SpectorCopy.text("booking.expand", locale: copyLocale)))
                .accessibilityIdentifier("booking.expand")
            } else if store.selectedQuote != nil {
                Button { details(store.selectedFare) } label: {
                    Image(systemName: "info.circle").font(.title3.weight(.medium))
                        .frame(width: 44, height: 44).background(Color.spectorField, in: Circle())
                }
                .buttonStyle(SpectorPressStyle())
                .disabled(store.actionBusy)
                .accessibilityLabel(Text(verbatim: SpectorCopy.text("fare.details", locale: copyLocale)))
                .accessibilityIdentifier("booking.fareDetails")
            }
        }
        .frame(minHeight: 44)
    }

    private var routeEditor: some View {
        TripCard(inset: 12) {
            VStack(spacing: 0) {
                HStack(alignment: .top, spacing: 3) {
                    Button { address(.pickup) } label: {
                        TripRouteRow(label: "address.pickup", place: store.pickupConfirmed ? store.draft.pickup : nil,
                            placeholder: "backend.pickupRequired", icon: "circle.inset.filled", continues: true, editable: true)
                    }.buttonStyle(SpectorPressStyle()).accessibilityIdentifier("booking.pickup")
                    if store.draft.destination != nil {
                        Button {
                            store.reverseRoute()
                            selectionHaptic()
                        } label: {
                            Image(systemName: "arrow.up.arrow.down").font(.system(size: 16, weight: .semibold))
                                .frame(width: 44, height: 44).background(Color.spectorSurface, in: Circle())
                        }
                        .buttonStyle(SpectorPressStyle())
                        .disabled(!store.pickupConfirmed || store.destinationNeedsReview)
                        .accessibilityLabel(Text(verbatim: SpectorCopy.text("booking.reverseRoute", locale: copyLocale)))
                        .accessibilityIdentifier("booking.reverse")
                    }
                }
                ForEach(Array(store.draft.stops.enumerated()), id: \.offset) { index, place in
                    HStack(alignment: .top, spacing: 3) {
                        Button { address(.stop(index)) } label: {
                            TripRouteRow(label: "address.stop", place: place, placeholder: "address.stop",
                                         icon: "\(index + 1).circle.fill", continues: true, editable: true)
                        }.buttonStyle(SpectorPressStyle())
                        Button(role: .destructive) {
                            guard let current = store.draft.stops.firstIndex(of: place) else { return }
                            store.removeStop(current)
                            selectionHaptic()
                        } label: {
                            Image(systemName: "minus.circle").font(.title3).foregroundStyle(.secondary)
                                .frame(width: 44, height: 44).contentShape(Circle())
                        }
                        .buttonStyle(SpectorPressStyle())
                        .accessibilityLabel(Text(verbatim: SpectorCopy.text("address.removeStop", locale: copyLocale)))
                        .accessibilityValue(Text(verbatim: place.name))
                    }
                }
                HStack(alignment: .top, spacing: 3) {
                    Button { address(.destination) } label: {
                        TripRouteRow(label: "address.destination", place: store.draft.destination,
                                     placeholder: "address.chooseDestination", icon: "flag.fill", editable: true)
                    }.buttonStyle(SpectorPressStyle()).accessibilityIdentifier("booking.destination")
                    if !store.isConnected && store.draft.destination != nil && store.draft.stops.count < 3 {
                        Button { address(.newStop) } label: {
                            Image(systemName: "plus").font(.headline)
                                .frame(width: 44, height: 44).background(Color.spectorSurface, in: Circle())
                        }
                        .buttonStyle(SpectorPressStyle())
                        .accessibilityLabel(Text(verbatim: SpectorCopy.text("address.addStop", locale: copyLocale)))
                        .accessibilityIdentifier("booking.addStop")
                    }
                }
            }
        }
        .disabled(store.actionBusy)
        .animation(SpectorMotion.panel(reduceMotion: reduceMotion), value: store.draft.stops.map(\.id))
    }

    @ViewBuilder private var options: some View {
        if store.isConnected { paymentOption }
        else if scrollAll { VStack(spacing: 8) { paymentOption; wishesOption } }
        else { HStack(spacing: 8) { paymentOption; wishesOption } }
    }

    private var paymentOption: some View {
        BookingOptionButton(icon: store.payment.symbol, title: "payment.title",
                            value: store.payment.titleKey, action: pay)
            .accessibilityIdentifier("booking.payment")
            .disabled(store.actionBusy)
    }
    private var wishesOption: some View {
        BookingOptionButton(icon: "slider.horizontal.3", title: "preferences.title",
                            value: store.preferences.isEmpty ? "preferences.choose" : "preferences.selected",
                            count: store.preferences.isEmpty ? nil : store.preferences.count, action: wishes)
            .accessibilityIdentifier("booking.wishes")
            .disabled(store.actionBusy)
    }

    private var checkout: some View {
        TimelineView(.periodic(from: .now, by: 1)) { _ in
            let action = store.checkoutAction
            VStack(spacing: 6) {
                if !compact && action == .retryRoute {
                    TripInlineNotice(title: store.quoteErrorKey ?? "route.unavailable", symbol: "exclamationmark.circle")
                }
                if !compact && action == .retryQuote {
                    TripInlineNotice(title: store.quoteErrorKey ?? "booking.priceUnavailable", symbol: "exclamationmark.circle")
                }
                DemoNotice(connected: store.isConnected)
                SpectorPrimaryButton(title: action.titleKey,
                    detail: action.allowsReview ? store.selectedQuote?.total.display : nil,
                    busy: action.isBusy, enabled: action.enabled) {
                    switch action {
                    case .chooseDestination: address(.destination)
                    case .choosePickup, .blocked: address(.pickup)
                    case .retryRoute: store.refresh()
                    case .retryQuote: store.retryQuotes()
                    case .review: review()
                    case .recover: Task { await store.start() }
                    case .waiting: break
                    }
                }
                .accessibilityIdentifier(action == .chooseDestination ? "booking.search" : (action == .review ? "booking.review" : "booking.checkoutAction"))
            }
        }
    }
}

struct RouteMetrics: View {
    @Environment(\.locale) private var copyLocale
    let route: RouteSummary
    var body: some View {
        HStack(spacing: 4) {
            Text(verbatim: String(route.minutes))
            Text(verbatim: SpectorCopy.text("common.min", locale: copyLocale))
            Text(verbatim: "·").accessibilityHidden(true)
            Text(route.distanceMeters / 1_000, format: .number.precision(.fractionLength(1)))
            Text(verbatim: SpectorCopy.text("booking.km", locale: copyLocale))
        }
        .font(.caption).monospacedDigit()
        .foregroundStyle(.secondary)
        .accessibilityElement(children: .combine)
    }
}

struct PickupETA: View {
    @Environment(\.locale) private var copyLocale
    let minutes: Int
    var showsLabel = false

    var body: some View {
        if minutes <= 0 {
            Text(verbatim: SpectorCopy.text("backend.pickupETAUnknown", locale: copyLocale))
                .font(.caption).foregroundStyle(.secondary)
        } else {
        HStack(spacing: 4) {
            if showsLabel { Text(verbatim: SpectorCopy.text("map.pickup", locale: copyLocale)) }
            else { Image(systemName: "clock").accessibilityHidden(true) }
            Text(verbatim: String(minutes)).monospacedDigit()
            Text(verbatim: SpectorCopy.text("common.min", locale: copyLocale))
        }
        .accessibilityRepresentation {
            HStack {
                Text(verbatim: SpectorCopy.text("map.pickup", locale: copyLocale))
                Text(verbatim: String(minutes))
                Text(verbatim: SpectorCopy.text("common.min", locale: copyLocale))
            }
            .accessibilityElement(children: .combine)
        }
        }
    }
}

struct VehicleArtwork: View {
    let fare: FareClass
    var body: some View {
        Image(fare.image)
            .resizable()
            .aspectRatio(contentMode: .fit)
            .frame(maxWidth: .infinity)
            .background(fare == .business ? Color(red: 0.20, green: 0.20, blue: 0.21) : Color(white: 0.96))
            .clipShape(SpectorDesign.card(SpectorDesign.Radius.artwork))
            .accessibilityHidden(true)
    }
}

@MainActor
private struct FarePicker: View {
    @Environment(\.locale) private var copyLocale
    @ObservedObject var store: TripStore
    let details: (FareClass) -> Void
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.dynamicTypeSize) private var type
    @ScaledMetric(relativeTo: .body) private var minimumWidth: CGFloat = 142

    private var classes: [FareClass] {
        // Retain stable identities while repricing, without displaying old prices.
        let quoted = store.quotes.map(\.fare)
        return store.supportedFares.filter { quoted.contains($0) || store.quoteLoading }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 9) {
            TripSectionTitle(title: "fare.choose")
            if classes.isEmpty {
                TripCard(radius: SpectorDesign.Radius.compact) {
                    TripInlineNotice(title: store.pickupConfirmed ? (store.quoteErrorKey ?? "fare.unavailable") : "backend.pickupRequired",
                                     symbol: store.pickupConfirmed ? "exclamationmark.circle" : "mappin.circle")
                }
            } else if type.isAccessibilitySize {
                VStack(spacing: 8) {
                    ForEach(classes) { fare in fareButton(fare) }
                }
            } else {
                ScrollViewReader { proxy in
                    ScrollView(.horizontal) {
                        HStack(alignment: .top, spacing: 10) {
                            ForEach(classes) { fare in
                                fareButton(fare)
                                    .containerRelativeFrame(.horizontal) { length, _ in
                                        min(max(minimumWidth, floor((length - 10) / 2.05)), max(minimumWidth, length - 12))
                                    }
                                    .id(fare)
                            }
                        }
                        .scrollTargetLayout()
                    }
                    .scrollTargetBehavior(.viewAligned)
                    .scrollBounceBehavior(.basedOnSize, axes: .horizontal)
                    .scrollIndicators(.hidden)
                    .accessibilityLabel(Text(verbatim: SpectorCopy.text("fare.choose", locale: copyLocale)))
                    .onChange(of: store.selectedFare, initial: true) { previous, fare in
                        let motion = previous == fare ? nil : SpectorMotion.selection(reduceMotion: reduceMotion)
                        withAnimation(motion) { proxy.scrollTo(fare) }
                    }
                }
            }
        }
    }

    private func fareButton(_ fare: FareClass) -> some View {
        let quote = store.quotes.first { $0.fare == fare }
        let ready = quote?.isExpired == false && !store.quoteLoading
        let selected = store.selectedFare == fare
        return Button {
            guard let quote, ready, store.selectOffer(quote) else { return }
            if selected { details(fare) }
            else { selectionHaptic() }
        } label: {
            FareCard(fare: fare, quote: ready ? quote : nil, selected: selected, loading: store.quoteLoading)
        }
        .buttonStyle(SpectorPressStyle())
        .disabled(store.actionBusy || !ready)
        .accessibilityAddTraits(selected ? .isSelected : [])
        .accessibilityIdentifier("fare.\(fare.rawValue)")
    }
}

struct FareCard: View {
    @Environment(\.locale) private var copyLocale
    let fare: FareClass
    let quote: FareQuote?
    let selected: Bool
    var loading: Bool = false
    var browsing: Bool = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.dynamicTypeSize) private var type

    init(quote: FareQuote, selected: Bool) {
        self.init(fare: quote.fare, quote: quote, selected: selected)
    }
    init(fare: FareClass, quote: FareQuote?, selected: Bool, loading: Bool = false, browsing: Bool = false) {
        self.fare = fare
        self.quote = quote
        self.selected = selected
        self.loading = loading
        self.browsing = browsing
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            VehicleArtwork(fare: fare)
                .overlay(alignment: .topTrailing) {
                    if selected {
                        Image(systemName: "checkmark")
                            .font(.system(size: 12, weight: .bold))
                            .foregroundStyle(Color.spectorSurface)
                            .frame(width: 27, height: 27)
                            .background(Color.primary, in: Circle())
                            .padding(6)
                            .accessibilityHidden(true)
                    }
                }
            Text(verbatim: SpectorCopy.text(fare.titleKey, locale: copyLocale))
                .font(.subheadline.weight(.semibold))
                .fixedSize(horizontal: false, vertical: true)
            if let quote {
                Text(verbatim: quote.total.display)
                    .font(.title3.weight(.bold)).monospacedDigit()
                    .fixedSize(horizontal: false, vertical: true)
                    .contentTransition(reduceMotion ? .identity : .numericText())
                if let metrics = quote.quotedRouteMetrics {
                    RouteMetrics(route: metrics)
                } else {
                    PickupETA(minutes: quote.pickupMinutes)
                }
            } else if browsing {
                Text(verbatim: SpectorCopy.text(fare.descriptionKey, locale: copyLocale))
                    .font(.caption).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            } else {
                Text(verbatim: "—").font(.title3.weight(.semibold)).foregroundStyle(.secondary)
                    .accessibilityHidden(true)
                Text(verbatim: SpectorCopy.text(loading ? "booking.priceLoading" : "booking.priceExpired", locale: copyLocale))
                    .font(.caption).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(11)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(selected ? Color.spectorField : Color.spectorSurface,
                    in: SpectorDesign.card(SpectorDesign.Radius.compact))
        .overlay { SpectorDesign.card(SpectorDesign.Radius.compact)
            .strokeBorder(selected ? Color.primary : Color.spectorLine, lineWidth: selected ? 1.8 : 0.8) }
        .contentShape(SpectorDesign.card(SpectorDesign.Radius.compact))
        .animation(SpectorMotion.selection(reduceMotion: reduceMotion), value: selected)
        .accessibilityElement(children: .combine)
    }
}

struct BookingOptionButton: View {
    @Environment(\.locale) private var copyLocale
    let icon: String
    let title: String
    let value: String
    var count: Int? = nil
    let action: () -> Void
    @Environment(\.dynamicTypeSize) private var dynamicType

    var body: some View {
        Button(action: action) {
            HStack(spacing: 7) {
                Image(systemName: icon).font(.body.weight(.medium)).frame(minWidth: 22)
                VStack(alignment: .leading, spacing: 3) {
                    Text(verbatim: SpectorCopy.text(title, locale: copyLocale)).font(.caption).foregroundStyle(.secondary)
                    HStack(spacing: 3) {
                        Text(verbatim: SpectorCopy.text(value, locale: copyLocale)).font(.subheadline.weight(.semibold))
                            .lineLimit(dynamicType.isAccessibilitySize ? nil : 2)
                        if let count { Text(verbatim: String(count)).font(.subheadline.monospacedDigit()) }
                    }
                }
                Spacer(minLength: 0)
                Image(systemName: "chevron.forward").font(.caption2).foregroundStyle(.tertiary)
                    .accessibilityHidden(true)
            }
            .multilineTextAlignment(.leading)
            .padding(.horizontal, 16).padding(.vertical, 10)
            .frame(maxWidth: .infinity, minHeight: 56)
            .background(Color.spectorField, in: Capsule())
            .overlay { Capsule().strokeBorder(Color.spectorLine, lineWidth: 0.8) }
            .contentShape(Capsule())
        }
        .buttonStyle(SpectorPressStyle())
    }
}
