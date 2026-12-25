import SwiftUI

@MainActor
struct RidePanel: View {
    @ObservedObject var store: TripStore
    let address: (AddressTarget) -> Void
    let pay: () -> Void
    let wishes: () -> Void
    let details: (FareClass) -> Void
    let review: () -> Void
    var home: (() -> Void)? = nil
    @Environment(\.dynamicTypeSize) private var dynamicType
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        VStack(spacing: 0) {
            if dynamicType < .xxLarge {
                heading.padding(.horizontal, 16).padding(.top, 13).padding(.bottom, 9)
            }
            PanelScrollContent {
                VStack(alignment: .leading, spacing: 12) {
                    if dynamicType >= .xxLarge { heading.padding(.top, 16) }
                    routeEditor
                    if store.draft.destination != nil {
                        FarePicker(store: store, details: details)
                        if store.passengerConfigured {
                            Label("backend.sandbox", systemImage: "flask")
                                .font(.caption.weight(.semibold)).foregroundStyle(.secondary)
                        } else {
                            options
                        }
                    }
                    // Allow every line of large text to scroll into view on short phones.
                    if dynamicType >= .xxLarge { checkout }
                }
                .padding(.horizontal, 16).padding(.bottom, 12)
            }
            if dynamicType < .xxLarge {
                checkout
                    .padding(.horizontal, 16).padding(.vertical, 9)
                    .background(Color.spectorSurface)
            }
        }
        .background(Color.spectorSurface)
    }

    private var heading: some View {
        HStack(spacing: 8) {
            if let home {
                Button(action: home) {
                    Image(systemName: "chevron.backward")
                        .font(.headline).frame(width: 44, height: 44)
                        .background(Color.spectorField, in: Circle())
                }.buttonStyle(SpectorPressStyle())
                    .disabled(store.actionBusy)
                    .accessibilityLabel(Text("home.back"))
                    .accessibilityIdentifier("booking.home")
            }
            VStack(alignment: .leading, spacing: 3) {
                if let destination = store.draft.destination {
                    Text(verbatim: destination.name)
                        .font(.title3.bold())
                        .lineLimit(dynamicType.isAccessibilitySize ? nil : 1)
                        .accessibilityAddTraits(.isHeader)
                    Group {
                        if let route = store.route {
                            RouteMetrics(route: route)
                        } else if store.routeLoading {
                            Text("booking.routeLoading")
                        } else {
                            Text("route.unavailable")
                        }
                    }
                    .font(.caption).foregroundStyle(.secondary)
                    .lineLimit(dynamicType.isAccessibilitySize ? nil : 1)
                } else {
                    Text("address.chooseDestination").font(.title3.bold())
                        .accessibilityAddTraits(.isHeader)
                }
            }
            Spacer(minLength: 0)
            if store.draft.destination != nil {
                Button { details(store.selectedFare) } label: {
                    HStack(spacing: 8) {
                        if !dynamicType.isAccessibilitySize {
                            VStack(alignment: .trailing, spacing: 3) {
                                Text(verbatim: store.selectedFare.title)
                                    .font(.subheadline.weight(.semibold))
                                if let quote = store.selectedQuote, !quote.isExpired {
                                    PickupETA(minutes: quote.pickupMinutes)
                                        .font(.caption).foregroundStyle(.secondary)
                                } else {
                                    Text(verbatim: "—").font(.caption).foregroundStyle(.secondary)
                                }
                            }
                            .lineLimit(1)
                            .fixedSize(horizontal: true, vertical: false)
                        }
                        Image(systemName: "info.circle").font(.body.weight(.medium))
                    }
                    .frame(minWidth: 44, minHeight: 44).contentShape(Rectangle())
                }
                .buttonStyle(SpectorPressStyle())
                .disabled(store.selectedQuote == nil || store.actionBusy)
                .accessibilityLabel(Text("fare.details"))
                .accessibilityValue(Text(verbatim: store.selectedFare.title))
                .accessibilityIdentifier("booking.fareDetails")
            }
        }
        .frame(minHeight: 44)
    }

    private var routeEditor: some View {
        VStack(spacing: 0) {
            HStack(spacing: 4) {
                addressRow(icon: "circle.inset.filled", label: "address.pickup",
                           value: store.passengerConfigured && !store.passengerPickupConfirmed ? nil : store.draft.pickup.name) {
                    address(.pickup)
                }
                if store.draft.destination != nil && (!store.passengerConfigured || store.passengerPickupConfirmed) {
                    Button {
                        store.reverseRoute()
                        selectionHaptic()
                    } label: {
                        Image(systemName: "arrow.up.arrow.down")
                            .font(.system(size: 16, weight: .semibold))
                            .frame(width: 44, height: 44).contentShape(Rectangle())
                    }
                    .buttonStyle(SpectorPressStyle())
                    .accessibilityLabel(Text("booking.reverseRoute"))
                    .accessibilityIdentifier("booking.reverse")
                }
            }
            ForEach(store.draft.stops) { place in
                if let index = store.draft.stops.firstIndex(of: place) {
                    Divider().padding(.leading, 32)
                    HStack(spacing: 4) {
                        addressRow(icon: "\(index + 1).circle.fill", label: "address.stop", value: place.name) {
                            address(.stop(index))
                        }
                        Button(role: .destructive) {
                            guard let current = store.draft.stops.firstIndex(of: place) else { return }
                            store.removeStop(current)
                            selectionHaptic()
                        } label: {
                            Image(systemName: "minus.circle")
                                .font(.title3).foregroundStyle(.secondary)
                                .frame(width: 44, height: 44).contentShape(Rectangle())
                        }
                        .buttonStyle(SpectorPressStyle())
                        .accessibilityLabel(Text("address.removeStop"))
                        .accessibilityValue(Text(verbatim: place.name))
                    }
                }
            }
            Divider().padding(.leading, 32)
            HStack(spacing: 4) {
                addressRow(icon: "mappin.circle.fill", label: "address.destination", value: store.draft.destination?.name) {
                    address(.destination)
                }
                .accessibilityIdentifier("booking.destination")
                if !store.passengerConfigured && store.draft.destination != nil && store.draft.stops.count < 3 {
                    Button { address(.newStop) } label: {
                        Image(systemName: "plus").font(.headline)
                            .frame(width: 44, height: 44).contentShape(Rectangle())
                    }
                    .buttonStyle(SpectorPressStyle())
                    .accessibilityLabel(Text("address.addStop"))
                    .accessibilityIdentifier("booking.addStop")
                }
            }
        }
        .padding(.leading, 12).padding(.trailing, 5).padding(.vertical, 4)
        .background(Color.spectorField, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
        .disabled(store.actionBusy)
        .animation(SpectorMotion.panel(reduceMotion: reduceMotion), value: store.draft.stops.map(\.id))
    }

    private func addressRow(icon: String, label: LocalizedStringKey, value: String?, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 10) {
                Image(systemName: icon).font(.system(size: 16, weight: .semibold)).frame(width: 22)
                VStack(alignment: .leading, spacing: 2) {
                    Text(label).font(.caption).foregroundStyle(.secondary)
                    if let value {
                        Text(verbatim: value)
                            .font(.subheadline.weight(.semibold))
                            .lineLimit(dynamicType.isAccessibilitySize ? nil : 1)
                            .contentTransition(.opacity)
                            .animation(SpectorMotion.reveal(reduceMotion: reduceMotion), value: value)
                    } else {
                        Text("address.chooseDestination").font(.subheadline.weight(.semibold))
                    }
                }
                Spacer(minLength: 2)
                Image(systemName: "chevron.forward").font(.caption2.weight(.semibold))
                    .foregroundStyle(.tertiary).accessibilityHidden(true)
            }
            .padding(.vertical, 3).frame(minHeight: 46).contentShape(Rectangle())
        }
        .buttonStyle(SpectorPressStyle())
    }

    @ViewBuilder private var options: some View {
        if dynamicType >= .xxLarge {
            VStack(spacing: 8) { paymentOption; wishesOption }
        } else {
            HStack(spacing: 8) { paymentOption; wishesOption }
        }
    }

    private var paymentOption: some View {
        BookingOptionButton(icon: store.payment.symbol, title: "payment.title",
                            value: LocalizedStringKey(store.payment.titleKey), action: pay)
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
        VStack(spacing: 7) {
            if store.isDemo { DemoNotice() }
            if store.draft.destination == nil {
                SpectorPrimaryButton(title: "address.chooseDestination") { address(.destination) }
                    .accessibilityIdentifier("booking.search")
            } else if store.passengerConfigured && !store.passengerPickupConfirmed {
                SpectorPrimaryButton(title: "backend.confirmPickup") { address(.pickup) }
            } else if store.quotes.isEmpty && !store.quoteLoading {
                SpectorPrimaryButton(title: "common.retry", action: store.retryQuotes)
            } else {
                SpectorPrimaryButton(title: "booking.review",
                                     detail: store.canBook ? store.selectedQuote?.total.display : nil,
                                     busy: store.quoteLoading || store.actionBusy, enabled: store.canBook, action: review)
                    .accessibilityIdentifier("booking.review")
                    .task(id: store.selectedQuote?.expiresAt) {
                        // Schedule one cancellable expiry instead of polling every five seconds.
                        guard let expiry = store.selectedQuote?.expiresAt else { return }
                        do {
                            try await Task.sleep(for: .seconds(max(0, expiry.timeIntervalSinceNow)))
                            try Task.checkCancellation()
                            store.refreshIfExpired()
                        } catch { }
                    }
            }
        }
    }
}

