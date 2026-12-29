import SwiftUI

/// One persistent non-dismissing system sheet, with no synthetic drag gestures.
/// UIKit's system presentation engine owns velocity, interruption, rubber banding
/// and the transfer of vertical swipes between the sheet and its scroll content.
enum RidePanelPosition: CaseIterable {
    case compact, expanded, full

    var detent: PresentationDetent {
        switch self {
        case .compact: return .height(214)
        case .expanded: return .fraction(0.61)
        case .full: return .large
        }
    }

    static let homeCompact = PresentationDetent.height(144)

    static func detents(home: Bool) -> Set<PresentationDetent> {
        if home { return [homeCompact, expanded.detent, full.detent] }
        return detents
    }

    static var detents: Set<PresentationDetent> {
        Set(allCases.map(\.detent))
    }
}

struct NativeRidePresentation<Content: View>: View {
    @Binding var selection: PresentationDetent
    @Binding var measuredHeight: CGFloat
    private let home: Bool
    private let content: Content

    init(selection: Binding<PresentationDetent>, measuredHeight: Binding<CGFloat>, home: Bool = false, @ViewBuilder content: () -> Content) {
        self.home = home
        _selection = selection
        _measuredHeight = measuredHeight
        self.content = content()
    }

    var body: some View {
        content
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(Color.spectorSurface)
            .background {
                GeometryReader { proxy in
                    let height = proxy.size.height
                    Color.clear
                        // Do not feed every intermediate drag frame back into
                        // MapLibre. Update its viewport after geometry settles.
                        .task(id: Int(height.rounded())) {
                            do {
                                try await Task.sleep(nanoseconds: 180_000_000)
                                try Task.checkCancellation()
                                if abs(measuredHeight - height) > 1 {
                                    measuredHeight = height
                                }
                            } catch { }
                        }
                }
                .allowsHitTesting(false)
                .accessibilityHidden(true)
            }
            .presentationDetents(RidePanelPosition.detents(home: home), selection: Binding(
                get: {
                    RidePanelPosition.detents(home: home).contains(selection) ? selection : RidePanelPosition.expanded.detent
                },
                set: { selection = $0 }
            ))
            .presentationDragIndicator(.visible)
            .presentationCornerRadius(SpectorDesign.Radius.sheet)
            // This surface is intentionally opaque, including on iOS 26+.
            .presentationBackground(Color.spectorSurface)
            .presentationBackgroundInteraction(.enabled(upThrough: RidePanelPosition.expanded.detent))
            .presentationContentInteraction(.resizes)
            .interactiveDismissDisabled(true)
    }
}

/// Keep the scroll view structurally mounted at every detent. A very small
/// remaining viewport fades its content rather than exposing clipped address
/// rows behind the sticky booking action. The system still owns sheet motion.
struct PanelScrollContent<Content: View>: View {
    private let content: Content
    init(@ViewBuilder content: () -> Content) { self.content = content() }

    var body: some View {
        GeometryReader { proxy in
            let visibility = min(1.0, max(0.0, Double((proxy.size.height - 46) / 44)))
            ScrollView { content }
                .scrollIndicators(.hidden)
                .scrollBounceBehavior(.basedOnSize)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .opacity(visibility)
                .allowsHitTesting(visibility > 0.7)
                .accessibilityHidden(visibility <= 0.7)
        }
    }
}
