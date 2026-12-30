import SwiftUI
import UIKit
import UniformTypeIdentifiers

/// The title in the top bar and the title in the reader use the same map
/// language. Only the surrounding UI follows the interface locale.
struct AtlasCardTitle {
    let names: [String]
    let nickname: String?
    let category: String
    let region: String
    let language: String
    let expanded: Bool
    let reading: AtlasCardHistory.Reading

    var name: String { nickname ?? names.first ?? category }
    var secondary: String { category == region ? category : category + " · " + region }
}

@MainActor
struct AtlasCardView: View {
    let selection: AtlasSelection
    let door: AtlasDoor?
    let index: AtlasIndex
    let region: AtlasCatalog.Region
    let discover: () -> Void
    let collapsed: Bool
    let expanded: Bool
    let resizeCard: () -> Void
    let canGoBack: Bool
    let onBack: () -> Void
    let onDoor: (AtlasDoor?) -> Void
    let onPlace: (AtlasPlace, AtlasCardHistory.Reading) -> Void
    let onBrowse: (AtlasPlace) -> Void
    let overview: Bool
    let regionName: String
    let onReport: () -> Void
    let onClose: () -> Void
    let language: String
    let symbol: String
    let reading: AtlasCardHistory.Reading
    let actions: AtlasStopActions?
    let blocked: Bool
    @Environment(\.locale) private var locale
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.dynamicTypeSize) private var typeSize
    @EnvironmentObject private var saved: AtlasSavedModel
    @State private var scrolled = false
    @State private var revealTitle = 0

    private var nickname: String? {
        guard let id = AtlasFavorite(selection: selection, door: door, region: region)?.id else { return nil }
        return saved.items.first(where: { $0.id == id })?.label
    }

    private var title: AtlasCardTitle {
        AtlasCardTitle(names: selection.place.cardTitles(language: language), nickname: nickname,
                       category: copy(selection.place.categoryKey), region: regionName, language: language,
                       expanded: expanded, reading: reading)
    }

    private func copy(_ key: String) -> String { SpectorCopy.text(key, locale: locale) }

    private func control(_ symbol: String, _ key: String, _ id: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: 16, weight: .semibold))
                .foregroundStyle(Color.primary)
                .contentTransition(reduceMotion ? .identity : .symbolEffect(.replace))
                .frame(width: 36, height: 36)
                .background(Color.spectorField, in: Circle())
                .frame(width: 44, height: 44).contentShape(Rectangle())
        }.buttonStyle(SpectorPressStyle()).accessibilityLabel(copy(key)).accessibilityIdentifier(id)
    }

    private var resize: some View {
        let value: String
        #if DEBUG
        if ProcessInfo.processInfo.arguments.contains("-isolatedUnpairedUITest") {
            value = collapsed ? "compact" : (expanded ? "large" : "middle")
        } else { value = "" }
        #else
        value = ""
        #endif
        return control(expanded && !collapsed ? "chevron.down" : "chevron.up",
                expanded && !collapsed ? "card.collapse" : "card.expand",
                "atlas.card.expand", action: resizeCard)
            .accessibilityValue(Text(verbatim: value))
    }

    private var favorite: some View {
        AtlasFavoriteButton(selection: selection, door: door, index: index, region: region)
            .dynamicTypeSize(...DynamicTypeSize.xLarge)
            .background(Color.spectorField, in: Circle().inset(by: 4))
    }

    private func header(_ title: AtlasCardTitle) -> some View {
        let largeTitle = expanded || typeSize.isAccessibilitySize
        let badge = !collapsed && largeTitle && !scrolled
        return HStack(spacing: 0) {
            if canGoBack {
                control("chevron.backward", "common.back", "atlas.card.back", action: onBack)
            } else if collapsed {
                resize
            } else {
                AtlasPlaceShare(selection: selection, door: door)
                    .dynamicTypeSize(...DynamicTypeSize.xLarge)
                    .foregroundStyle(Color.primary)
                    .background(Color.spectorField, in: Circle().inset(by: 4))
            }
            if !collapsed && typeSize.isAccessibilitySize { favorite }
            Group {
                if badge {
                    AtlasCategoryBadge(symbol: symbol).frame(width: 38, height: 38)
                        .transition(.opacity)
                } else {
                    VStack(spacing: 2) {
                        Text(verbatim: title.name)
                            .font(collapsed || largeTitle ? .headline : .title3.weight(.semibold))
                            .lineLimit(collapsed || largeTitle ? 1 : 2).minimumScaleFactor(0.9)
                            .fixedSize(horizontal: false, vertical: true)
                            .accessibilityAddTraits(.isHeader)
                            .accessibilityIdentifier("atlas.name")
                        if !collapsed && !largeTitle {
                            ViewThatFits(in: .horizontal) {
                                Text(verbatim: title.secondary).fixedSize()
                                Text(verbatim: title.category).lineLimit(1)
                            }
                            .font(.footnote).foregroundStyle(.secondary)
                        }
                    }
                    .multilineTextAlignment(.center)
                    .dynamicTypeSize(...DynamicTypeSize.xLarge)
                    .transition(.opacity)
                }
            }
            .frame(maxWidth: .infinity, minHeight: 44)
            .contentShape(Rectangle())
            .onTapGesture {
                // Tapping the pinned name returns to the full name and second
                // script. The chevron remains an independent detent control.
                if !collapsed && largeTitle && scrolled { revealTitle &+= 1 }
                else { resizeCard() }
            }
            .accessibilityRemoveTraits(.isButton)
            .animation(SpectorMotion.reveal(reduceMotion: reduceMotion), value: scrolled)
            if (collapsed ? canGoBack : typeSize.isAccessibilitySize) { resize }
            control("xmark", "common.close", "atlas.card.close", action: onClose)
        }
        .padding(.horizontal, 12).padding(.vertical, 5)
        .background(Color.spectorSurface)
        .overlay(alignment: .bottom) {
            if scrolled && largeTitle && !collapsed { Divider().padding(.horizontal, 18) }
        }
    }

    private var toolbar: some View {
        HStack(spacing: 8) {
            favorite
            if let actions {
                actions.disabled(blocked).opacity(blocked ? 0.48 : 1)
            } else {
                Spacer(minLength: 0)
            }
            resize
        }
        .padding(.horizontal, 12).padding(.vertical, 8)
        .background(Color.spectorSurface)
        .overlay(alignment: .top) { Divider().padding(.horizontal, 18) }
    }

    var body: some View {
        let heading = title
        return VStack(spacing: 0) {
            header(heading).layoutPriority(1)
            AtlasCardContent(selection: selection, door: door, onDoor: onDoor, onPlace: onPlace,
                             onBrowse: onBrowse, overview: overview, onReport: onReport,
                             discover: overview ? nil : discover, shareInBody: canGoBack,
                             title: heading, scrolled: $scrolled, revealTitle: revealTitle,
                             inlineActions: typeSize.isAccessibilitySize ? actions : nil, blocked: blocked)
                .frame(maxHeight: collapsed ? 0 : .infinity)
                .overlay(alignment: .bottom) {
                    // Soften the last few points of a scrolling row without
                    // drawing over the controls or intercepting the drag.
                    if !collapsed {
                        LinearGradient(colors: [Color.spectorSurface.opacity(0), Color.spectorSurface],
                                       startPoint: .top, endPoint: .bottom)
                            .frame(height: 10).allowsHitTesting(false).accessibilityHidden(true)
                    }
                }
                .clipped()
                .allowsHitTesting(!collapsed)
                .accessibilityHidden(collapsed)
            // At accessibility sizes the unabridged actions scroll with the
            // content. A fixed stack of large buttons can consume the sheet.
            if !collapsed && !typeSize.isAccessibilitySize { toolbar.layoutPriority(1) }
        }
        .background(Color.spectorSurface)
    }
}

