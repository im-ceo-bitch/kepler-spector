import SwiftUI
import UIKit

/// Shared, native trip card. Opaque surfaces and consistent radii intentionally
/// match the passenger home and settings design; only map controls use glass.
struct TripCard<Content: View>: View {
    var radius: CGFloat = SpectorDesign.Radius.card
    var inset: CGFloat = SpectorDesign.Space.md
    private let content: Content

    init(radius: CGFloat = SpectorDesign.Radius.card, inset: CGFloat = SpectorDesign.Space.md,
         @ViewBuilder content: () -> Content) {
        self.radius = radius
        self.inset = inset
        self.content = content()
    }
    var body: some View {
        content
            .padding(inset)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Color.spectorField, in: SpectorDesign.card(radius))
            .overlay {
                SpectorDesign.card(radius).strokeBorder(Color.spectorLine.opacity(0.75), lineWidth: 0.75)
                    .allowsHitTesting(false)
            }
    }
}

struct TripSectionTitle: View {
    let title: String
    @Environment(\.locale) private var locale
    var body: some View {
        Text(verbatim: SpectorCopy.text(title, locale: locale))
            .font(.headline.weight(.semibold))
            .accessibilityAddTraits(.isHeader)
    }
}

/// Common address hierarchy for editing, review and in-ride route summary.
/// The rail is drawn behind the markers rather than taking layout space.
struct TripRouteRow: View {
    let label: String
    let place: RidePlace?
    let placeholder: String
    let icon: String
    var continues = false
    var editable = false
    var showDirections = true
    @Environment(\.locale) private var locale
    @Environment(\.dynamicTypeSize) private var type

    var body: some View {
        HStack(alignment: .top, spacing: SpectorDesign.Space.sm) {
            Image(systemName: icon)
                .font(.system(size: 15, weight: .semibold))
                .foregroundStyle(Color.primary)
                .frame(width: 34, height: 34)
                .background(Color.spectorSurface, in: Circle())
                .overlay { Circle().strokeBorder(Color.spectorLine, lineWidth: 0.8) }
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 3) {
                Text(verbatim: SpectorCopy.text(label, locale: locale))
                    .font(.caption.weight(.medium)).foregroundStyle(.secondary)
                Text(verbatim: place?.name ?? SpectorCopy.text(placeholder, locale: locale))
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(place == nil ? Color.secondary : Color.primary)
                    .fixedSize(horizontal: false, vertical: true)
                if let place, let stop = place.directedStop {
                    // Legacy detail strings can contain a side in the old
                    // language. Never replay those as current instructions.
                    if showDirections && stop.confirmable { TaxiStopEvidence(place: place) }
                } else if let place, !place.detail.isEmpty, place.detail != place.name {
                    Text(verbatim: place.detail)
                        .font(.caption).foregroundStyle(.secondary)
                        .lineLimit(editable && !type.isAccessibilitySize ? 2 : nil)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            Spacer(minLength: 0)
            if editable {
                Image(systemName: "chevron.forward").font(.caption.weight(.semibold))
                    .foregroundStyle(.tertiary).padding(.top, 10).accessibilityHidden(true)
            }
        }
        .padding(.vertical, 7)
        .frame(maxWidth: .infinity, minHeight: 48, alignment: .leading)
        .background(alignment: .leading) {
            if continues {
                VStack(spacing: 0) {
                    Color.clear.frame(height: 38)
                    Rectangle().fill(Color.spectorLine).frame(width: 2)
                }
                .frame(width: 34)
                .padding(.bottom, -8)
                .accessibilityHidden(true)
            }
        }
        .multilineTextAlignment(.leading)
        .contentShape(Rectangle())
        .accessibilityElement(children: .combine)
    }
}

struct TripReadOnlyRoute: View {
    let draft: TripDraft
    var showDirections = false
    var body: some View {
        VStack(spacing: 0) {
            TripRouteRow(label: "address.pickup", place: draft.pickup, placeholder: "backend.pickupRequired",
                         icon: "circle.inset.filled", continues: !draft.stops.isEmpty || draft.destination != nil,
                         showDirections: showDirections)
            ForEach(Array(draft.stops.enumerated()), id: \.offset) { index, place in
                TripRouteRow(label: "address.stop", place: place, placeholder: "address.stop",
                             icon: "\(index + 1).circle.fill",
                             continues: index < draft.stops.count - 1 || draft.destination != nil)
            }
            if let destination = draft.destination {
                TripRouteRow(label: "address.destination", place: destination, placeholder: "address.chooseDestination",
                             icon: "flag.fill", showDirections: showDirections)
            }
        }
    }
}

/// Price and metadata remain readable without relying on the button label.
/// The price value comes from the reviewed quote, never a derived estimate.
struct TripAmountRow: View {
    let title: String
    let amount: Money
    var invalid = false
    var prominent = false
    @Environment(\.locale) private var locale

    var body: some View {
        ViewThatFits(in: .horizontal) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                titleView.fixedSize()
                Spacer(minLength: 8)
                amountView.fixedSize()
            }
            VStack(alignment: .leading, spacing: 4) { titleView; amountView }
        }
        .accessibilityElement(children: .combine)
    }
    private var titleView: some View {
        Text(verbatim: SpectorCopy.text(title, locale: locale))
            .font(.subheadline.weight(.medium)).foregroundStyle(.secondary)
    }
    private var amountView: some View {
        Text(verbatim: amount.display)
            .font(prominent ? .title.bold() : .headline.weight(.semibold))
            .monospacedDigit()
            .strikethrough(invalid)
            .foregroundStyle(invalid ? Color.secondary : Color.primary)
            .contentTransition(.numericText())
    }
}

struct TripInlineNotice: View {
    let title: String
    var symbol = "info.circle"
    var warning = false
    @Environment(\.locale) private var locale
    var body: some View {
        HStack(alignment: .top, spacing: 7) {
            Image(systemName: symbol).font(.footnote.weight(.semibold)).accessibilityHidden(true)
            Text(verbatim: SpectorCopy.text(title, locale: locale))
                .font(.footnote)
                .fixedSize(horizontal: false, vertical: true)
        }
        .foregroundStyle(warning ? Color(uiColor: .systemRed) : Color.secondary)
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .combine)
    }
}

/// Secondary actions share the same native capsule silhouette, and are still
/// normal Buttons/ShareLink controls with at least a 44-point target.
struct TripCapsuleLabel: View {
    let title: String
    let symbol: String
    @Environment(\.locale) private var locale
    var body: some View {
        Label(SpectorCopy.text(title, locale: locale), systemImage: symbol)
            .font(.subheadline.weight(.semibold))
            .multilineTextAlignment(.center)
            .foregroundStyle(.primary)
            .padding(.horizontal, SpectorDesign.Space.sm)
            .padding(.vertical, 10)
            .frame(maxWidth: .infinity, minHeight: 48)
            .background(Color.spectorField, in: Capsule())
            .overlay { Capsule().strokeBorder(Color.spectorLine, lineWidth: 0.8) }
            .contentShape(Capsule())
    }
}
