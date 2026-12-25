import SwiftUI

/// Settings uses the same opaque surfaces and continuous corners as booking.
struct SettingsCanvas<Content: View>: View {
    private let content: Content
    init(@ViewBuilder content: () -> Content) { self.content = content() }
    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: SpectorDesign.Space.lg) {
                content
            }
            .padding(SpectorDesign.Space.page)
            .frame(maxWidth: 640)
            .frame(maxWidth: .infinity)
        }
        .scrollBounceBehavior(.basedOnSize)
        .scrollDismissesKeyboard(.interactively)
        .background(Color.spectorSurface)
    }
}

struct SettingsGroup<Content: View>: View {
    var title: String? = nil
    private let content: Content
    init(_ title: String? = nil, @ViewBuilder content: () -> Content) {
        self.title = title
        self.content = content()
    }
    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            if let title { TripSectionTitle(title: title) }
            TripCard(radius: SpectorDesign.Radius.card, inset: SpectorDesign.Space.md) {
                VStack(alignment: .leading, spacing: 8) {
                    content
                }
            }
        }
    }
}

struct SettingsChevron: View {
    var body: some View {
        Image(systemName: "chevron.forward")
            .font(.footnote.weight(.semibold))
            .foregroundStyle(.secondary)
            .accessibilityHidden(true)
    }
}

struct SettingsActionLabel: View {
    let title: String
    var symbol: String
    var body: some View {
        TripCapsuleLabel(title: title, symbol: symbol)
            .frame(maxWidth: .infinity)
    }
}

struct SettingsStatusNotice: View {
    let title: String
    let symbol: String
    var warning = false
    var body: some View {
        TripCard(radius: SpectorDesign.Radius.compact) {
            TripInlineNotice(title: title, symbol: symbol, warning: warning)
        }
    }
}

@MainActor
struct LocalDataNotice: View {
    @ObservedObject var store: TripStore
    var body: some View {
        if store.localDataReadFailed || store.localDataWriteFailed {
            SettingsGroup {
                TripInlineNotice(title: store.localDataReadFailed ? "settings.localReadError" : "settings.localWriteError",
                                 symbol: "exclamationmark.circle", warning: true)
                SpectorPrimaryButton(title: "common.retry", enabled: !store.connectionChangePending) { store.retryLocalData() }
            }
        }
    }
}
