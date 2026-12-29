import SwiftUI

/// The local selection is reusable by checkout but cannot be charged or
/// committed. Only a confirmed operator offer can enter BookingReviewView.
@MainActor
struct PassengerBookingPanel: View {
    @Binding var draft: PassengerDraft
    @Binding var detent: PresentationDetent
    @ObservedObject var bootstrap: PassengerBootstrap
    let address: (AtlasJourney.Side) -> Void
    let home: () -> Void
    @State private var access: AtlasTaxiIntent?
    @Environment(\.locale) private var locale
    @Environment(\.dynamicTypeSize) private var type
    @Environment(\.accessibilityReduceMotion) private var reduced
    @ScaledMetric(relativeTo: .body) private var width: CGFloat = 142

    private var compact: Bool { detent == RidePanelPosition.compact.detent && !type.isAccessibilitySize }
    private var journey: AtlasJourney { draft.journey }
    private func copy(_ key: String) -> String { SpectorCopy.text(key, locale: locale) }

    var body: some View {
        VStack(spacing: 0) {
            if !type.isAccessibilitySize {
                heading.padding(.horizontal, SpectorDesign.Space.page).padding(.top, 14).padding(.bottom, 6)
            }
            if !compact {
                PanelScrollContent {
                    VStack(alignment: .leading, spacing: SpectorDesign.Space.md) {
                        if type.isAccessibilitySize { heading.padding(.top, 16) }
                        if let access {
                            PassengerAccessForm(bootstrap: bootstrap, taxi: access, cancel: cancelAccess)
                            TaxiIntentSummary(intent: access)
                        } else {
                            stops
                            if let problem = journey.problem {
                                HStack {
                                    TripInlineNotice(title: "journey.error." + problem.rawValue, symbol: "map")
                                    if problem == .budget || problem == .unavailable {
                                        Button(copy("common.retry")) { draft.retry() }
                                    }
                                }
                            }
                            TripSectionTitle(title: "fare.choose")
                            fares
                            if type.isAccessibilitySize { action }
                        }
                    }
                    .padding(.horizontal, SpectorDesign.Space.page).padding(.bottom, 14)
                }
            } else {
                Spacer(minLength: 0)
            }
            if access == nil && !type.isAccessibilitySize {
                action.padding(.horizontal, SpectorDesign.Space.page).padding(.vertical, 8)
            }
        }
        .scrollDismissesKeyboard(.interactively)
        .onChange(of: detent) { _, value in
            if value == RidePanelPosition.compact.detent { access = nil }
        }
        .onChange(of: draft.journey.revision) { _, _ in access = nil }
        .background(Color.spectorSurface)
    }

    private var heading: some View {
        HStack(spacing: 10) {
            Button {
                if access != nil { cancelAccess() } else { home() }
            } label: {
                Image(systemName: "chevron.backward").font(.headline)
                    .frame(width: 44, height: 44).background(Color.spectorField, in: Circle())
            }
            .buttonStyle(SpectorPressStyle())
            .accessibilityLabel(copy("common.back")).accessibilityIdentifier("booking.home")
            VStack(alignment: .leading, spacing: 3) {
                Text(verbatim: journey.end?.title ?? copy("address.chooseDestination"))
                    .font(.title3.bold()).lineLimit(type.isAccessibilitySize ? nil : 1)
                    .accessibilityAddTraits(.isHeader)
                HStack(spacing: 6) {
                    Text(verbatim: copy(draft.fare.titleKey))
                    if let route = journey.route {
                        Text(verbatim: "·").accessibilityHidden(true)
                        Text(route.metres / 1000, format: .number.precision(.fractionLength(1)))
                        Text(verbatim: copy("booking.km"))
                    } else if journey.pending {
                        ProgressView().controlSize(.mini).accessibilityLabel(copy("booking.routeLoading"))
                    }
                }
                .font(.subheadline).foregroundStyle(.secondary)
            }
            Spacer(minLength: 0)
            if compact {
                Button { detent = RidePanelPosition.expanded.detent } label: {
                    Image(systemName: "chevron.up").font(.headline)
                        .frame(width: 44, height: 44).background(Color.spectorField, in: Circle())
                }
                .accessibilityLabel(copy("booking.expand"))
                .accessibilityIdentifier("booking.expand")
            }
        }
    }

