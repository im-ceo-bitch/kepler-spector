import SwiftUI

/// The same home surface is used with an operator session and with the
/// on-device address book. Browsing never constructs a demo TripStore.
@MainActor
protocol PassengerHomeData: ObservableObject {
    var isConnected: Bool { get }
    var isDemo: Bool { get }
    var supportedFares: [FareClass] { get }
    var shortcuts: ShortcutBook { get }
    var shortcutReadFailed: Bool { get }
    var recentPlaces: [RidePlace] { get }
    var pickupOnHome: GeoPoint? { get }
    func loadShortcuts() async
    func updateShortcut(_ slot: HomeShortcut, place: RidePlace?)
}

extension TripStore: PassengerHomeData {
    var pickupOnHome: GeoPoint? { pickupConfirmed ? draft.pickup.point : nil }
}

/// One persistent scroll view at all detents. Revealing the sheet exposes the
/// second group without reconstructing the four leading buttons.
@MainActor
struct HomePanel<Model: PassengerHomeData>: View {
    @ObservedObject var store: Model
    @ObservedObject var artwork: HomeArtwork
    let namespace: Namespace.ID
    let destination: (HomeCategory?) -> Void
    let navigator: () -> Void
    let plan: () -> Void
    let shortcut: (HomeShortcut, Bool) -> Void
    let quickRide: (RidePlace) -> Void
    @Environment(\.dynamicTypeSize) private var type
    @Environment(\.locale) private var locale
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
                            .padding(.horizontal, HomeGridLayout.inset)
                            .padding(.top, SpectorDesign.Space.lg)
                        shortcutRow
                            .padding(.horizontal, HomeGridLayout.inset)
                            .padding(.vertical, SpectorDesign.Space.xs)
                    }
                    .onGeometryChange(for: CGFloat.self) { proxy in
                        proxy.size.height.rounded(.up)
                    } action: { value in
                        if value > 0 { introHeight = value }
                    }
                    catalog(layout)
                        .padding(.horizontal, HomeGridLayout.inset)
                    Button { destination(.airport) } label: {
                        Label(SpectorCopy.text("home.category.airport", locale: locale), systemImage: "airplane")
                            .font(.subheadline.weight(.semibold)).frame(maxWidth: .infinity, minHeight: 46)
                            .background(Color.spectorField, in: Capsule())
                    }
                    .buttonStyle(SpectorPressStyle())
                    .accessibilityIdentifier("home.card.airport")
                    .homeSource(.airport, in: namespace, reduced: reduced)
                    .padding(.horizontal, HomeGridLayout.inset).padding(.top, HomeGridLayout.gap)
                    recent
                    if store.isDemo || store.isConnected {
                        DemoNotice(connected: store.isConnected).padding(.top, 18)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .top)
                .padding(.bottom, 20)
            }
            .clipped()
            .scrollIndicators(.hidden)
            .scrollBounceBehavior(.basedOnSize)
            .confirmationDialog(SpectorCopy.text("home.removeQuestion", locale: locale), isPresented: Binding(
                get: { deleting != nil }, set: { if !$0 { deleting = nil } }
            ), titleVisibility: .visible, presenting: deleting) { slot in
                Button(SpectorCopy.text("home.remove", locale: locale), role: .destructive) {
                    store.updateShortcut(slot, place: nil)
                    selectionHaptic()
                }
                Button(SpectorCopy.text("common.back", locale: locale), role: .cancel) {}
            }
        }
        .background(Color.spectorSurface)
    }

    private var searchBar: some View {
        HStack(spacing: SpectorDesign.Space.xs) {
            Button { destination(nil) } label: {
                HStack(spacing: SpectorDesign.Space.sm) {
                    Image(systemName: "magnifyingglass")
                        .font(.title3.weight(.medium))
                        .accessibilityHidden(true)
                    Text(verbatim: SpectorCopy.text("home.where", locale: locale))
                        .font(.title3.weight(.semibold))
                        .multilineTextAlignment(.leading)
                        .fixedSize(horizontal: false, vertical: true)
                    Spacer(minLength: 0)
                }
                .padding(.horizontal, SpectorDesign.Size.controlInset)
                .padding(.vertical, SpectorDesign.Space.xs)
                .frame(maxWidth: .infinity, minHeight: SpectorDesign.Size.primary)
                .background(Color.spectorField, in: Capsule())
                .overlay { Capsule().strokeBorder(Color.spectorLine, lineWidth: 0.7).allowsHitTesting(false) }
                .contentShape(Capsule())
            }
            .buttonStyle(SpectorPressStyle())
            .accessibilityIdentifier("booking.search")
            if store.isDemo {
            Button(action: plan) {
                Image(systemName: "calendar")
                    .font(.title3.weight(.semibold))
                    .frame(width: SpectorDesign.Size.primary, height: SpectorDesign.Size.primary)
                    .background(Color.spectorField, in: Circle())
                    .overlay { Circle().strokeBorder(Color.spectorLine, lineWidth: 0.7).allowsHitTesting(false) }
                    .contentShape(Circle())
            }
            .buttonStyle(SpectorPressStyle())
            .accessibilityLabel(Text(verbatim: SpectorCopy.text("plan.title", locale: locale)))
            .accessibilityIdentifier("home.plans")
            }
        }
        .foregroundStyle(Color.primary)
    }

    private var shortcutRow: some View {
        let layout = type >= .xxLarge ? AnyLayout(VStackLayout(spacing: SpectorDesign.Space.xs)) : AnyLayout(HStackLayout(spacing: HomeGridLayout.gap))
        return layout {
            ForEach(HomeShortcut.allCases) { slot in
                shortcutButton(slot)
            }
        }
    }

    private func shortcutButton(_ slot: HomeShortcut) -> some View {
        let place = store.shortcuts[slot]
        let label = SpectorCopy.text(slot.titleKey, locale: locale)
        return Button {
            if store.shortcutReadFailed {
                Task { await store.loadShortcuts() }
            } else if let place {
                quickRide(place)
            } else {
                shortcut(slot, true)
            }
        } label: {
            HStack(spacing: SpectorDesign.Space.xs) {
                Image(systemName: slot.icon)
                    .font(.system(size: 18, weight: .medium))
                    .frame(width: 34, height: 34)
                    .background(Color.spectorSurface, in: Circle())
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 1) {
                    Text(verbatim: label).font(.headline.weight(.semibold))
                    if let place {
                        Text(verbatim: place.name).font(.caption).foregroundStyle(.secondary)
                            .lineLimit(type.isAccessibilitySize ? nil : 1)
                    }
                    if store.shortcutReadFailed {
                        Text(verbatim: SpectorCopy.text("common.retry", locale: locale)).font(.caption).foregroundStyle(.secondary)
                    }
                }
                Spacer(minLength: 0)
            }
            .padding(.horizontal, SpectorDesign.Space.xs)
            .frame(maxWidth: .infinity, minHeight: 48, alignment: .leading)
            .background(Color.spectorField, in: Capsule())
            .multilineTextAlignment(.leading)
            .contentShape(Capsule())
        }
        .buttonStyle(SpectorPressStyle())
        .accessibilityIdentifier("home.\(slot.rawValue)")
        .accessibilityHint(Text(verbatim: SpectorCopy.text(store.shortcutReadFailed ? "common.retry" :
                                                (place == nil ? "home.saveAndUse" : "home.use"), locale: locale)))
        .contextMenu {
            if !store.shortcutReadFailed {
                Button { shortcut(slot, false) } label: { Label(SpectorCopy.text("home.edit", locale: locale), systemImage: "pencil") }
                if place != nil {
                    Button(role: .destructive) { deleting = slot } label: {
                        Label(SpectorCopy.text("home.remove", locale: locale), systemImage: "trash")
                    }
                }
            }
        }
    }

    // Rows are built after applying the operator's fare list. Navigator
    // owns its own identity, even when one of the first three fares is absent.
    private enum Tile: Hashable {
        case fare(HomeCategory)
        case navigator
    }

    private var tiles: [Tile] {
        let available = store.supportedFares
        var result = HomeCategory.allCases.compactMap { item -> Tile? in
            guard let fare = item.fare, available.contains(fare) else { return nil }
            return .fare(item)
        }
        result.insert(.navigator, at: min(3, result.count))
        return result
    }

    private func catalog(_ layout: HomeGridLayout) -> some View {
        let entries = tiles
        let columns = layout.columns
        let count = (entries.count + columns - 1) / columns
        return VStack(spacing: HomeGridLayout.gap) {
            ForEach(0..<count, id: \.self) { row in
                let start = row * columns
                HStack(spacing: HomeGridLayout.gap) {
                    ForEach(entries.dropFirst(start).prefix(columns), id: \.self) { tile in
                        switch tile {
                        case .navigator:
                            Button {
                                RideFeedback.changed()
                                navigator()
                            } label: {
                                HomePhotoCard(item: nil, image: artwork.navigator, height: layout.tileHeight)
                            }
                            .buttonStyle(HomeCardPressStyle())
                            .accessibilityLabel(Text(verbatim: SpectorCopy.text("home.navigator", locale: locale)))
                            .accessibilityHint(Text(verbatim: SpectorCopy.text("atlas.open", locale: locale)))
                            .accessibilityIdentifier("home.card.navigator")
                            .navigatorSource(in: namespace, reduced: reduced)
                        case .fare(let item):
                            Button {
                                destination(item)
                            } label: {
                                HomePhotoCard(item: item, image: artwork.images[item], height: layout.tileHeight)
                            }
                            .buttonStyle(HomeCardPressStyle())
                            .accessibilityLabel(Text(verbatim: SpectorCopy.text(item.titleKey, locale: locale)))
                            .accessibilityHint(Text(verbatim: SpectorCopy.text("home.choosePlace", locale: locale)))
                            .accessibilityIdentifier("home.card.\(item.identifier)")
                            .homeSource(item, in: namespace, reduced: reduced)
                        }
                    }
                }
            }
        }
    }

    @ViewBuilder private var recent: some View {
        let results = Array(store.recentPlaces.filter { $0.point != store.pickupOnHome }.prefix(4))
        if !results.isEmpty {
            VStack(alignment: .leading, spacing: SpectorDesign.Space.xs) {
                Text(verbatim: SpectorCopy.text("booking.recentPlaces", locale: locale))
                    .font(.headline).accessibilityAddTraits(.isHeader)
                    .padding(.horizontal, SpectorDesign.Space.xs)
                SpectorSurfaceCard {
                    VStack(spacing: 0) {
                        ForEach(results, id: \.point) { place in
                            Button { quickRide(place) } label: {
                                SpectorPlaceRow(icon: "clock.arrow.circlepath", title: place.name, detail: place.detail)
                            }
                            .buttonStyle(SpectorPressStyle())
                            if place.point != results.last?.point {
                                Divider().padding(.leading, 70)
                            }
                        }
                    }
                }
            }
            .padding(.horizontal, HomeGridLayout.inset)
            .padding(.top, SpectorDesign.Space.lg)
        }
    }
}

