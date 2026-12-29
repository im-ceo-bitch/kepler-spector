import SwiftUI

/// A quote is an immutable reviewed envelope. Recovering, refreshing and
/// accepting a replacement offer are distinct actions from placing an order.
@MainActor
struct BookingReviewView: View {
    @Environment(\.locale) private var copyLocale
    @ObservedObject var store: TripStore
    @State private var review: BookingReview
    @State private var submissionError: String?
    @State private var submitting = false
    @Environment(\.dismiss) private var dismiss
    @Environment(\.dynamicTypeSize) private var dynamicType
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    init(store: TripStore, initialReview: BookingReview) {
        self.store = store
        _review = State(initialValue: initialReview)
    }

    private var busy: Bool { submitting || store.actionBusy || store.recovering }
    private var route: RouteSummary? {
        if store.isConnected { return review.route }
        return review.route ?? (review.draft == store.draft ? store.route : nil)
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: SpectorDesign.Space.lg) {
                    vehicle
                    routeSection
                    options
                    if dynamicType >= .xxLarge { footer }
                }
                .padding(SpectorDesign.Space.page)
            }
            .scrollBounceBehavior(.basedOnSize)
            .background(Color.spectorSurface)
            .safeAreaInset(edge: .bottom, spacing: 0) {
                if dynamicType < .xxLarge {
                    footer.padding(.horizontal, SpectorDesign.Space.page).padding(.bottom, 10)
                        .background(Color.spectorSurface)
                }
            }
            .navigationTitle(SpectorCopy.text("booking.reviewTitle", locale: copyLocale))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(SpectorCopy.text("booking.edit", locale: copyLocale)) { dismiss() }.disabled(busy)
                }
            }
        }
        .interactiveDismissDisabled(busy)
        .onChange(of: store.unconfirmedBooking) { _, unresolved in
            if unresolved { dismiss() }
        }
        .onChange(of: store.ready) { previous, ready in
            if !previous && ready && store.isConnected { dismiss() }
        }
    }

    private var vehicle: some View {
        TripCard(radius: SpectorDesign.Radius.hero) {
            VStack(alignment: .leading, spacing: SpectorDesign.Space.sm) {
                VehicleArtwork(fare: review.quote.fare)
                ViewThatFits(in: .horizontal) {
                    HStack(alignment: .firstTextBaseline) {
                        fareTitle.fixedSize()
                        Spacer(minLength: 8)
                        pickupTime.fixedSize()
                    }
                    VStack(alignment: .leading, spacing: 5) { fareTitle; pickupTime }
                }
                TripInlineNotice(title: "booking.vehicleIllustration", symbol: "car.side")
            }
        }
    }

    private var fareTitle: some View {
        Text(verbatim: SpectorCopy.text(review.quote.fare.titleKey, locale: copyLocale))
            .font(.title2.bold()).accessibilityAddTraits(.isHeader)
    }

    private var pickupTime: some View {
        PickupETA(minutes: review.quote.pickupMinutes, showsLabel: true)
            .font(.subheadline.weight(.medium)).foregroundStyle(.secondary)
    }

    private var routeSection: some View {
        VStack(alignment: .leading, spacing: SpectorDesign.Space.xs) {
            ViewThatFits(in: .horizontal) {
                HStack {
                    TripSectionTitle(title: "booking.routeTitle").fixedSize()
                    Spacer(minLength: 6)
                    if let route { RouteMetrics(route: route).fixedSize() }
                }
                VStack(alignment: .leading, spacing: 4) {
                    TripSectionTitle(title: "booking.routeTitle")
                    if let route { RouteMetrics(route: route) }
                }
            }
            TripCard(inset: 12) { TripReadOnlyRoute(draft: review.draft, showDirections: review.draft == store.draft && store.permitsDraft) }
            if store.isConnected {
                if route?.detourReview == true {
                    TripInlineNotice(title: "taxi.detour", symbol: "arrow.triangle.turn.up.right.diamond", warning: true)
                    NavigationLink {
                        PassengerDetourMap(store: store, review: review)
                    } label: {
                        Label(SpectorCopy.text("taxi.showDetour", locale: copyLocale), systemImage: "map")
                            .font(.subheadline.weight(.semibold)).frame(minHeight: 44)
                    }
                    .disabled(busy || !store.networkAvailable)
                    .accessibilityIdentifier("booking.showDetour")
                }
                if review.quote.planID == nil {
                    TripInlineNotice(title: "taxi.legacy", symbol: "road.lanes")
                }
                TripInlineNotice(title: "backend.routePreview")
            } else if route == nil {
                TripInlineNotice(title: store.routeLoading && review.draft == store.draft ? "booking.routeLoading" : "route.unavailable")
            }
        }
    }

    private var options: some View {
        VStack(alignment: .leading, spacing: SpectorDesign.Space.xs) {
            TripSectionTitle(title: "booking.conditions")
            TripCard {
                VStack(alignment: .leading, spacing: 12) {
                    Label(SpectorCopy.text(review.payment.titleKey, locale: copyLocale), systemImage: review.payment.symbol)
                        .font(.subheadline.weight(.semibold))
                    if store.isConnected {
                        TripInlineNotice(title: "backend.cashOnly")
                    } else if review.preferences.isEmpty {
                        Label(SpectorCopy.text("booking.noPreferences", locale: copyLocale), systemImage: "slider.horizontal.3")
                            .font(.subheadline)
                    } else {
                        ForEach(RidePreference.allCases.filter { review.preferences.contains($0) }) { preference in
                            Label(SpectorCopy.text(preference.titleKey, locale: copyLocale), systemImage: preference.symbol)
                                .font(.subheadline)
                        }
                        TripInlineNotice(title: "preferences.disclaimer")
                    }
                }
            }
        }
    }

    private var footer: some View {
        // Only the checkout region reads the clock. Explicit actions are derived
        // from the current store and never silently submit a replacement quote.
        TimelineView(.periodic(from: .now, by: 1)) { context in
            let presented = review
            let status = store.reviewStatus(presented, now: context.date)
            let action = ConfirmationAction.resolve(status: status, busy: busy,
                recoveryRequired: store.recoveryFailed, recovering: store.recovering,
                routeUnavailable: store.isConnected && store.routeUnavailable,
                quoteLoading: store.quoteLoading, routeLoading: store.isConnected && store.routeLoading,
                canBook: store.canBook, draftValid: store.draft.isValid)
            let seconds = max(0, Int(ceil(review.quote.expiresAt.timeIntervalSince(context.date))))
            VStack(alignment: .leading, spacing: 8) {
                Divider()
                TripAmountRow(title: action.acceptsReviewedPrice ? "booking.total" : "settings.quotedPrice",
                              amount: review.quote.total,
                              invalid: status == .expired || status == .changed || status == .missingQuote || status == .connectionExpired,
                              prominent: true)
                if action == .closeExpired {
                    TripInlineNotice(title: "backend.pairingExpired", symbol: "lock.shield", warning: true)
                } else if !store.networkAvailable {
                    TripInlineNotice(title: "sync.offline", symbol: "wifi.slash", warning: true)
                } else if action == .recover {
                    TripInlineNotice(title: "booking.uncertainOutcome", symbol: "exclamationmark.shield", warning: true)
                        .accessibilityIdentifier("booking.submissionError")
                } else if let submissionError {
                    TripInlineNotice(title: submissionError, symbol: "exclamationmark.circle", warning: true)
                        .accessibilityIdentifier("booking.submissionError")
                } else if action == .submit {
                    HStack(spacing: 6) {
                        Image(systemName: "clock").accessibilityHidden(true)
                        Text(verbatim: SpectorCopy.text("booking.offerValid", locale: copyLocale))
                        Text(verbatim: String(format: "%d:%02d", seconds / 60, seconds % 60)).monospacedDigit()
                    }
                    .font(.caption.weight(.medium)).foregroundStyle(.secondary)
                    .accessibilityElement(children: .combine)
                } else if action == .showReplacement {
                    if presented.draft == store.draft, let replacement = store.selectedQuote,
                       replacement.fare == presented.quote.fare, replacement.total != presented.quote.total {
                        TripAmountRow(title: "booking.updatedPrice", amount: replacement.total, prominent: true)
                            .accessibilityIdentifier("booking.updatedAmount")
                    }
                    TripInlineNotice(title: "booking.replacementReady", symbol: "arrow.clockwise")
                } else {
                    TripInlineNotice(title: store.quoteErrorKey ?? status.titleKey)
                }
                DemoNotice(connected: store.isConnected)
                SpectorPrimaryButton(title: action.titleKey, busy: action == .wait, enabled: action != .wait && (store.networkAvailable || action == .closeExpired)) {
                    guard presented == review else { return }
                    perform(action)
                }
                .accessibilityIdentifier(action == .submit ? "booking.confirm" : "booking.refreshOffer")
            }
            .padding(.top, 6)
            .background(Color.spectorSurface)
            .task(id: status) {
                if status == .expired { store.refreshIfExpired() }
            }
        }
    }

    private func perform(_ action: ConfirmationAction) {
        guard !busy else { return }
        switch action {
        case .submit: submit()
        case .recover:
            submissionError = nil
            Task { await store.start() }
        case .showReplacement:
            guard let replacement = store.makeReview() else { return }
            review = replacement
            submissionError = nil
            selectionHaptic()
        case .retryRoute:
            submissionError = nil
            store.refresh()
        case .retryQuote:
            submissionError = nil
            store.retryQuotes()
        case .openRide, .edit, .closeExpired: dismiss()
        case .wait: break
        }
    }

    private func submit() {
        guard !busy, store.reviewStatus(review) == .ready, store.canBook else { return }
        let submitted = review
        submitting = true
        submissionError = nil
        Task {
            defer { submitting = false }
            switch await store.confirmBooking(submitted) {
            case .booked: dismiss()
            case .recheck: submissionError = store.quoteErrorKey ?? "booking.recheck"
            case .failed(let key): submissionError = key
            }
        }
    }
}

