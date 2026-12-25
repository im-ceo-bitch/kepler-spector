import SwiftUI
import UIKit

/// Shared shape, spacing and touch geometry for passenger surfaces.
/// Real city-map symbols intentionally use a smaller radius than content cards.
enum SpectorDesign {
    enum Radius {
        static let mapGlyph: CGFloat = 10
        static let artwork: CGFloat = 16
        static let compact: CGFloat = 28
        static let card: CGFloat = 36
        static let hero: CGFloat = 42
        static let sheet: CGFloat = 36
    }
    enum Space {
        static let xs: CGFloat = 8
        static let sm: CGFloat = 12
        static let md: CGFloat = 16
        static let page: CGFloat = 18
        static let lg: CGFloat = 22
    }
    enum Size {
        static let tap: CGFloat = 44
        static let primary: CGFloat = 56
        static let controlInset: CGFloat = 18
        static let verticalInset: CGFloat = 12
    }
    static func card(_ radius: CGFloat = Radius.card) -> RoundedRectangle {
        RoundedRectangle(cornerRadius: radius, style: .continuous)
    }
}

extension Color {
    static let spectorSurface = Color(uiColor: .systemBackground)
    static let spectorPage = Color(uiColor: .systemGroupedBackground)
    static let spectorCard = Color(uiColor: .secondarySystemGroupedBackground)
    static let spectorField = Color(uiColor: .secondarySystemBackground)
    static let spectorLine = Color(uiColor: .separator).opacity(0.32)
    static let spectorSecondary = Color(uiColor: .secondaryLabel)
    static let spectorGreen = Color(uiColor: UIColor { $0.userInterfaceStyle == .dark ? UIColor(red: 0.56, green: 0.84, blue: 0.68, alpha: 1) : UIColor(red: 0.17, green: 0.43, blue: 0.32, alpha: 1) })
}

/// A reusable group surface for passenger pages. The border is deliberately
/// subtle; each row remains a normal SwiftUI Button with its own hit target.
struct SpectorSurfaceCard<Content: View>: View {
    private let content: Content

    init(@ViewBuilder content: () -> Content) { self.content = content() }

    var body: some View {
        content
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Color.spectorCard, in: SpectorDesign.card())
            .overlay { SpectorDesign.card().strokeBorder(Color.spectorLine.opacity(0.65), lineWidth: 0.7).allowsHitTesting(false) }
    }
}

/// Consistent icon + two-line hierarchy for map actions, places and recent
/// addresses. Titles are already resolved strings; user/map data stays verbatim.
struct SpectorPlaceRow: View {
    let icon: String
    let title: String
    var detail: String? = nil
    var loading = false
    var destructive = false
    var chevron = true

