import SwiftUI

/// The platform launch screen stays static. The first SwiftUI root hosts this
/// native splash overlay while the map and ride store mount underneath it.
/// State belongs to the root, so returning from background does not replay it.
@MainActor
struct SpectorRootView: View {
    @ObservedObject var store: TripStore
    @ObservedObject var location: LocationProvider
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var showingSplash = true

    var body: some View {
        ZStack {
            RideHomeView(store: store, location: location)
                .allowsHitTesting(!showingSplash)
                .accessibilityHidden(showingSplash)

            if showingSplash {
                SpectorSplashView()
                    .transition(reduceMotion ? .identity : .opacity)
                    .zIndex(1)
            }
        }
        .task {
            guard showingSplash else { return }
            do {
                try await Task.sleep(nanoseconds: reduceMotion ? 180_000_000 : 1_180_000_000)
                try Task.checkCancellation()
                withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.27)) {
                    showingSplash = false
                }
            } catch {
                // A disappearing root cancels its structured task.
            }
        }
    }
}

private struct SpectorSplashView: View {
    @Environment(\.colorScheme) private var scheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var markVisible = false
    @State private var wordmarkVisible = false

    var body: some View {
        GeometryReader { geometry in
            let lockupWidth = min(geometry.size.width * 0.62, 250)
            ZStack {
                // Theme and app-icon artwork are independent. The system
                // icon remains the light artwork in either appearance.
                (scheme == .dark ? Color.black : Color.white)
                    .ignoresSafeArea()
                VStack(spacing: 24) {
                    Image(SpectorArtwork.splashMark(for: scheme))
                        .renderingMode(.original)
                        .resizable()
                        .scaledToFit()
                        .frame(width: lockupWidth * 0.60, height: lockupWidth * 0.64)
                        .opacity(reduceMotion || markVisible ? 1 : 0)
                        .blur(radius: reduceMotion || markVisible ? 0 : 18)
                        .scaleEffect(reduceMotion || markVisible ? 1 : 0.96)
                        .accessibilityHidden(true)

                    SpectorWordmark(width: lockupWidth)
                        .opacity(reduceMotion || wordmarkVisible ? 1 : 0)
                        .blur(radius: reduceMotion || wordmarkVisible ? 0 : 14)
                        .offset(y: reduceMotion || wordmarkVisible ? 0 : 5)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(Text(verbatim: "SPECTOR"))
            }
        }
        .ignoresSafeArea()
        .task {
            guard !reduceMotion else { return }
            do {
                try await Task.sleep(nanoseconds: 60_000_000)
                try Task.checkCancellation()
                withAnimation(.easeOut(duration: 0.66)) { markVisible = true }
                try await Task.sleep(nanoseconds: 140_000_000)
                try Task.checkCancellation()
                withAnimation(.easeOut(duration: 0.63)) { wordmarkVisible = true }
            } catch {
                // No deferred callbacks can outlive the splash view.
            }
        }
    }
}
