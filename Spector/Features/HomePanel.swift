import SwiftUI

/// One persistent scroll view at all detents. Revealing the sheet exposes the
/// second group without reconstructing the four leading buttons.
@MainActor
struct HomePanel: View {
    @ObservedObject var store: TripStore
    @ObservedObject var artwork: HomeArtwork
    let namespace: Namespace.ID
    let destination: (HomeCategory?) -> Void
    let plan: () -> Void
    let shortcut: (HomeShortcut, Bool) -> Void
    let quickRide: (RidePlace) -> Void
    @Environment(\.colorScheme) private var scheme
    @Environment(\.dynamicTypeSize) private var type
    @Environment(\.accessibilityReduceMotion) private var reduced
    @State private var deleting: HomeShortcut?
    @State private var introHeight: CGFloat = 144

    var body: some View {
        GeometryReader { bounds in
            let layout = HomeGridLayout(width: bounds.size.width, height: bounds.size.height,
                                        enlarged: type >= .xxLarge, header: introHeight)
            ScrollView {
                VStack(spacing: 0) {
                    VStack(spacing: 0) {
                        searchBar
                            .padding(.horizontal, 15)
                            .padding(.top, 26)
                        shortcutRow
                            .padding(.horizontal, 20)
                            .padding(.vertical, 10)
                    }
                    .onGeometryChange(for: CGFloat.self) { proxy in
                        proxy.size.height.rounded(.up)
                    } action: { value in
                        if value > 0 { introHeight = value }
                    }
                    if store.passengerConfigured {
                        Text("backend.sandbox").font(.caption.weight(.semibold))
                            .foregroundStyle(.secondary).padding(.top, 10)
                    } else {
                        catalog(layout).padding(.horizontal, HomeGridLayout.inset)
                    }
                    recent
                    if store.isDemo { DemoNotice().padding(.top, 18) }
                }
                .frame(maxWidth: .infinity, alignment: .top)
                .padding(.bottom, 20)
            }
            .clipped()
            .scrollIndicators(.hidden)
            .scrollBounceBehavior(.basedOnSize)
            .confirmationDialog("home.removeQuestion", isPresented: Binding(
                get: { deleting != nil }, set: { if !$0 { deleting = nil } }
            ), titleVisibility: .visible, presenting: deleting) { slot in
                Button("home.remove", role: .destructive) {
                    store.updateShortcut(slot, place: nil)
                    selectionHaptic()
                }
                Button("common.back", role: .cancel) {}
            }
        }
        .background(Color.spectorSurface)
    }

    private var searchBar: some View {
        HStack(spacing: 0) {
            Button { destination(nil) } label: {
                HStack(spacing: 12) {
                    Image(systemName: "magnifyingglass")
                        .font(.title3.weight(.medium)).accessibilityHidden(true)
                    Text("home.where").font(.title3.weight(.bold))
                        .multilineTextAlignment(.leading)
                        .fixedSize(horizontal: false, vertical: true)
                    Spacer(minLength: 0)
                }
                .padding(.leading, 18).padding(.trailing, 6).padding(.vertical, 9)
                .frame(minHeight: 54).contentShape(Rectangle())
            }
            .accessibilityIdentifier("booking.search")
            Rectangle().fill(.black.opacity(0.22)).frame(width: 1, height: 28)
                .accessibilityHidden(true)
            Button(action: plan) {
                Image(systemName: "calendar")
                    .font(.title3.weight(.semibold)).frame(width: 58, height: 54)
                    .contentShape(Rectangle())
            }
            .accessibilityLabel(Text("plan.title"))
            .accessibilityIdentifier("home.plans")
        }
        .buttonStyle(SpectorPressStyle())
        .foregroundStyle(Color.black)
        .background(scheme == .dark ? Color(white: 0.97) : Color(white: 0.935),
                    in: RoundedRectangle(cornerRadius: 28, style: .continuous))
    }

    private var shortcutRow: some View {
        let layout = type >= .xxLarge ? AnyLayout(VStackLayout(spacing: 5)) : AnyLayout(HStackLayout(spacing: 12))
        return layout {
            ForEach(HomeShortcut.allCases) { slot in
                shortcutButton(slot)
            }
        }
    }