/// Uses the exact inspected plan. A quote refresh cannot quietly replace
/// the route the passenger opened. Returning does not submit or edit it.
@MainActor
private struct PassengerDetourMap: View {
    @ObservedObject var store: TripStore
    let review: BookingReview
    @Environment(\.locale) private var locale
    @State private var camera: SpectorMapCamera?

    private func copy(_ key: String) -> String { SpectorCopy.text(key, locale: locale) }

    var body: some View {
        TimelineView(.periodic(from: .now, by: 1)) { clock in
            let status = store.reviewStatus(review, now: clock.date)
            if status == .ready, store.networkAvailable, let path = store.route,
               path.detourReview, path.planID == review.quote.planID, let connection = store.connection,
               let end = review.draft.destination {
                let start = review.draft.pickup
                GeometryReader { proxy in
                    Group {
                        if let camera {
                            SpectorMapSurface(release: connection.release, camera: camera, markers: [
                                .init(point: start.point, title: start.name, kind: .pickup),
                                .init(point: end.point, title: end.name, kind: .destination)
                            ], route: path.coordinates)
                        } else { ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity) }
                    }
                    .onChange(of: proxy.size, initial: true) { _, size in
                        guard let frame = AtlasJourney.viewport(paths: [path.coordinates, [start.point, end.point]],
                            width: Double(size.width), height: Double(size.height)) else { return }
                        camera = .init(center: frame.center, zoom: connection.release.displayZoom(frame.zoom), revision: UUID())
                    }
                }
                .safeAreaInset(edge: .bottom) {
                    Text(verbatim: copy("taxi.detour")).font(.subheadline)
                        .padding().frame(maxWidth: .infinity).background(.regularMaterial)
                }
            } else {
                let key = !store.networkAvailable ? "sync.offline" : (status == .ready ? "route.unavailable" : status.titleKey)
                ContentUnavailableView { Label(copy(key), systemImage: "map") }
            }
        }
        .navigationTitle(copy("booking.routeTitle"))
        .navigationBarTitleDisplayMode(.inline)
    }
}
