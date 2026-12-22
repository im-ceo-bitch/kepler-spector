import SwiftUI

/// These assets use the supplied Spector artwork, not a system font approximation.
enum SpectorArtwork {
    static func mark(for scheme: ColorScheme) -> String {
        scheme == .dark ? "SpectorMarkDark" : "SpectorMark"
    }
    static func splashMark(for scheme: ColorScheme) -> String {
        scheme == .dark ? "SpectorSplashMarkDark" : "SpectorSplashMarkLight"
    }
    static func wordmark(for scheme: ColorScheme) -> String {
        scheme == .dark ? "SpectorWordmarkDark" : "SpectorWordmarkLight"
    }
}

/// One native backdrop material plus a gradient scrim. This does not
/// use private CAFilter APIs or attempt to blur the already-rendered map image.
struct ProgressiveMapBlur: View {
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency

    var body: some View {
        ZStack {
            if reduceTransparency {
                Color.spectorSurface
            } else {
                // A second stacked backdrop would sample the moving map again.
                Rectangle()
                    .fill(.regularMaterial)
                    .mask(falloff([
                        .init(color: .black, location: 0),
                        .init(color: .black, location: 0.27),
                        .init(color: .black.opacity(0.64), location: 0.56),
                        .init(color: .black.opacity(0.14), location: 0.82),
                        .init(color: .clear, location: 1)
                    ]))
                Color.spectorSurface
                    .mask(falloff([
                        .init(color: .black.opacity(0.83), location: 0),
                        .init(color: .black.opacity(0.58), location: 0.27),
                        .init(color: .black.opacity(0.10), location: 0.65),
                        .init(color: .clear, location: 0.97)
                    ]))
            }
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }

    private func falloff(_ stops: [Gradient.Stop]) -> LinearGradient {
        LinearGradient(stops: stops, startPoint: .top, endPoint: .bottom)
    }
}

/// Shared wordmark with no surrounding plate, baked-in margins or mirrored text.
struct SpectorWordmark: View {
    @Environment(\.colorScheme) private var scheme
    var width: CGFloat = 112

    var body: some View {
        Image(SpectorArtwork.wordmark(for: scheme))
            .renderingMode(.original)
            .resizable()
            .scaledToFit()
            .frame(width: width)
            .flipsForRightToLeftLayoutDirection(false)
            .accessibilityLabel(Text(verbatim: "SPECTOR"))
    }
}