@MainActor
private struct AtlasPlaceShare: View {
    let selection: AtlasSelection
    let door: AtlasDoor?
    @Environment(\.locale) private var locale

    private var sharing: String {
        let place = selection.place
        var lines = [place.title]
        if let address = place.address, address != place.title { lines.append(address) }
        if let door, let index = selection.doors.firstIndex(of: door) {
            let selected = AtlasDoorBadge(door: door, number: index + 1, selected: true)
            lines.append(AtlasCardText.name(selected, locale))
        }
        lines += [AtlasCardText.coordinates(selection.target(door) ?? place.point), "Spector Maps · " + place.source]
        return lines.joined(separator: "\n")
    }

    var body: some View {
        ShareLink(item: sharing) {
            Image(systemName: "square.and.arrow.up").font(.body.weight(.medium))
                .dynamicTypeSize(...DynamicTypeSize.xLarge)
                .frame(width: 44, height: 44).contentShape(Rectangle())
        }
        .buttonStyle(SpectorPressStyle())
        .accessibilityLabel(SpectorCopy.text("card.share", locale: locale))
        .accessibilityIdentifier("atlas.card.share")
    }
}

/// Passenger review uses the same validated facts and entrance picker. Only
/// Navigator supplies a title, cross-links, discovery, reports or route actions.
@MainActor
struct AtlasCardContent: View {
    typealias Open = (AtlasPlace, AtlasCardHistory.Reading) -> Void
    let selection: AtlasSelection
    let door: AtlasDoor?
    let onDoor: (AtlasDoor?) -> Void
    let onPlace: Open?
    let onBrowse: ((AtlasPlace) -> Void)?
    let overview: Bool
    let onReport: (() -> Void)?
    var discover: (() -> Void)? = nil
    var shareInBody = true
    var title: AtlasCardTitle? = nil
    var scrolled: Binding<Bool> = .constant(false)
    var revealTitle = 0
    var inlineActions: AtlasStopActions? = nil
    var blocked = false
    @Environment(\.locale) private var locale
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.dynamicTypeSize) private var typeSize
    @State private var doorList = false
    @State private var allOverride: Bool?
    @State private var didRestore = false
    @State private var rowsUnderHeader = false

    private var showAll: Bool { allOverride ?? title?.reading.allOccupants ?? false }
    private var showsTitle: Bool {
        guard let title else { return false }
        return title.expanded || typeSize.isAccessibilitySize
    }
    private var place: AtlasPlace { selection.place }
    private var location: GeoPoint { selection.target(door) ?? place.point }
    private func copy(_ key: String) -> String { SpectorCopy.text(key, locale: locale) }
    private var contentID: String {
        place.id.isEmpty ? place.kind + ":" + AtlasCardText.coordinates(place.point) : place.id
    }

    var body: some View {
        ScrollViewReader { reader in
            ScrollView {
                VStack(alignment: .leading, spacing: title == nil ? 12 : 18) {
                    if let title {
                        navigator(title)
                    } else {
                        address
                        if !selection.doors.isEmpty { entrances }
                        AtlasContactView(phone: place.phone, website: place.website, hours: place.hours)
                        notices
                        coordinatesRow
                        Divider()
                        Text(verbatim: place.source).font(.caption).foregroundStyle(.secondary)
                    }
                }
                .font(.subheadline)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 16)
                .padding(.top, title == nil ? 12 : (showsTitle ? 0 : 6))
                .padding(.bottom, title == nil ? 12 : 20)
                .onGeometryChange(for: Optional<Bool>.self) { proxy in
                    // Report only threshold crossings. Do not publish each
                    // point of a swipe to the map or its presentation sheet.
                    let top = proxy.frame(in: .scrollView).minY
                    if top < -8 { return true }
                    if top >= -1 { return false }
                    return nil
                } action: { next in
                    guard title != nil, let next, next != rowsUnderHeader else { return }
                    rowsUnderHeader = next
                }
            }
            .scrollBounceBehavior(.basedOnSize, axes: .vertical)
            .overlay(alignment: .top) {
                if rowsUnderHeader && title != nil {
                    LinearGradient(colors: [Color.spectorSurface, Color.spectorSurface.opacity(0)],
                                   startPoint: .top, endPoint: .bottom)
                        .frame(height: 8).allowsHitTesting(false).accessibilityHidden(true)
                }
            }
            .clipped()
            .accessibilityIdentifier("atlas.card.scroll")
            .onChange(of: revealTitle) { _, _ in
                guard showsTitle else { return }
                withAnimation(SpectorMotion.reveal(reduceMotion: reduceMotion)) {
                    reader.scrollTo("atlas.card.title", anchor: .top)
                }
            }
            .onAppear {
                guard !didRestore, let row = title?.reading.row else { return }
                didRestore = true
                var transaction = Transaction(animation: nil)
                transaction.disablesAnimations = true
                withTransaction(transaction) { reader.scrollTo(row, anchor: .center) }
            }
        }
        .id(contentID)
        .onChange(of: contentID) { _, _ in
            allOverride = nil
            doorList = false
            didRestore = false
            rowsUnderHeader = false
        }
        .sheet(isPresented: $doorList) {
            AtlasEntranceList(selection: selection, door: door, onDoor: onDoor, language: title?.language)
                .presentationDetents([.medium, .large])
        }
    }

    @ViewBuilder private func navigator(_ title: AtlasCardTitle) -> some View {
        if showsTitle {
            fullTitle(title).padding(.top, 6).id("atlas.card.title")
        }
        if let inlineActions { inlineActions.disabled(blocked).opacity(blocked ? 0.48 : 1) }

        // Entrances belong only to this record. A tenant's card never adopts
        // the door, phone number or address of a surrounding building.
        if !selection.doors.isEmpty {
            VStack(alignment: .leading, spacing: 8) {
                entrances
                notices
            }
        }

        AtlasContactView(phone: place.phone, website: place.website, hours: place.hours, navigator: true)

        VStack(alignment: .leading, spacing: 9) {
            address
            coordinatesRow
            if selection.doors.isEmpty { notices }
        }
        .padding(.horizontal, 16).padding(.vertical, 12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color.spectorField, in: SpectorDesign.card(SpectorDesign.Radius.compact))

        if let onPlace {
            sameFootprint(onPlace)
            nearby(onPlace)
        }
        if let discover {
            Button(action: discover) {
                Label(copy("near.aroundPlace"), systemImage: "scope")
                    .font(.subheadline.weight(.semibold)).multilineTextAlignment(.center)
                    .padding(.horizontal, 14).padding(.vertical, 10)
                    .frame(maxWidth: .infinity, minHeight: 48)
                    .background(Color.spectorField, in: SpectorDesign.card(SpectorDesign.Radius.compact))
            }.buttonStyle(SpectorPressStyle()).accessibilityIdentifier("atlas.card.nearby")
        }
        VStack(alignment: .leading, spacing: 6) {
            Divider()
            if let onReport {
                Button(action: onReport) {
                    Label(copy("atlas.observation.open"), systemImage: "flag")
                        .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                        .contentShape(Rectangle())
                }.buttonStyle(SpectorPressStyle()).accessibilityIdentifier("atlas.report")
            }
            Text(verbatim: place.source).font(.caption).foregroundStyle(.secondary)
        }
    }

    private func fullTitle(_ title: AtlasCardTitle) -> some View {
        VStack(spacing: 4) {
            Text(verbatim: title.name)
                .font(.title.bold())
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityAddTraits(.isHeader)
                .accessibilityIdentifier("atlas.name")
                .accessibilityHidden(scrolled.wrappedValue)
                .onGeometryChange(for: Optional<Bool>.self) { proxy in
                    // Hold the current header over the last four points of
                    // travel so a settling drag doesn't blink between titles.
                    let edge = proxy.frame(in: .scrollView).maxY
                    if edge <= 8 { return true }
                    if edge >= 12 { return false }
                    return nil
                } action: { value in
                    guard let value, value != scrolled.wrappedValue else { return }
                    scrolled.wrappedValue = value
                }
            if title.nickname != nil, let name = title.names.first {
                Text(verbatim: name).font(.body.weight(.medium)).textSelection(.enabled)
            }
            if let other = title.names.dropFirst().first {
                Text(verbatim: other).font(.body)
                    .textSelection(.enabled).accessibilityIdentifier("atlas.card.alternative")
            }
            Text(verbatim: title.secondary).font(.subheadline).foregroundStyle(.secondary)
        }
        .multilineTextAlignment(.center)
        .fixedSize(horizontal: false, vertical: true)
        .frame(maxWidth: .infinity)
    }

    @ViewBuilder private var notices: some View {
        if !overview && place.supportsEntrances && selection.doors.isEmpty {
            Label(copy("card.noDoors"), systemImage: "door.left.hand.closed")
                .font(.footnote).foregroundStyle(.secondary).accessibilityIdentifier("atlas.card.noDoors")
        }
        if door != nil || place.kind == "taxi_stand" {
            Text(verbatim: copy("atlas.uncertain")).font(.footnote).foregroundStyle(.secondary)
        }
    }

    @ViewBuilder private var address: some View {
        let listed = place.address
        if let address = listed, address != place.title {
            Text(verbatim: address).font(.body.weight(.medium))
                .textSelection(.enabled).accessibilityIdentifier("atlas.card.address")
        }
        if place.kind == "estimate" || (place.kind == "building" && listed == nil) {
            Text(verbatim: copy("atlas.noAddress")).font(.footnote).foregroundStyle(.secondary)
        }
        if place.addressText != nil && place.number == nil {
            Text(verbatim: copy("atlas.textOnly")).font(.footnote).foregroundStyle(.secondary)
        }
        if let metres = selection.height {
            Label(copy("card.height") + " · " + metres.formatted(.number.precision(.fractionLength(0...1)).locale(locale))
                  + " " + copy("atlas.metres"), systemImage: "arrow.up.and.down").foregroundStyle(.secondary)
        }
        if overview {
            Text(verbatim: copy("addressBook.overview")).font(.footnote).foregroundStyle(.secondary)
        } else if let onBrowse, place.isCity || place.isArea || place.kind == "road" {
            Button { onBrowse(place) } label: {
                Label(copy(place.isCity ? "addressBook.areas" : (place.isArea ? "addressBook.nearStreets" : "addressBook.streetHouses")),
                      systemImage: place.kind == "road" ? "house" : "scope")
                    .frame(minHeight: 44)
            }.buttonStyle(SpectorPressStyle()).accessibilityIdentifier("atlas.browseSelection")
            if place.isArea {
                Text(verbatim: copy("addressBook.areaHint")).font(.footnote).foregroundStyle(.secondary)
            }
        } else if place.kind == "pin" || (place.number != nil && place.street == nil) {
            Text(verbatim: copy("addressBook.incomplete")).font(.footnote).foregroundStyle(.secondary)
        }
    }

    private var coordinatesRow: some View {
        let coordinates = AtlasCardText.coordinates(location)
        let label = copy(door == nil ? "card.point" : "card.entrancePoint")
        let stacked = typeSize.isAccessibilitySize || (title != nil && shareInBody && typeSize > .xLarge)
        let layout = stacked
            ? AnyLayout(VStackLayout(alignment: .leading, spacing: 0))
            : AnyLayout(HStackLayout(spacing: 4))
        return layout {
            VStack(alignment: .leading, spacing: 3) {
                Text(verbatim: label)
                    .font(.caption).foregroundStyle(.secondary)
                Text(verbatim: coordinates).monospacedDigit().textSelection(.enabled)
                    .fixedSize(horizontal: false, vertical: true)
                    .contentTransition(reduceMotion ? .identity : .opacity)
                    .environment(\.layoutDirection, .leftToRight).accessibilityIdentifier("atlas.coordinates")
            }
            if !stacked { Spacer(minLength: 0) }
            HStack(spacing: 0) {
                if title != nil {
                    AtlasPointCopy(value: coordinates, label: label)
                        .id(coordinates)
                }
                if shareInBody { AtlasPlaceShare(selection: selection, door: door) }
            }
        }
    }

    private func entrance(_ badge: AtlasDoorBadge, stacked: Bool) -> some View {
        let color = badge.selected ? Color.primary : Color.spectorField
        return Button { onDoor(badge.selected ? nil : badge.door) } label: {
            HStack(spacing: 7) {
                Text(verbatim: String(badge.number)).monospacedDigit()
                    .font(.caption.bold()).padding(3)
                    .dynamicTypeSize(...DynamicTypeSize.xxxLarge)
                    .frame(minWidth: 24, minHeight: 24).aspectRatio(1, contentMode: .fit)
                    .fixedSize()
                    .background(.background, in: Circle())
                    .foregroundStyle(Color(uiColor: .label))
                Text(verbatim: copy(badge.door.main ? "atlas.mainEntrance" : "atlas.entrance"))
                    .font(.subheadline.weight(.semibold)).multilineTextAlignment(.leading)
                    .fixedSize(horizontal: !stacked, vertical: true)
                if stacked { Spacer(minLength: 0) }
                Image(systemName: "checkmark").font(.caption.weight(.bold))
                    .dynamicTypeSize(...DynamicTypeSize.xxxLarge)
                    .opacity(badge.selected ? 1 : 0).accessibilityHidden(true)
            }
            .foregroundStyle(badge.selected ? Color.spectorSurface : Color.primary)
            .padding(.leading, 9).padding(.trailing, 13)
            .padding(.vertical, stacked ? 9 : 5).frame(minHeight: 44)
            .background {
                if stacked { color.clipShape(SpectorDesign.card(SpectorDesign.Radius.compact)) }
                else { color.clipShape(Capsule()) }
            }
            .contentShape(Rectangle())
            .animation(reduceMotion ? nil : .easeOut(duration: 0.16), value: badge.selected)
        }
        .buttonStyle(SpectorPressStyle())
        .id(badge.door.id)
        .accessibilityLabel(AtlasCardText.name(badge, locale))
        .accessibilityAddTraits(badge.selected ? .isSelected : [])
        .accessibilityIdentifier("atlas.door." + badge.door.id)
    }

    private var entrances: some View {
        VStack(alignment: .leading, spacing: 6) {
            if title != nil && selection.doors.count > 1 {
                Button { doorList = true } label: {
                    HStack(spacing: 8) {
                        Text(verbatim: copy("card.allDoors")).font(.headline)
                        Text(verbatim: String(selection.doors.count)).foregroundStyle(.secondary).monospacedDigit()
                        Spacer(minLength: 0)
                        Image(systemName: "list.bullet").font(.body.weight(.medium)).accessibilityHidden(true)
                    }.frame(minHeight: 44).contentShape(Rectangle())
                }.buttonStyle(SpectorPressStyle()).accessibilityIdentifier("atlas.door.list")
            }
            // A single large entrance label can outgrow the entire horizontal
            // viewport. Use the sheet's own vertical scroll for those sizes.
            let badges = selection.badges(selected: door)
            if typeSize.isAccessibilitySize {
                VStack(spacing: 8) {
                    ForEach(badges, id: \.door.id) { badge in
                        entrance(badge, stacked: true)
                    }
                }
            } else {
                ScrollViewReader { proxy in
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 8) {
                            ForEach(badges, id: \.door.id) { badge in
                                entrance(badge, stacked: false)
                            }
                        }
                    }
                    .onChange(of: door?.id, initial: true) { previous, id in
                        guard let id else { return }
                        withAnimation(reduceMotion || previous == id ? nil : .snappy(duration: 0.28)) {
                            proxy.scrollTo(id, anchor: .center)
                        }
                    }
                }
            }
            if title == nil && selection.doors.count > 1 {
                Button { doorList = true } label: {
                    Label(copy("card.allDoors") + " · " + String(selection.doors.count), systemImage: "list.bullet")
                        .font(.footnote.weight(.semibold)).frame(minHeight: 44)
                }.buttonStyle(SpectorPressStyle()).accessibilityIdentifier("atlas.door.list")
            }
            if let door {
                Text(verbatim: copy(door.linked ? "atlas.linked" : "atlas.unlinked"))
                    .font(.footnote.weight(.medium))
            }
        }
    }

    @ViewBuilder private func sameFootprint(_ open: @escaping Open) -> some View {
        if selection.footprintBuilding != nil || !selection.footprintPlaces.isEmpty {
            VStack(alignment: .leading, spacing: 0) {
                sectionTitle(copy("card.footprint"))
                    .accessibilityIdentifier("atlas.footprint")
                if let building = selection.footprintBuilding {
                    link(building, copy("atlas.building"), open: open, prefix: "atlas.building.")
                }
                Text(verbatim: copy("card.footprintHint"))
                    .font(.footnote).foregroundStyle(.secondary)
                    .padding(.bottom, selection.footprintPlaces.isEmpty ? 0 : 6)
                let items = selection.footprintPlaces
                ForEach(items.prefix(showAll ? items.count : 4)) { item in
                    if item.id != items.first?.id { separator }
                    link(item, copy(item.categoryKey), open: open, prefix: "atlas.occupant.")
                }
                if items.count > 4 {
                    Button {
                        withAnimation(SpectorMotion.selection(reduceMotion: reduceMotion)) { allOverride = !showAll }
                    } label: {
                        HStack(spacing: 6) {
                            Text(verbatim: showAll ? copy("card.less") : copy("addressBook.more") + " · " + String(items.count - 4))
                            Image(systemName: showAll ? "chevron.up" : "chevron.down")
                                .font(.caption.weight(.semibold)).accessibilityHidden(true)
                        }
                        .font(.subheadline.weight(.semibold))
                        .frame(maxWidth: .infinity, minHeight: 44).contentShape(Rectangle())
                    }
                    .buttonStyle(SpectorPressStyle()).accessibilityIdentifier("atlas.occupants.more")
                }
            }
        }
    }

    @ViewBuilder private func nearby(_ open: @escaping Open) -> some View {
        if !selection.nearby.isEmpty || selection.nearbyArea != nil {
            VStack(alignment: .leading, spacing: 0) {
                sectionTitle(copy("atlas.nearby"))
                ForEach(selection.nearby) { row in
                    if row.id != selection.nearby.first?.id { separator }
                    link(row.place, "≈ " + String(row.metres) + " " + copy("atlas.metres"),
                         open: open, prefix: "atlas.nearby.")
                }
                if let hint = selection.nearbyArea {
                    if !selection.nearby.isEmpty { separator }
                    link(hint.place, copy("addressBook.area") + " · ≈ " + String(hint.metres) + " " + copy("atlas.metres"),
                         open: open, prefix: "atlas.areaHint.")
                }
            }
        }
    }

    private func sectionTitle(_ name: String) -> some View {
        Text(verbatim: name).font(.title3.weight(.semibold))
            .accessibilityAddTraits(.isHeader).padding(.bottom, 6)
    }

    private var separator: some View { Divider().padding(.leading, 46) }

    private func link(_ item: AtlasPlace, _ subtitle: String, open: @escaping Open, prefix: String) -> some View {
        let row = prefix + item.id
        return Button {
            open(item, .init(row: row, allOccupants: showAll, expanded: title?.expanded == true))
        } label: {
            PlaceLabel(item: item, subtitle: subtitle, language: title?.language ?? "en").equatable()
        }
        .buttonStyle(SpectorPressStyle()).accessibilityIdentifier(row).id(row)
    }

    // Only the label is reusable. The button must always capture current
    // scroll restoration state, even if its visible name hasn't changed.
    private struct PlaceLabel: View, Equatable {
        let item: AtlasPlace
        let subtitle: String
        let language: String

        var body: some View {
            let names = item.cardTitles(language: language)
            HStack(spacing: 12) {
                AtlasCategoryBadge(symbol: item.categoryIcon).frame(width: 34, height: 34)
                VStack(alignment: .leading, spacing: 3) {
                    Text(verbatim: names.first ?? item.title).font(.body.weight(.medium))
                    if let other = names.dropFirst().first {
                        Text(verbatim: other).font(.subheadline).foregroundStyle(.secondary)
                    }
                    if names.first != subtitle {
                        Text(verbatim: subtitle).font(.footnote).foregroundStyle(.secondary)
                    }
                }
                .multilineTextAlignment(.leading)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
                Image(systemName: "chevron.forward").font(.caption.bold()).foregroundStyle(.tertiary)
                    .accessibilityHidden(true)
            }
            .padding(.vertical, 10).frame(minHeight: 56).contentShape(Rectangle())
        }
    }
}