struct RouteMetrics: View {
    let route: RouteSummary
    var body: some View {
        HStack(spacing: 4) {
            Text(verbatim: String(route.minutes))
            Text("common.min")
            Text(verbatim: "·").accessibilityHidden(true)
            Text(route.distanceMeters / 1_000, format: .number.precision(.fractionLength(1)))
            Text("booking.km")
        }
        .font(.caption).monospacedDigit()
        .foregroundStyle(.secondary)
        .accessibilityElement(children: .combine)
    }
}

struct PickupETA: View {
    let minutes: Int?
    var showsLabel = false

    var body: some View {
        if let minutes {
            HStack(spacing: 4) {
                if showsLabel { Text("map.pickup") }
                else { Image(systemName: "clock").accessibilityHidden(true) }
                Text(minutes, format: .number).monospacedDigit()
                Text("common.min")
            }
            .accessibilityRepresentation {
                HStack {
                    Text("map.pickup")
                    Text(minutes, format: .number)
                    Text("common.min")
                }
                .accessibilityElement(children: .combine)
            }
        } else {
            Text("backend.noPickupETA")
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
            .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
            .accessibilityHidden(true)
    }
}

@MainActor
private struct FarePicker: View {
    @ObservedObject var store: TripStore
    let details: (FareClass) -> Void
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    // Stable class identities preserve the scroll position and photo layout while
    // the route is recalculated. No cached amount can be ordered for a new route.
    private var classes: [FareClass] {
        store.quotes.isEmpty && store.quoteLoading ? FareClass.allCases : store.quotes.map(\.fare)
    }

