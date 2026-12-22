#if DEBUG
import SwiftUI

/// Uses exactly the production view, atlas and card styles in Canvas.
@MainActor
private struct HomePanelCanvas: View {
    @StateObject private var store = TripStore()
    @StateObject private var artwork = HomeArtwork()
    @Namespace private var cards
    var body: some View {
        HomePanel(store: store, artwork: artwork, namespace: cards, destination: { _ in },
                  plan: {}, shortcut: { _, _ in }, quickRide: { _ in })
            .task { await artwork.load() }
            .tint(.primary)
    }
}

#Preview("Home • Russian • dark") {
    HomePanelCanvas().frame(width: 402, height: 487)
        .environment(\.locale, Locale(identifier: "ru"))
        .preferredColorScheme(.dark)
}
#Preview("Home • English • light") {
    HomePanelCanvas().frame(width: 393, height: 476)
        .environment(\.locale, Locale(identifier: "en"))
        .preferredColorScheme(.light)
}
#Preview("Home • short screen") {
    HomePanelCanvas().frame(width: 375, height: 380)
        .environment(\.locale, Locale(identifier: "ru"))
}
#Preview("Home • Arabic • expanded") {
    HomePanelCanvas().frame(width: 402, height: 770)
        .environment(\.locale, Locale(identifier: "ar"))
        .environment(\.layoutDirection, .rightToLeft)
        .preferredColorScheme(.dark)
}
#Preview("Home • Dynamic Type") {
    HomePanelCanvas().frame(width: 375, height: 714)
        .environment(\.dynamicTypeSize, .accessibility2)
        .environment(\.locale, Locale(identifier: "ru"))
}
#endif
