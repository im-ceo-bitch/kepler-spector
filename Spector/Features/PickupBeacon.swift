import SwiftUI

struct PickupBeacon: View {
    @Environment(\.locale) private var copyLocale
    let name: String
    let minutes: Int?
    let edit: () -> Void
    @Environment(\.accessibilityReduceTransparency) private var solid
    @Environment(\.accessibilityReduceMotion) private var reduced

    var body: some View {
        Button(action: edit) {
            VStack(spacing: 0) {
                VStack(spacing: 3) {
                    Text(verbatim: name)
                        .font(.headline.weight(.semibold))
                        .lineLimit(1).truncationMode(.tail)
                        .contentTransition(reduced ? .identity : .opacity)
                    if let minutes {
                        HStack(spacing: 4) {
                            Text(verbatim: SpectorCopy.text("home.from", locale: copyLocale))
                            Text(verbatim: "\(minutes)").monospacedDigit()
                            Text(verbatim: SpectorCopy.text("common.min", locale: copyLocale))
                        }.font(.subheadline.weight(.medium)).foregroundStyle(.blue)
                    } else { Text(verbatim: SpectorCopy.text("home.editPickup", locale: copyLocale)).font(.footnote).foregroundStyle(.secondary) }
                }
                .frame(maxWidth: 205)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.horizontal, 12).padding(.vertical, 9)
                .background {
                    let shape = SpectorDesign.card(SpectorDesign.Radius.compact)
                    if solid { shape.fill(Color.spectorSurface) }
                    else { shape.fill(.regularMaterial) }
                    shape.strokeBorder(Color.spectorLine, lineWidth: 0.7)
                }
                .shadow(color: .black.opacity(0.14), radius: 9, y: 3)
                .animation(SpectorMotion.reveal(reduceMotion: reduced), value: name)
                Circle().fill(.white.gradient).frame(width: 15, height: 15)
                    .shadow(color: .black.opacity(0.24), radius: 3, y: 2)
                Rectangle().fill(.white).frame(width: 2.5, height: 19)
                Circle().fill(.blue).frame(width: 11, height: 11)
                    .overlay(Circle().strokeBorder(.white, lineWidth: 1.5))
                    .background(Circle().fill(.blue.opacity(0.21)).frame(width: 30, height: 30))
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(SpectorPressStyle())
        .accessibilityHint(Text(verbatim: SpectorCopy.text("home.editPickup", locale: copyLocale)))
        .accessibilityIdentifier("home.pickup")
    }
}