    var body: some View {
        if classes.isEmpty {
            Label(LocalizedStringKey(store.quoteErrorKey ?? "fare.unavailable"), systemImage: "exclamationmark.circle")
                .font(.subheadline).foregroundStyle(.secondary)
                .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
        } else {
            ScrollViewReader { proxy in
                ScrollView(.horizontal) {
                    HStack(spacing: 8) {
                        ForEach(classes) { fare in
                            fareButton(fare).id(fare)
                        }
                    }
                    .scrollTargetLayout()
                }
                .scrollTargetBehavior(.viewAligned)
                .scrollBounceBehavior(.basedOnSize, axes: .horizontal)
                .scrollIndicators(.hidden)
                .accessibilityLabel(Text("fare.choose"))
                .onChange(of: store.selectedFare, initial: true) { previous, fare in
                    // Leave a fully visible card in place. Only reveal a clipped edge.
                    let motion = previous == fare ? nil : SpectorMotion.selection(reduceMotion: reduceMotion)
                    withAnimation(motion) { proxy.scrollTo(fare) }
                }
            }
        }
    }

    private func fareButton(_ fare: FareClass) -> some View {
        let quote = store.quotes.first { $0.fare == fare }
        let ready = quote?.isExpired == false && !store.quoteLoading
        let selected = store.selectedFare == fare
        return Button {
            guard ready else { store.refreshIfExpired(); return }
            if selected { details(fare); return }
            store.selectedFare = fare
            selectionHaptic()
        } label: {
            FareCard(fare: fare, quote: ready ? quote : nil, selected: selected)
        }
        .buttonStyle(SpectorPressStyle())
        .disabled(store.actionBusy || !ready)
        .accessibilityAddTraits(selected ? .isSelected : [])
        .accessibilityIdentifier("fare.\(fare.rawValue)")
    }
}

struct FareCard: View {
    let fare: FareClass
    let quote: FareQuote?
    let selected: Bool
    @ScaledMetric(relativeTo: .body) private var minimumWidth: CGFloat = 108
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    init(quote: FareQuote, selected: Bool) {
        self.init(fare: quote.fare, quote: quote, selected: selected)
    }

