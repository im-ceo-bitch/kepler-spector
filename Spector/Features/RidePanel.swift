import SwiftUI

@MainActor
struct RidePanel: View {
    @ObservedObject var store: TripStore
    let address: (AddressTarget) -> Void
    let pay: () -> Void
    let wishes: () -> Void
    let details: (FareClass) -> Void
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        VStack(spacing: 0) {
            handle
            if store.panelExpanded {
                ScrollView {
                    VStack(alignment: .leading, spacing: 12) {
                        addresses
                        if store.draft.destination != nil { fareHeader; farePicker; fareDetail; optionRow }
                        else { Text("address.chooseDestination").font(.title2.weight(.bold)) }
                    }
                    .padding(.horizontal, 13).padding(.bottom, 10)
                }
                .scrollIndicators(.hidden).scrollBounceBehavior(.basedOnSize)
                VStack(spacing: 7) {
                    DemoNotice()
                    if store.draft.destination == nil {
                        SpectorPrimaryButton(title: "address.search") { address(.destination) }
                    } else {
                        SpectorPrimaryButton(title: "order.book", detail: store.selectedQuote?.total.display, busy: store.actionBusy || store.quoteLoading, enabled: store.canBook) { Task { await store.book() } }
                            .accessibilityIdentifier("ride.book")
                    }
                }
                .padding(.horizontal, 13).padding(.bottom, 12)
            } else {
                Button { setExpanded(true) } label: {
                    HStack {
                        VStack(alignment: .leading, spacing: 3) {
                            Text("fare.choose").font(.headline)
                            if let quote = store.selectedQuote { Text(verbatim: "\(quote.fare.title) · \(quote.total.display)").font(.subheadline).foregroundStyle(.secondary) }
                        }
                        Spacer(); Image(systemName: "chevron.up").font(.headline)
                    }.padding(.horizontal, 15).padding(.bottom, 13)
                }.buttonStyle(.plain)
            }
        }
        .background(Color.spectorSurface, in: RoundedRectangle(cornerRadius: 30, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 30).strokeBorder(Color.spectorLine, lineWidth: 0.6))
        .shadow(color: .black.opacity(0.14), radius: 16, y: -3)
    }
    private var handle: some View {
        // Use one mutually exclusive recognizer: a handled drag cannot
        // also trigger a tap and reverse the requested snap point.
        Capsule()
            .fill(Color.secondary.opacity(0.32))
            .frame(width: 35, height: 4)
            .frame(maxWidth: .infinity, minHeight: 44)
            .contentShape(Rectangle())
            .gesture(
                DragGesture(minimumDistance: 10)
                    .onEnded { value in
                        let height = value.translation.height
                        let predicted = value.predictedEndTranslation.height
                        guard abs(height) > abs(value.translation.width),
                              abs(height) > 14 || abs(predicted) > 45 else { return }
                        setExpanded(height < 0)
                    }
                    .exclusively(before: TapGesture().onEnded { _ in
                        setExpanded(!store.panelExpanded)
                    })
            )
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(Text(LocalizedStringKey(store.panelExpanded ? "panel.collapse" : "panel.expand")))
            .accessibilityAddTraits(.isButton)
            .accessibilityAction { setExpanded(!store.panelExpanded) }
    }
    private func setExpanded(_ value: Bool) {
        guard store.panelExpanded != value else { return }
        withAnimation(reduceMotion ? nil : .spring(response: 0.36, dampingFraction: 0.86)) {
            store.panelExpanded = value
        }
        selectionHaptic()
    }

    private var addresses: some View {
        VStack(spacing: 0) {
            addressRow(icon: "circle.inset.filled", label: "address.pickup", value: store.draft.pickup.name) { address(.pickup) }
            ForEach(Array(store.draft.stops.enumerated()), id: \.offset) { index, place in
                Divider().padding(.leading, 30)
                HStack(spacing: 5) {
                    addressRow(icon: "\(index + 1).circle.fill", label: "address.stop", value: place.name) { address(.stop(index)) }
                    Button(role: .destructive) { store.removeStop(index) } label: { Image(systemName: "minus.circle.fill").font(.title3).foregroundStyle(.secondary).frame(width: 44, height: 44) }.buttonStyle(.plain).accessibilityLabel(Text("address.removeStop"))
                }
            }
            Divider().padding(.leading, 30)
            HStack(spacing: 5) {
                addressRow(icon: "flag.fill", label: "address.destination", value: store.draft.destination?.name) { address(.destination) }
                if store.draft.destination != nil && store.draft.stops.count < 3 { Button { address(.newStop) } label: { Image(systemName: "plus").font(.headline).frame(width: 44, height: 44) }.buttonStyle(.plain).accessibilityLabel(Text("address.addStop")) }
            }
        }.padding(.horizontal, 10).padding(.vertical, 3).background(Color.spectorField, in: RoundedRectangle(cornerRadius: 17))
            .disabled(store.actionBusy)
    }
    private func addressRow(icon: String, label: LocalizedStringKey, value: String?, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 10) {
                Image(systemName: icon).font(.system(size: 15, weight: .semibold)).frame(width: 20)
                VStack(alignment: .leading, spacing: 2) { Text(label).font(.caption).foregroundStyle(.secondary); if let value { Text(verbatim: value).font(.subheadline.weight(.semibold)).lineLimit(1) } else { Text("address.chooseDestination").font(.subheadline.weight(.semibold)) } }
                Spacer(minLength: 2); Image(systemName: "chevron.right").font(.caption.weight(.semibold)).foregroundStyle(.tertiary)
            }.frame(minHeight: 45).contentShape(Rectangle())
        }.buttonStyle(.plain)
    }
    private var fareHeader: some View {
        HStack(alignment: .firstTextBaseline) {
            Text("fare.choose").font(.headline.weight(.bold))
            Spacer(minLength: 5)
            if store.routeLoading { ProgressView().controlSize(.small) }
            else if let route = store.route { HStack(spacing: 3) { Text(verbatim: "\(route.minutes)"); Text("common.min") }.font(.caption).foregroundStyle(.secondary) }
            else if store.routeUnavailable { Text("route.unavailable").font(.caption).foregroundStyle(.secondary).lineLimit(2) }
        }
    }
    private var farePicker: some View {
        Group {
            if store.quoteLoading { ProgressView().frame(maxWidth: .infinity, minHeight: 100) }
            else if store.quotes.isEmpty {
                VStack(alignment: .leading, spacing: 8) {
                    Text("fare.unavailable").font(.subheadline).foregroundStyle(.secondary)
                    Button("common.retry") { store.refresh() }.font(.subheadline.weight(.semibold))
                }.frame(maxWidth: .infinity, alignment: .leading)
            } else {
                ScrollView(.horizontal) {
                    HStack(spacing: 7) {
                        ForEach(store.quotes) { quote in
                            Button { store.selectedFare = quote.fare; selectionHaptic() } label: { FareCard(quote: quote, selected: store.selectedFare == quote.fare) }
                                .buttonStyle(.plain).accessibilityAddTraits(store.selectedFare == quote.fare ? .isSelected : []).accessibilityIdentifier("fare.\(quote.fare.rawValue)")
                        }
                    }.padding(1)
                }.scrollIndicators(.hidden).disabled(store.actionBusy)
            }
        }
    }
    private var fareDetail: some View {
        Button { details(store.selectedFare) } label: {
            HStack(spacing: 5) { Text(LocalizedStringKey(store.selectedFare.descriptionKey)).lineLimit(1); Spacer(); Image(systemName: "person.2.fill"); Text(verbatim: "4"); Image(systemName: "chevron.right").font(.caption2) }
                .font(.caption).foregroundStyle(.secondary).frame(minHeight: 30).contentShape(Rectangle())
        }.buttonStyle(.plain)
    }
    private var optionRow: some View {
        HStack(spacing: 9) {
            option(icon: store.payment.symbol, title: "payment.title", value: store.payment.titleKey, action: pay)
            option(icon: "slider.horizontal.3", title: "preferences.title", value: store.preferences.isEmpty ? "preferences.choose" : "preferences.selected", action: wishes)
        }.padding(.top, 3).disabled(store.actionBusy)
    }
    private func option(icon: String, title: LocalizedStringKey, value: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 8) {
                Image(systemName: icon).font(.system(size: 18, weight: .medium)).frame(width: 35, height: 38).background(Color.spectorField, in: RoundedRectangle(cornerRadius: 11))
                VStack(alignment: .leading, spacing: 3) { Text(title).font(.caption2).foregroundStyle(.secondary); Text(LocalizedStringKey(value)).font(.caption.weight(.semibold)).lineLimit(2) }
                Spacer(minLength: 0)
            }.frame(maxWidth: .infinity, minHeight: 44).contentShape(Rectangle())
        }.buttonStyle(.plain)
    }
}