private struct HomePhotoCard: View {
    let item: HomeCategory?
    let image: UIImage?
    let height: CGFloat
    @Environment(\.dynamicTypeSize) private var type
    @Environment(\.locale) private var locale
    @Environment(\.colorSchemeContrast) private var contrast
    @Environment(\.accessibilityReduceMotion) private var reduced
    @ScaledMetric(relativeTo: .title3) private var titleSize: CGFloat = 20
    private let shape = SpectorDesign.card(SpectorDesign.Radius.card)

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 5) {
            if item == nil {
                Image(systemName: "location.fill").font(.system(size: titleSize * 0.75))
                    .accessibilityHidden(true)
            }
            Text(verbatim: SpectorCopy.text(item?.titleKey ?? "home.navigator", locale: locale))
        }
            .font(.system(size: titleSize, weight: .semibold, design: .default))
            .lineLimit(type.isAccessibilitySize ? nil : 2)
            .minimumScaleFactor(type.isAccessibilitySize ? 1 : 0.85)
            .multilineTextAlignment(.leading)
            .foregroundStyle(.white)
            .shadow(color: .black.opacity(0.22), radius: 3, y: 1)
            .padding(.horizontal, SpectorDesign.Space.md).padding(.vertical, SpectorDesign.Space.sm)
            .frame(minWidth: 0, maxWidth: .infinity, minHeight: height, alignment: .topLeading)
            .background {
                GeometryReader { proxy in
                    ZStack {
                        item?.baseColor ?? Color(red: 0.045, green: 0.075, blue: 0.16)
                        if let image {
                            Image(uiImage: image).resizable().scaledToFill()
                                .frame(width: proxy.size.width, height: proxy.size.height, alignment: .center)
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