    private func stopRow(_ start: Bool) -> some View {
        let stop = start ? journey.start : journey.end
        let place = stop.map { item in
            let detail = item.doorNumber.map { copy("journey.door") + " " + $0.formatted(.number.locale(locale)) } ?? ""
            return RidePlace(name: item.title, detail: detail, point: item.point)
        }
        return Button { address(start ? .start : .end) } label: {
            TripRouteRow(label: start ? "address.pickup" : "address.destination", place: place,
                         placeholder: start ? "backend.pickupRequired" : "address.chooseDestination",
                         icon: start ? "circle.inset.filled" : "flag.fill", continues: start, editable: true)
        }
        .buttonStyle(SpectorPressStyle())
        .accessibilityIdentifier("booking." + (start ? "pickup" : "destination"))
    }

    private var stops: some View {
        TripCard(inset: 12) {
            HStack(spacing: 6) {
                VStack(spacing: 0) { stopRow(true); stopRow(false) }
                if journey.start != nil && journey.end != nil {
                    Button {
                        draft.reverse()
                        selectionHaptic()
                    } label: {
                        Image(systemName: "arrow.up.arrow.down").font(.headline)
                            .frame(width: 44, height: 44).background(Color.spectorSurface, in: Circle())
                    }
                    .buttonStyle(SpectorPressStyle())
                    .accessibilityLabel(copy("booking.reverseRoute"))
                    .accessibilityIdentifier("booking.reverse")
                }
            }
        }
    }

    @ViewBuilder private var fares: some View {
        if type.isAccessibilitySize {
            VStack(spacing: 8) {
                ForEach(PassengerDraft.classes) { fare in fareButton(fare) }
            }
        } else {
            ScrollViewReader { proxy in
                ScrollView(.horizontal) {
                    HStack(spacing: 10) {
                        ForEach(PassengerDraft.classes) { fare in
                            fareButton(fare)
                                .containerRelativeFrame(.horizontal) { length, _ in
                                    min(max(width, floor((length - 10) / 2.05)), max(width, length - 12))
                                }
                                .id(fare)
                        }
                    }.scrollTargetLayout()
                }
                .scrollTargetBehavior(.viewAligned)
                .scrollIndicators(.hidden)
                .onChange(of: draft.fare, initial: true) { previous, next in
                    withAnimation(previous == next ? nil : SpectorMotion.selection(reduceMotion: reduced)) {
                        proxy.scrollTo(next)
                    }
                }
            }
        }
    }

    private func fareButton(_ fare: FareClass) -> some View {
        let selected = draft.fare == fare
        return Button {
            if !selected { draft.choose(fare); selectionHaptic() }
        } label: {
            FareCard(fare: fare, quote: nil, selected: selected, browsing: true)
        }
        .buttonStyle(SpectorPressStyle())
        .accessibilityAddTraits(selected ? .isSelected : [])
        .accessibilityIdentifier("fare." + fare.rawValue)
    }

    private var action: some View {
        SpectorPrimaryButton(title: draft.next == .access ? "passenger.signInFare" : "taxi.request") {
            switch draft.next {
            case .destination: address(.end)
            case .pickup: address(.start)
            case .separate: address(.end)
            case .access:
                guard let intent = draft.intent else { return }
                detent = .large
                access = intent
            }
        }
        .accessibilityIdentifier("booking.call")
    }

    private func cancelAccess() {
        access = nil
        detent = RidePanelPosition.expanded.detent
    }
}