@MainActor
private struct FareCard: View {
    let quote: FareQuote
    let selected: Bool
    @ScaledMetric(relativeTo: .caption) private var width: CGFloat = 108
    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            GeometryReader { geo in
                Image(quote.fare.image).resizable().scaledToFill().frame(width: geo.size.width, height: geo.size.height).clipped()
            }.frame(height: 43).clipShape(RoundedRectangle(cornerRadius: 9)).accessibilityHidden(true)
            Text(verbatim: quote.fare.title).font(.subheadline.weight(.semibold)).lineLimit(1)
            Text(verbatim: quote.total.display).font(.system(.headline, design: .rounded, weight: .bold)).monospacedDigit().lineLimit(1).minimumScaleFactor(0.8)
            HStack(spacing: 3) { Text(verbatim: "\(quote.pickupMinutes)"); Text("common.min") }.font(.caption).foregroundStyle(.secondary)
        }.padding(7).frame(width: min(width, 155), alignment: .leading)
            .background(selected ? Color.spectorSurface : Color.spectorField, in: RoundedRectangle(cornerRadius: 15))
            .overlay(RoundedRectangle(cornerRadius: 15).strokeBorder(selected ? Color.primary : Color.spectorLine, lineWidth: selected ? 2 : 1))
            .accessibilityElement(children: .combine)
    }
}
