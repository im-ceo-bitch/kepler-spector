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
    var body: some View {
        Button(action: action) {
            HStack(spacing: 10) {
                if busy { ProgressView().tint(scheme == .dark ? .black : .white) }
                Text(title).font(.headline)
                if let detail { Spacer(minLength: 8); Text(verbatim: detail).font(.headline.monospacedDigit()) }
            }
            .foregroundStyle(scheme == .dark ? Color.black : Color.white)
            .padding(.horizontal, 18).padding(.vertical, 15)
            .frame(maxWidth: .infinity, minHeight: 54)
            .background(scheme == .dark ? Color.white : Color.black, in: Capsule())
            .opacity(enabled && !busy ? 1 : 0.48)
        }
        .buttonStyle(.plain).disabled(!enabled || busy)
    }
}

struct MapRoundButton: View {
    let icon: String
    let label: LocalizedStringKey
    let action: () -> Void
    var body: some View {
        Button(action: action) {
            Image(systemName: icon).font(.system(size: 19, weight: .semibold))
                .frame(width: 46, height: 46)
                .background(.regularMaterial, in: Circle())
                .overlay(Circle().strokeBorder(.white.opacity(0.16)))
        }
        .buttonStyle(.plain).accessibilityLabel(Text(label))
    }
}

struct SpectorBrand: View {
    var body: some View {
        HStack(spacing: 8) {
            Image("SpectorMark").resizable().scaledToFit().frame(width: 34, height: 34)
                .clipShape(RoundedRectangle(cornerRadius: 10))
                .accessibilityHidden(true)
            Text(verbatim: "SPECTOR").font(.system(.subheadline, design: .default, weight: .bold)).tracking(2.1)
        }
        .padding(.leading, 5).padding(.trailing, 13).padding(.vertical, 5)
        .background(.regularMaterial, in: Capsule())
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

func selectionHaptic() { UISelectionFeedbackGenerator().selectionChanged() }
