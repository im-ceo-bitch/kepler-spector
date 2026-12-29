import SwiftUI

/// Used both as an explicit provider choice and when a renderer fails.
/// Keep the Spector scene mounted. No data leaves it until confirmation.
struct MapHandoffButton: View {
    let target: MapHandoff
    @Binding var pending: MapHandoff?
    @Environment(\.locale) private var locale

    var body: some View {
        Button { pending = target } label: {
            Label(SpectorCopy.text("handoff.open", locale: locale), systemImage: "map")
        }
        .disabled(!target.isValid)
        .accessibilityIdentifier("external.apple")
    }
}

private struct ApplePreviewRequest: Identifiable {
    let id = UUID()
    let snapshot: MapHandoff
}

private struct MapHandoffPrompt: ViewModifier {
    @Binding var pending: MapHandoff?
    @Environment(\.openURL) private var openURL
    @Environment(\.locale) private var locale
    @State private var failed = false
    @State private var preview: ApplePreviewRequest?

    private func copy(_ key: String) -> String { SpectorCopy.text(key, locale: locale) }

    func body(content: Content) -> some View {
        content
            .alert(copy("handoff.open"), isPresented: Binding(
                get: { pending != nil }, set: { if !$0 { pending = nil } }
            ), presenting: pending) { snapshot in
                Button(copy("handoff.preview")) {
                    guard snapshot.isValid else { failed = true; return }
                    preview = ApplePreviewRequest(snapshot: snapshot)
                }
                .accessibilityIdentifier("apple.preview")
                Button(copy("handoff.continue")) {
                    guard let link = snapshot.url else { failed = true; return }
                    openURL(link) { accepted in if !accepted { failed = true } }
                }
                .accessibilityIdentifier("external.confirm")
                Button(copy("common.back"), role: .cancel) {}
            } message: { snapshot in
                Text(verbatim: copy(snapshot.message))
            }
            .sheet(item: $preview) { request in
                AppleMapPreview(target: request.snapshot)
                    .presentationDetents([.large])
            }
            .alert(copy("handoff.failed"), isPresented: $failed) {
                Button(copy("common.ok"), role: .cancel) {}
            }
    }
}

extension View {
    func mapHandoff(_ pending: Binding<MapHandoff?>) -> some View {
        modifier(MapHandoffPrompt(pending: pending))
    }
}
