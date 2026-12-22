#if DEBUG
import SwiftUI

@MainActor
struct BookingPanelPreview: View {
    @StateObject private var store = TripStore.bookingPreview()

    var body: some View {
        RidePanel(store: store, address: { _ in }, pay: {}, wishes: {}, details: { _ in }, review: {})
            .tint(.primary)
    }
}

@MainActor
struct ConfirmationPreview: View {
    @StateObject private var store = TripStore.bookingPreview()

    var body: some View {
        if let review = store.makeReview() {
            BookingReviewView(store: store, initialReview: review)
                .tint(.primary)
        }
    }
}

#Preview("Ride panel • light") {
    BookingPanelPreview().frame(width: 393, height: 510).preferredColorScheme(.light)
}

#Preview("Ride panel • dark") {
    BookingPanelPreview().frame(width: 393, height: 510).preferredColorScheme(.dark)
}

#Preview("Small display • Russian") {
    BookingPanelPreview().frame(width: 320, height: 480)
        .environment(\.locale, Locale(identifier: "ru"))
}

#Preview("Review • dark") {
    ConfirmationPreview().preferredColorScheme(.dark)
}

#Preview("Review • Arabic RTL") {
    ConfirmationPreview().environment(\.locale, Locale(identifier: "ar"))
        .environment(\.layoutDirection, .rightToLeft)
}
#Preview("Compare cars • Russian") {
    FareDetailView(store: TripStore.bookingPreview(), fare: .business)
        .environment(\.locale, Locale(identifier: "ru"))
}

#Preview("Larger type • Arabic") {
    BookingPanelPreview().frame(width: 375, height: 620)
        .environment(\.locale, Locale(identifier: "ar"))
        .environment(\.layoutDirection, .rightToLeft)
        .environment(\.dynamicTypeSize, .accessibility2)
}

#Preview("Larger type • review") {
    ConfirmationPreview()
        .environment(\.dynamicTypeSize, .accessibility3)
}
#endif
