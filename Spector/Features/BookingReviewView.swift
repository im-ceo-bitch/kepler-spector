import SwiftUI

/// The checkout uses the exact envelope opened by the passenger. Replacing
/// an expired quote is a separate action from confirming the new offer.
@MainActor
struct BookingReviewView: View {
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

    private var busy: Bool { submitting || store.actionBusy }
    private var route: RouteSummary? {
        // MapKit can finish after the sheet opens. Only accept an informational
        // estimate for the same route. It can never alter the actual order.
        review.route ?? (review.draft == store.draft ? store.route : nil)
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 20) {
                    vehicle
                    routeSection
                    options
                    if dynamicType.isAccessibilitySize { footer }
                }
                .padding(16)
            }
            .scrollBounceBehavior(.basedOnSize)
            .background(Color.spectorSurface)
            .safeAreaInset(edge: .bottom, spacing: 0) {
                if !dynamicType.isAccessibilitySize {
                    footer.padding(.horizontal, 16).padding(.bottom, 10)
                        .background(Color.spectorSurface)
                }
            }
            .navigationTitle("booking.reviewTitle")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("booking.edit") { dismiss() }.disabled(busy)
                }
            }
        }
        .interactiveDismissDisabled(busy)
    }

    private var vehicle: some View {
        VStack(alignment: .leading, spacing: 10) {
            VehicleArtwork(fare: review.quote.fare)
            ViewThatFits(in: .horizontal) {
                HStack(alignment: .firstTextBaseline) {
                    fareTitle.fixedSize()
                    Spacer(minLength: 10)
                    pickupTime.fixedSize()
                }
                VStack(alignment: .leading, spacing: 6) { fareTitle; pickupTime }
            }
            Text("booking.vehicleIllustration").font(.caption).foregroundStyle(.secondary)
        }
    }

    private var fareTitle: some View {
        Text(verbatim: review.quote.fare.title).font(.title2.bold())
            .accessibilityAddTraits(.isHeader)
    }

    private var pickupTime: some View {
        PickupETA(minutes: review.quote.pickupMinutes, showsLabel: true)
            .font(.subheadline.weight(.medium)).foregroundStyle(.secondary)
    }

    private var routeSection: some View {
        VStack(alignment: .leading, spacing: 9) {
            let layout = dynamicType.isAccessibilitySize
                ? AnyLayout(VStackLayout(alignment: .leading, spacing: 4))
                : AnyLayout(HStackLayout(spacing: 8))
            layout {
                Text("booking.routeTitle").font(.headline).accessibilityAddTraits(.isHeader)
                if !dynamicType.isAccessibilitySize { Spacer(minLength: 0) }
                if let route { RouteMetrics(route: route) }
            }
            VStack(spacing: 0) {
                placeRow(review.draft.pickup, label: "address.pickup", icon: "circle.inset.filled")
                ForEach(review.draft.stops) { place in
                    Divider().padding(.leading, 34)
                    placeRow(place, label: "address.stop", icon: "circle.dashed")
                }
                if let destination = review.draft.destination {
                    Divider().padding(.leading, 34)
                    placeRow(destination, label: "address.destination", icon: "mappin.circle.fill")
                }
            }
            .padding(.horizontal, 12)
            .background(Color.spectorField, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
            if route == nil {
                Text(LocalizedStringKey(store.routeLoading && review.draft == store.draft ? "booking.routeLoading" : "route.unavailable"))
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
    }

    private func placeRow(_ place: RidePlace, label: LocalizedStringKey, icon: String) -> some View {
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: icon).font(.headline).frame(minWidth: 24).padding(.top, 2)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 4) {
                Text(label).font(.caption).foregroundStyle(.secondary)
                Text(verbatim: place.name).font(.subheadline.weight(.semibold))
                if !place.detail.isEmpty && place.name != place.detail {
                    Text(verbatim: place.detail).font(.caption).foregroundStyle(.secondary)
                }
            }
            Spacer(minLength: 0)
        }
        .padding(.vertical, 11)
        .accessibilityElement(children: .combine)
    }

    private var options: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("booking.conditions").font(.headline).accessibilityAddTraits(.isHeader)
            Label(store.passengerConfigured ? "backend.noPayment" : LocalizedStringKey(review.payment.titleKey),
                  systemImage: review.payment.symbol)
                .font(.subheadline.weight(.medium))
            if review.preferences.isEmpty {
                Label("booking.noPreferences", systemImage: "slider.horizontal.3").font(.subheadline)
            } else {
                ForEach(RidePreference.allCases.filter { review.preferences.contains($0) }) { preference in
                    Label(LocalizedStringKey(preference.titleKey), systemImage: preference.symbol).font(.subheadline)
                }
                if store.isDemo {
                    Text("preferences.disclaimer").font(.caption).foregroundStyle(.secondary)
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var footer: some View {
        // Only the small checkout region reads the clock, never the map or
        // the address/vehicle views. Validate again on tap at the store boundary.
        TimelineView(.periodic(from: .now, by: 1)) { context in
            let status = store.reviewStatus(review, now: context.date)
            let seconds = max(0, Int(ceil(review.quote.expiresAt.timeIntervalSince(context.date))))
            VStack(alignment: .leading, spacing: 8) {
                Divider()
                HStack(alignment: .firstTextBaseline) {
                    Text("booking.total").font(.subheadline.weight(.medium))
                    Spacer()
                    Text(verbatim: review.quote.total.display)
                        .font(.title2.bold().monospacedDigit())
                        .strikethrough(status == .expired || status == .changed)
                        .contentTransition(reduceMotion ? .identity : .numericText())
                        .animation(SpectorMotion.selection(reduceMotion: reduceMotion), value: review.quote.total)
                }
                if let submissionError {
                    Label(LocalizedStringKey(submissionError), systemImage: "exclamationmark.circle")
                        .font(.footnote).foregroundStyle(.red)
                        .accessibilityIdentifier("booking.submissionError")
                } else if status == .ready {
                    HStack(spacing: 5) {
                        Image(systemName: "clock").accessibilityHidden(true)
                        Text("booking.offerValid")
                        Text(verbatim: String(format: "%d:%02d", seconds / 60, seconds % 60)).monospacedDigit()
                    }
                    .font(.caption).foregroundStyle(.secondary)
                    .accessibilityElement(children: .combine)
                } else {
                    Label(LocalizedStringKey(store.quoteErrorKey ?? status.titleKey), systemImage: "info.circle")
                        .font(.caption).foregroundStyle(.secondary)
                }
                if store.isDemo || store.passengerConfigured { DemoNotice() }
                if status == .ready || busy || status == .alreadyBooked {
                    SpectorPrimaryButton(title: "order.book", busy: busy, enabled: status == .ready) {
                        submit()
                    }
                    .accessibilityIdentifier("booking.confirm")
                } else {
                    SpectorPrimaryButton(title: store.canBook ? "booking.reviewNewOffer" : "common.retry",
                                         busy: store.quoteLoading,
                                         enabled: !busy && !store.quoteLoading && store.draft.isValid) {
                        submissionError = nil
                        if let replacement = store.makeReview() {
                            review = replacement
                            selectionHaptic()
                        } else if !store.quoteLoading {
                            store.retryQuotes()
                        }
                    }
                    .accessibilityIdentifier("booking.refreshOffer")
                    .task(id: status) {
                        if status == .expired { store.refreshIfExpired() }
                    }
                }
            }
            .padding(.top, 4)
            .background(Color.spectorSurface)
        }
    }

    private func submit() {
        // Close the gap between button dispatch and the next MainActor turn.
        guard !busy else { return }
        submitting = true
        submissionError = nil
        Task {
            defer { submitting = false }
            switch await store.confirmBooking(review) {
            case .booked: dismiss()
            case .recheck: submissionError = "booking.recheck"
            case .failed(let key): submissionError = key
            }
        }
    }
}
