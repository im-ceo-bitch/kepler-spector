import SwiftUI
import UIKit

extension Color {
    static let spectorSurface = Color(uiColor: .systemBackground)
    static let spectorField = Color(uiColor: .secondarySystemBackground)
    static let spectorLine = Color(uiColor: .separator).opacity(0.32)
    static let spectorSecondary = Color(uiColor: .secondaryLabel)
    static let spectorGreen = Color(uiColor: UIColor { $0.userInterfaceStyle == .dark ? UIColor(red: 0.56, green: 0.84, blue: 0.68, alpha: 1) : UIColor(red: 0.17, green: 0.43, blue: 0.32, alpha: 1) })
}

struct SpectorPrimaryButton: View {
    let title: LocalizedStringKey
    var detail: String? = nil
    var busy = false
    var enabled = true
    let action: () -> Void
    @Environment(\.colorScheme) private var scheme
    @Environment(\.dynamicTypeSize) private var dynamicType
    var body: some View {
        Button(action: action) {
            Group {
                if dynamicType >= .xxLarge {
                    VStack(spacing: 5) {
                        buttonTitle
                        if let detail { Text(verbatim: detail).font(.headline.monospacedDigit()) }
                    }
                } else {
                    HStack(spacing: 10) {
                        buttonTitle
                        if let detail { Spacer(minLength: 8); Text(verbatim: detail).font(.headline.monospacedDigit()) }
                    }
                }
            }
            .foregroundStyle(scheme == .dark ? Color.black : Color.white)
            .padding(.horizontal, 18).padding(.vertical, 15)
            .frame(maxWidth: .infinity, minHeight: 54)
            .background(scheme == .dark ? Color.white : Color.black, in: Capsule())
            .opacity(enabled && !busy ? 1 : 0.48)
        }
        .buttonStyle(SpectorPressStyle())
        .disabled(!enabled || busy)
        .accessibilityValue(busy ? Text("common.loading") : Text(verbatim: detail ?? ""))
    }

    private var buttonTitle: some View {
        Text(title).font(.headline)
            .multilineTextAlignment(.center)
            .opacity(busy ? 0 : 1)
            .overlay {
                if busy {
                    ProgressView().tint(scheme == .dark ? .black : .white)
                        .accessibilityHidden(true)
                }
            }
    }
}

/// Liquid Glass is reserved for the map's floating navigation controls.
struct MapRoundButton: View {
    let icon: String
    let label: LocalizedStringKey
    var initials: String? = nil
    var avatar: UIImage? = nil
    let action: () -> Void
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency

    var body: some View {
        Button(action: action) {
            surface
        }
        .buttonStyle(.plain)
        .accessibilityLabel(Text(label))
    }

    private var glyph: some View {
        Group {
            if let avatar {
                Image(uiImage: avatar)
                    .resizable().scaledToFill()
                    .frame(width: 38, height: 38).clipShape(Circle())
            } else if let initials {
                Text(verbatim: initials).font(.system(size: 17, weight: .semibold))
                    .lineLimit(1).minimumScaleFactor(0.6)
            } else {
                Image(systemName: icon).font(.system(size: 19, weight: .semibold))
            }
        }
        .frame(width: 46, height: 46)
        .foregroundStyle(Color.primary)
        .contentShape(Circle())
    }

    @ViewBuilder private var surface: some View {
        if reduceTransparency {
            glyph.background(Color.spectorSurface, in: Circle())
        } else {
            #if compiler(>=6.2)
            if #available(iOS 26.0, *) {
                glyph.glassEffect(.regular.interactive(), in: Circle())
            } else {
                fallback
            }
            #else
            fallback
            #endif
        }
    }

    private var fallback: some View {
        glyph.background(.regularMaterial, in: Circle())
            .overlay(Circle().strokeBorder(Color.spectorLine, lineWidth: 0.6))
    }
}

/// Containers opt in only where adjacent glass controls can render together.
struct MapGlassControls<Content: View>: View {
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    private let content: Content
    init(@ViewBuilder content: () -> Content) { self.content = content() }

    @ViewBuilder var body: some View {
        #if compiler(>=6.2)
        if #available(iOS 26.0, *), !reduceTransparency {
            GlassEffectContainer(spacing: 8) { content }
        } else {
            content
        }
        #else
        content
        #endif
    }
}

struct SpectorBrand: View {
    var body: some View {
        SpectorWordmark(width: 126)
            .frame(minHeight: 46, alignment: .leading)
    }
}

struct SectionRow: View {
    let icon: String
    let title: LocalizedStringKey
    var value: String? = nil
    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: icon).font(.system(size: 17, weight: .medium)).frame(width: 30)
            Text(title)
            Spacer()
            if let value { Text(verbatim: value).foregroundStyle(.secondary).font(.subheadline).lineLimit(1) }
        }
        .frame(minHeight: 36)
    }
}

struct DemoNotice: View {
    var body: some View {
        HStack(spacing: 6) {
            Image(systemName: "flask").font(.caption.weight(.semibold))
            Text("demo.notice").font(.caption.weight(.medium))
        }
        .foregroundStyle(.secondary)
        .accessibilityElement(children: .combine)
    }
}

@MainActor
func selectionHaptic() {
    RideFeedback.changed()
}