@MainActor
private struct AtlasPointCopy: View {
    let value: String
    let label: String
    @Environment(\.locale) private var locale
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var receipt: UUID?

    var body: some View {
        let copied = SpectorCopy.text("atlas.contact.copied", locale: locale)
        return Button {
            UIPasteboard.general.setItems([[UTType.utf8PlainText.identifier: value]], options: [.localOnly: true])
            receipt = UUID()
            UIAccessibility.post(notification: .announcement, argument: copied)
        } label: {
            Image(systemName: receipt == nil ? "doc.on.doc" : "checkmark")
                .font(.body.weight(.medium))
                .dynamicTypeSize(...DynamicTypeSize.xLarge)
                .contentTransition(reduceMotion ? .identity : .symbolEffect(.replace))
                .animation(SpectorMotion.reveal(reduceMotion: reduceMotion), value: receipt)
                .frame(width: 44, height: 44).contentShape(Rectangle())
        }
        .buttonStyle(SpectorPressStyle())
        .accessibilityLabel((receipt == nil ? SpectorCopy.text("atlas.contact.copy", locale: locale) : copied) + " · " + label)
        .accessibilityIdentifier("atlas.coordinates.copy")
        .task(id: receipt) {
            guard let request = receipt else { return }
            do { try await Task.sleep(for: .seconds(2)) } catch { return }
            guard !Task.isCancelled, receipt == request else { return }
            receipt = nil
        }
    }
}