    private func shortcutButton(_ slot: HomeShortcut) -> some View {
        let place = store.shortcuts[slot]
        let label = LocalizedStringKey(slot.titleKey)
        return Button {
            if store.shortcutReadFailed {
                Task { await store.loadShortcuts() }
            } else if let place {
                quickRide(place)
            } else {
                shortcut(slot, true)
            }
        } label: {
            HStack(spacing: 10) {
                Image(systemName: slot.icon)
                    .font(.system(size: 18, weight: .medium))
                    .frame(width: 39, height: 39)
                    .background(scheme == .dark ? Color(white: 0.14) : Color.spectorField, in: Circle())
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 1) {
                    Text(label).font(.headline.weight(.semibold))
                    if let place {
                        Text(verbatim: place.name).font(.caption).foregroundStyle(.secondary)
                            .lineLimit(type.isAccessibilitySize ? nil : 1)
                    }
                    if store.shortcutReadFailed {
                        Text("common.retry").font(.caption).foregroundStyle(.secondary)
                    }
                }
                Spacer(minLength: 0)
            }
            .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
            .multilineTextAlignment(.leading)
            .contentShape(Rectangle())
        }
        .buttonStyle(SpectorPressStyle())
        .accessibilityIdentifier("home.\(slot.rawValue)")
        .accessibilityHint(Text(LocalizedStringKey(store.shortcutReadFailed ? "common.retry" :
                                                (place == nil ? "home.saveAndUse" : "home.use"))))
        .contextMenu {
            if !store.shortcutReadFailed {
                Button { shortcut(slot, false) } label: { Label("home.edit", systemImage: "pencil") }
                if place != nil {
                    Button(role: .destructive) { deleting = slot } label: {
                        Label("home.remove", systemImage: "trash")
                    }
                }
            }
        }
    }

    private func catalog(_ layout: HomeGridLayout) -> some View {
        // Explicit rows keep stable, full-size tap targets, including while
        // .presentationContentInteraction hands a gesture back to the scroll view.
        VStack(spacing: HomeGridLayout.gap) {
            ForEach(0..<3, id: \.self) { row in
                let rail = layout.columns == 1
                    ? AnyLayout(VStackLayout(spacing: HomeGridLayout.gap))
                    : AnyLayout(HStackLayout(spacing: HomeGridLayout.gap))
                rail {
                    ForEach(HomeCategory.allCases.filter { $0.row == row }) { item in
                        Button {
                            destination(item)
                        } label: {
                            HomePhotoCard(item: item, image: artwork.images[item], height: layout.tileHeight)
                        }
                        .buttonStyle(HomeCardPressStyle())
                        .accessibilityLabel(Text(LocalizedStringKey(item.titleKey)))
                        .accessibilityHint(Text(LocalizedStringKey(item == .airport ? "address.airportTitle" : "home.choosePlace")))
                        .accessibilityIdentifier("home.card.\(item.identifier)")
                        .homeSource(item, in: namespace, reduced: reduced)
                    }
                }
            }
        }
    }

    @ViewBuilder private var recent: some View {
        let results = store.recentPlaces.filter { $0.point != store.draft.pickup.point }.prefix(4)
        if !results.isEmpty {
            VStack(alignment: .leading, spacing: 8) {
                Text("booking.recentPlaces").font(.headline).accessibilityAddTraits(.isHeader)
                ForEach(Array(results), id: \.point) { place in
                    Button { quickRide(place) } label: {
                        HStack(spacing: 12) {
                            Image(systemName: "clock.arrow.circlepath").foregroundStyle(.secondary)
                                .frame(width: 28)
                            VStack(alignment: .leading, spacing: 2) {
                                Text(verbatim: place.name).font(.body.weight(.medium))
                                if !place.detail.isEmpty {
                                    Text(verbatim: place.detail).font(.footnote).foregroundStyle(.secondary)
                                }
                            }
                            Spacer(minLength: 4)
                            Image(systemName: "chevron.forward").font(.footnote).foregroundStyle(.tertiary)
                        }
                        .multilineTextAlignment(.leading)
                        .padding(.vertical, 5).frame(minHeight: 48).contentShape(Rectangle())
                    }
                    .buttonStyle(SpectorPressStyle())
                }
            }.padding(.horizontal, 20).padding(.top, 22)
        }
    }
}

private struct HomePhotoCard: View {
    let item: HomeCategory
    let image: UIImage?
    let height: CGFloat
    @Environment(\.dynamicTypeSize) private var type
    @Environment(\.colorSchemeContrast) private var contrast
    @Environment(\.layoutDirection) private var direction
    @Environment(\.accessibilityReduceMotion) private var reduced
    @ScaledMetric(relativeTo: .title3) private var titleSize: CGFloat = 20
    private let shape = RoundedRectangle(cornerRadius: 24, style: .continuous)

    var body: some View {
        Text(LocalizedStringKey(item.titleKey))
            .font(.system(size: titleSize, weight: .semibold, design: .default))
            .lineLimit(type.isAccessibilitySize ? nil : 2)
            .minimumScaleFactor(type.isAccessibilitySize ? 1 : 0.85)
            .multilineTextAlignment(.leading)
            .foregroundStyle(.white)
            .shadow(color: .black.opacity(0.22), radius: 3, y: 1)
            .padding(.horizontal, 16).padding(.vertical, 13)
            .frame(minWidth: 0, maxWidth: .infinity, minHeight: height, alignment: .topLeading)
            .background {
                GeometryReader { proxy in
                    ZStack {
                        item.baseColor
                        if let image {
                            Image(uiImage: image).resizable().scaledToFill()
                                .frame(width: proxy.size.width, height: proxy.size.height, alignment: .center)
                                .scaleEffect(x: direction == .rightToLeft ? -1 : 1, y: 1)
                                .transition(.opacity)
                        }
                        LinearGradient(stops: [
                            .init(color: .black.opacity(contrast == .increased ? 0.64 : 0.22), location: 0),
                            .init(color: .black.opacity(type.isAccessibilitySize ? 0.24 : 0.03), location: 0.47),
                            .init(color: .clear, location: 1)
                        ], startPoint: .top, endPoint: .bottom)
                    }
                    .frame(width: proxy.size.width, height: proxy.size.height)
                }
                .animation(SpectorMotion.reveal(reduceMotion: reduced), value: image != nil)
                .accessibilityHidden(true)
            }
            .clipShape(shape)
            .contentShape(shape)
    }
}
