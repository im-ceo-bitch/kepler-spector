#if DEBUG
import SwiftUI

@MainActor
private struct ActivePanelCanvas: View {
    let stage: RidePhase
    var compact = false
    @StateObject private var store = TripStore.bookingPreview()
    @StateObject private var preferences = AppPreferences()
    @State private var safety = false
    @State private var expanded = false
    var body: some View {
        ActiveRidePanel(store: store, compact: compact && !expanded, expand: { expanded = true },
                        liveFailed: false, onRetryLive: {}, onSafety: { safety = true })
            .frame(height: compact && !expanded ? 214 : 510)
            .sheet(isPresented: $safety) { SafetyView(store: store) }
            .environmentObject(preferences)
            .tint(.primary)
            .task { await store.prepareActivePreview(stage) }
    }
}

#Preview("Assigned • compact") {
    ActivePanelCanvas(stage: .assigned, compact: true)
        .frame(width: 375).environment(\.locale, Locale(identifier: "ru"))
}
#Preview("Assigned • dark") {
    ActivePanelCanvas(stage: .assigned).frame(width: 393).preferredColorScheme(.dark)
}
#Preview("Arrival • RTL") {
    ActivePanelCanvas(stage: .arrived).frame(width: 375)
        .environment(\.locale, Locale(identifier: "ar")).environment(\.layoutDirection, .rightToLeft)
}
#Preview("En route • large type") {
    ActivePanelCanvas(stage: .inProgress).frame(width: 320)
        .environment(\.locale, Locale(identifier: "ru")).environment(\.dynamicTypeSize, .accessibility2)
}
#Preview("Rating") {
    ActivePanelCanvas(stage: .completed).frame(width: 390)
}
#endif