enum AtlasCardText {
    static func coordinates(_ point: GeoPoint) -> String {
        String(format: "%.6f, %.6f", locale: Locale(identifier: "en_US_POSIX"), point.latitude, point.longitude)
    }

    static func name(_ badge: AtlasDoorBadge, _ locale: Locale) -> String {
        SpectorCopy.text(badge.door.main ? "atlas.mainEntrance" : "atlas.entrance", locale: locale)
            + " · " + SpectorCopy.text("card.marker", locale: locale) + " " + String(badge.number)
    }
}

@MainActor
struct AtlasEntranceList: View {
    let selection: AtlasSelection
    let door: AtlasDoor?
    let onDoor: (AtlasDoor?) -> Void
    var language: String? = nil
    @Environment(\.locale) private var locale
    @Environment(\.dismiss) private var dismiss
    private func copy(_ key: String) -> String { SpectorCopy.text(key, locale: locale) }

    var body: some View {
        NavigationStack {
            List {
                Section {
                    Button {
                        onDoor(nil)
                        dismiss()
                    } label: {
                        HStack {
                            Label(copy("card.point"), systemImage: "mappin")
                            Spacer()
                            if door == nil { Image(systemName: "checkmark").accessibilityHidden(true) }
                        }
                    }
                    .accessibilityAddTraits(door == nil ? .isSelected : [])
                    .accessibilityIdentifier("atlas.door.reset")
                    ForEach(selection.badges(selected: door), id: \.door.id) { badge in
                        Button {
                            onDoor(badge.door)
                            dismiss()
                        } label: {
                            HStack(spacing: 12) {
                                Image(systemName: "door.left.hand.open")
                                    .dynamicTypeSize(...DynamicTypeSize.xxxLarge)
                                    .foregroundStyle(.blue).accessibilityHidden(true)
                                VStack(alignment: .leading, spacing: 4) {
                                    Text(verbatim: AtlasCardText.name(badge, locale)).font(.headline)
                                    Text(verbatim: copy(badge.door.linked ? "atlas.linked" : "atlas.unlinked"))
                                        .font(.footnote).foregroundStyle(.secondary)
                                    Text(verbatim: AtlasCardText.coordinates(badge.door.point))
                                        .font(.caption.monospacedDigit()).environment(\.layoutDirection, .leftToRight)
                                }
                                .fixedSize(horizontal: false, vertical: true)
                                Spacer(minLength: 0)
                                Image(systemName: "checkmark.circle.fill")
                                    .dynamicTypeSize(...DynamicTypeSize.xxxLarge)
                                    .foregroundStyle(.blue).opacity(badge.selected ? 1 : 0)
                                    .accessibilityHidden(true)
                            }.multilineTextAlignment(.leading)
                        }
                        .accessibilityAddTraits(badge.selected ? .isSelected : [])
                        .accessibilityIdentifier("atlas.entrance." + badge.door.id)
                    }
                } header: {
                    let code = language ?? locale.language.languageCode?.identifier ?? "en"
                    let names = selection.place.cardTitles(language: code)
                    Text(verbatim: names.joined(separator: "\n"))
                        .textCase(nil).lineLimit(nil)
                        .fixedSize(horizontal: false, vertical: true)
                } footer: {
                    Text(verbatim: copy("card.numberHint") + " " + copy("atlas.uncertain"))
                }
            }
            .navigationTitle(copy("card.allDoors")).navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button(copy("common.close")) { dismiss() } }
            }
        }
    }
}
