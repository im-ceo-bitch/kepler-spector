import SwiftUI

enum PassengerBasemap: String {
    case spector, apple
    static let preference = "spector.passenger.basemap"
}

/// This preference belongs to the passenger canvas only. The operator's
/// pin verifier and the separate Spector road navigator keep their own maps.
@MainActor
struct PassengerMapSwitch: View {
    @Binding var provider: PassengerBasemap
    @Environment(\.locale) private var locale

    var body: some View {
        Picker(SpectorCopy.text("map.appearance", locale: locale), selection: $provider) {
            Text(verbatim: SpectorCopy.text("atlas.title", locale: locale)).tag(PassengerBasemap.spector)
                .accessibilityIdentifier("map.provider.spector")
            Text(verbatim: SpectorCopy.text("handoff.open", locale: locale)).tag(PassengerBasemap.apple)
                .accessibilityIdentifier("map.provider.apple")
        }
        .pickerStyle(.segmented)
        .accessibilityIdentifier("ride.provider")
        .frame(maxWidth: 292)
        .padding(3)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        .frame(minHeight: 44)
        .onChange(of: provider) { _, _ in selectionHaptic() }
    }
}

/// Snapshot the current viewport only when the user changes renderer.
/// A later camera command always wins. Panning must not feed a camera
/// command back to either native map or disturb the underlying ride sheet.
struct PassengerCameraMemory {
    var visible: SpectorMapCamera?
    private var entry: SpectorMapCamera?

    mutating func capture() { entry = visible }

    func camera(for requested: SpectorMapCamera) -> SpectorMapCamera {
        if let entry, entry.revision == requested.revision { return entry }
        return requested
    }
}
