import SwiftUI

/// One preference across the explorer, connected map, preview and pin picker.
/// These keys are independent of the application's light/dark interface setting.
struct MapAppearance: DynamicProperty {
    @AppStorage("spector.cartography.theme") private var theme = "system"
    @AppStorage("spector.cartography.drive") var driving = false
    @Environment(\.colorScheme) private var scheme
    @Environment(\.locale) private var locale

    var dark: Bool { theme == "night" || (theme != "day" && scheme == .dark) }
    private func copy(_ key: String) -> String { SpectorCopy.text(key, locale: locale) }

    @ViewBuilder func choices(overview: Bool = false, supportsNight: Bool = true) -> some View {
        if !overview {
            Section {
                Button { driving = false } label: {
                    Label(copy("map.mode.standard"), systemImage: driving ? "map" : "checkmark")
                }.accessibilityIdentifier("mode.standard")
                Button { driving = true } label: {
                    Label(copy("map.mode.driving"), systemImage: driving ? "checkmark" : "car")
                }.accessibilityIdentifier("mode.driving")
            }
        }
        Section {
            if supportsNight {
                ForEach(["system", "day", "night"], id: \.self) { value in
                    Button { theme = value } label: {
                        Label(copy(value == "day" ? "map.theme.day" : (value == "night" ? "map.theme.night" : "map.theme.system")), systemImage: theme == value ? "checkmark" :
                            (value == "system" ? "circle.lefthalf.filled" : (value == "day" ? "sun.max" : "moon")))
                    }.accessibilityIdentifier("theme." + value)
                }
            } else {
                Text(verbatim: copy("map.theme.noNight"))
            }
        }
    }
}

struct PassengerAppearanceMenu: View {
    let release: SpectorMapRelease
    var target: MapHandoff? = nil
    @Binding var handoff: MapHandoff?
    var showsPreview = true
    var appleSelected = false
    @Environment(\.locale) private var locale
    var appearance = MapAppearance()
    var body: some View {
        Menu {
            appearance.choices(supportsNight: appleSelected || release.style_ar_dark != nil)
            if showsPreview {
                Section {
                    MapHandoffButton(target: target ?? .camera(release.center, 14), pending: $handoff)
                }
            }
        } label: {
            Image(systemName: appearance.driving ? "car.fill" : "square.3.layers.3d")
                .font(.headline).frame(width: 44, height: 44).background(.regularMaterial, in: Circle())
        }
        .accessibilityLabel(SpectorCopy.text("map.appearance", locale: locale))
        .accessibilityIdentifier("passenger.layers")
    }
}