    var body: some View {
        HStack(spacing: SpectorDesign.Space.sm) {
            Image(systemName: icon)
                .font(.system(size: 18, weight: .medium))
                .foregroundStyle(destructive ? Color(uiColor: .systemRed) : Color.primary)
                .frame(width: 42, height: 42)
                .background(Color.spectorField, in: Circle())
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 3) {
                Text(verbatim: title)
                    .font(.body.weight(.medium))
                    .foregroundStyle(destructive ? Color(uiColor: .systemRed) : Color.primary)
                    .fixedSize(horizontal: false, vertical: true)
                if let detail, !detail.isEmpty {
                    Text(verbatim: detail)
                        .font(.subheadline).foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            Spacer(minLength: 0)
            if loading {
                ProgressView().controlSize(.small)
            } else if chevron {
                Image(systemName: "chevron.forward")
                    .font(.footnote.weight(.semibold))
                    .foregroundStyle(.tertiary)
                    .accessibilityHidden(true)
            }
        }
        .multilineTextAlignment(.leading)
        .padding(.horizontal, SpectorDesign.Space.md)
        .padding(.vertical, SpectorDesign.Space.xs)
        .frame(maxWidth: .infinity, minHeight: 60, alignment: .leading)
        .contentShape(Rectangle())
    }
}

struct SpectorPrimaryButton: View {
    let title: String
    var detail: String? = nil
    var busy = false
    var enabled = true
    let action: () -> Void
    @Environment(\.colorScheme) private var scheme
    @Environment(\.dynamicTypeSize) private var dynamicType
    @Environment(\.locale) private var locale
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
            .padding(.horizontal, SpectorDesign.Size.controlInset).padding(.vertical, SpectorDesign.Size.verticalInset)
            .frame(maxWidth: .infinity, minHeight: SpectorDesign.Size.primary)
            .background(scheme == .dark ? Color.white : Color.black, in: Capsule())
            .opacity(enabled && !busy ? 1 : 0.48)
        }
        .buttonStyle(SpectorPressStyle()).disabled(!enabled || busy)
    }

    private var buttonTitle: some View {
        Text(verbatim: SpectorCopy.text(title, locale: locale)).font(.headline)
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

/// Secondary destructive action: visually clear, distinct from the primary CTA,
/// and still protected by the caller's explicit confirmation.
struct SpectorDestructiveButton: View {
    let title: String
    var enabled = true
    var busy = false
    let action: () -> Void
    @Environment(\.locale) private var locale

    var body: some View {
        Button(role: .destructive, action: action) {
            Text(verbatim: SpectorCopy.text(title, locale: locale))
                .font(.headline)
                .multilineTextAlignment(.center)
                .foregroundStyle(Color(uiColor: .systemRed))
                .opacity(busy ? 0 : 1)
                .padding(.horizontal, SpectorDesign.Size.controlInset)
                .padding(.vertical, SpectorDesign.Size.verticalInset)
                .frame(maxWidth: .infinity, minHeight: SpectorDesign.Size.primary)
                .background(Color(uiColor: .systemRed).opacity(0.09), in: Capsule())
                .overlay { Capsule().strokeBorder(Color(uiColor: .systemRed).opacity(0.28), lineWidth: 1) }
                .contentShape(Capsule())
                .opacity(enabled && !busy ? 1 : 0.65)
                .overlay {
                    if busy { ProgressView().tint(Color(uiColor: .systemRed)).accessibilityHidden(true) }
                }
        }
        .buttonStyle(SpectorPressStyle())
        .disabled(!enabled || busy)
        .accessibilityLabel(Text(verbatim: SpectorCopy.text(title, locale: locale)))
    }
}

/// Liquid Glass is reserved for the map's floating navigation controls.
struct MapRoundButton: View {
    let icon: String
    let label: String
    var initials: String? = nil
    var avatar: UIImage? = nil
    let action: () -> Void
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.locale) private var locale

    var body: some View {
        Button(action: action) {
            surface
        }
        .buttonStyle(.plain)
        .accessibilityLabel(Text(verbatim: SpectorCopy.text(label, locale: locale)))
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
    let title: String
    var value: String? = nil
    @Environment(\.locale) private var locale
    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: icon).font(.system(size: 17, weight: .medium)).frame(width: 30)
            Text(verbatim: SpectorCopy.text(title, locale: locale))
            Spacer()
            if let value { Text(verbatim: value).foregroundStyle(.secondary).font(.subheadline).lineLimit(1) }
        }
        .frame(minHeight: 36)
    }
}

struct DemoNotice: View {
    var connected = false
    @Environment(\.locale) private var locale
    var body: some View {
        HStack(spacing: 6) {
            Image(systemName: "flask").font(.caption.weight(.semibold))
            Text(verbatim: SpectorCopy.text(connected ? "backend.sandboxNotice" : "demo.notice", locale: locale)).font(.caption.weight(.medium))
        }
        .foregroundStyle(.secondary)
        .accessibilityElement(children: .combine)
    }
}

@MainActor
func selectionHaptic() {
    RideFeedback.changed()
}