    init(fare: FareClass, quote: FareQuote?, selected: Bool) {
        self.fare = fare
        self.quote = quote
        self.selected = selected
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            VehicleArtwork(fare: fare)
            HStack(spacing: 3) {
                Text(verbatim: fare.title)
                    .font(.subheadline.weight(.semibold)).lineLimit(1).minimumScaleFactor(0.82)
                Spacer(minLength: 0)
                Image(systemName: "checkmark.circle.fill")
                    .font(.system(size: 15, weight: .semibold))
                    .opacity(selected ? 1 : 0)
                    .scaleEffect(selected || reduceMotion ? 1 : 0.8)
                    .accessibilityHidden(true)
            }
            Text(verbatim: quote?.total.display ?? "—")
                .font(.headline.bold().monospacedDigit())
                .lineLimit(1).minimumScaleFactor(0.75)
                .contentTransition(reduceMotion ? .identity : .numericText())
                .accessibilityHidden(quote == nil)
            Group {
                if let quote {
                    PickupETA(minutes: quote.pickupMinutes)
                } else {
                    Text("booking.priceLoading").lineLimit(1)
                }
            }
            .font(.caption).foregroundStyle(.secondary)
        }
        .padding(8)
        .containerRelativeFrame(.horizontal, alignment: .leading) { length, _ in
            // Fit the entire range on regular displays. At large text sizes,
            // preserve the tap target and let the native carousel scroll.
            max(min(minimumWidth, max(108, length - 24)), floor((length - 16) / 3))
        }
        .background(selected ? Color.spectorField : Color.spectorSurface,
                    in: RoundedRectangle(cornerRadius: 17, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 17, style: .continuous)
            .strokeBorder(selected ? Color.primary : Color.spectorLine, lineWidth: selected ? 1.8 : 1))
        .contentShape(RoundedRectangle(cornerRadius: 17))
        .animation(SpectorMotion.selection(reduceMotion: reduceMotion), value: selected)
        .animation(SpectorMotion.reveal(reduceMotion: reduceMotion), value: quote?.total)
        .accessibilityElement(children: .combine)
    }
}

struct BookingOptionButton: View {
    let icon: String
    let title: LocalizedStringKey
    let value: LocalizedStringKey
    var count: Int? = nil
    let action: () -> Void
    @Environment(\.dynamicTypeSize) private var dynamicType

    var body: some View {
        Button(action: action) {
            HStack(spacing: 7) {
                Image(systemName: icon).font(.body.weight(.medium)).frame(minWidth: 22)
                VStack(alignment: .leading, spacing: 3) {
                    Text(title).font(.caption).foregroundStyle(.secondary)
                    HStack(spacing: 3) {
                        Text(value).font(.subheadline.weight(.semibold))
                            .lineLimit(dynamicType.isAccessibilitySize ? nil : 2)
                        if let count { Text(verbatim: String(count)).font(.subheadline.monospacedDigit()) }
                    }
                }
                Spacer(minLength: 0)
                Image(systemName: "chevron.forward").font(.caption2).foregroundStyle(.tertiary)
                    .accessibilityHidden(true)
            }
            .multilineTextAlignment(.leading)
            .padding(.horizontal, 10).padding(.vertical, 7)
            .frame(maxWidth: .infinity, minHeight: 54)
            .background(Color.spectorField, in: RoundedRectangle(cornerRadius: 15, style: .continuous))
            .contentShape(Rectangle())
        }
        .buttonStyle(SpectorPressStyle())
    }
}
