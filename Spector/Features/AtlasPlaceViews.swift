import SwiftUI

@MainActor
struct AtlasCardView: View {
    let selection: AtlasSelection
    let door: AtlasDoor?
    let index: AtlasIndex
    let region: AtlasCatalog.Region
    let discover: () -> Void
    @Binding var expanded: Bool
    let canGoBack: Bool
    let onBack: () -> Void
    let onDoor: (AtlasDoor?) -> Void
    let onPlace: (AtlasPlace) -> Void
    let onBrowse: (AtlasPlace) -> Void
    let overview: Bool
    let regionName: String
    let onReport: () -> Void
    let onClose: () -> Void
    @Environment(\.locale) private var locale

    @EnvironmentObject private var saved: AtlasSavedModel
    private var nickname: String? {
        guard let item = AtlasFavorite(selection: selection, door: door, region: region) else { return nil }
        return saved.items.first(where: { $0.id == item.id })?.label
    }

    private var place: AtlasPlace { selection.place }
    private func copy(_ key: String) -> String { SpectorCopy.text(key, locale: locale) }

    private func control(_ symbol: String, _ key: String, _ id: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol).symbolRenderingMode(.hierarchical)
                .font(.title2).frame(width: 44, height: 44).contentShape(Rectangle())
        }.buttonStyle(.plain).accessibilityLabel(copy(key)).accessibilityIdentifier(id)
    }

    var body: some View {
        VStack(spacing: 0) {
            Divider()
            HStack(spacing: 6) {
                if canGoBack {
                    control("chevron.backward.circle.fill", "common.back", "atlas.card.back", action: onBack)
                }
                VStack(alignment: .leading, spacing: 3) {
                    let label = nickname
                    Text(verbatim: label == nil ? copy(place.categoryKey) + " · " + regionName : place.title)
                        .font(.caption.weight(.semibold)).foregroundStyle(.secondary).lineLimit(1)
                    Text(verbatim: label ?? place.title).font(.headline).lineLimit(expanded ? 4 : 2)
                        .accessibilityIdentifier("atlas.name")
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                AtlasFavoriteButton(selection: selection, door: door, index: index, region: region)
                control(expanded ? "chevron.down.circle.fill" : "chevron.up.circle.fill",
                        expanded ? "card.collapse" : "card.expand", "atlas.card.expand") { expanded.toggle() }
                control("xmark.circle.fill", "common.close", "atlas.card.close", action: onClose)
            }
            .padding(.leading, 12).padding(.trailing, 5).padding(.vertical, 8)
            .dynamicTypeSize(...DynamicTypeSize.accessibility1)
            AtlasCardContent(selection: selection, door: door, onDoor: onDoor, onPlace: onPlace,
                             onBrowse: onBrowse, overview: overview, onReport: onReport, discover: overview ? nil : discover)
        }.background(Color.spectorSurface)
    }
}

/// The atlas and the authenticated review sheet share the same facts. Navigation
/// to other sites stays inside the atlas, never inside a pending taxi choice.
@MainActor
struct AtlasCardContent: View {
    let selection: AtlasSelection
    let door: AtlasDoor?
    let onDoor: (AtlasDoor?) -> Void
    let onPlace: ((AtlasPlace) -> Void)?
    let onBrowse: ((AtlasPlace) -> Void)?
    let overview: Bool
    let onReport: (() -> Void)?
    var discover: (() -> Void)? = nil
    @Environment(\.locale) private var locale
    @State private var doorList = false
    @State private var showAll = false

    private var place: AtlasPlace { selection.place }
    private var location: GeoPoint { selection.target(door) ?? place.point }
    private var coordinates: String { AtlasCardText.coordinates(location) }
    private func copy(_ key: String) -> String { SpectorCopy.text(key, locale: locale) }
    private var sharing: String {
        var lines = [place.title]
        if let address = place.address, address != place.title { lines.append(address) }
        if let selected = selection.badges(selected: door).first(where: { $0.selected }) {
            lines.append(AtlasCardText.name(selected, locale))
        }
        lines += [coordinates, "Spector Maps · " + place.source]
        return lines.joined(separator: "\n")
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                address
                if !selection.doors.isEmpty { entrances }
                if !overview && place.supportsEntrances && selection.doors.isEmpty {
                    Label(copy("card.noDoors"), systemImage: "door.left.hand.closed")
                        .font(.footnote).foregroundStyle(.secondary).accessibilityIdentifier("atlas.card.noDoors")
                }
                coordinatesRow
                if door != nil || place.kind == "taxi_stand" {
                    Text(verbatim: copy("atlas.uncertain")).font(.footnote).foregroundStyle(.secondary)
                }
                if let discover {
                    Button(action: discover) {
                        Label(copy("near.aroundPlace"), systemImage: "scope").frame(minHeight: 44)
                    }.accessibilityIdentifier("atlas.card.nearby")
                }
                AtlasContactView(phone: place.phone, website: place.website, hours: place.hours)
                if let onPlace {
                    sameFootprint(onPlace)
                    nearby(onPlace)
                }
                Divider()
                Text(verbatim: place.source).font(.caption).foregroundStyle(.secondary)
                if let onReport {
                    Button(action: onReport) {
                        Label(copy("atlas.observation.open"), systemImage: "flag").frame(minHeight: 44)
                    }.accessibilityIdentifier("atlas.report")
                }
            }
            .font(.subheadline)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal).padding(.bottom, 12)
        }
        .accessibilityIdentifier("atlas.card.scroll")
        .id(place.id)
        .onChange(of: place.id) { _, _ in showAll = false; doorList = false }
        .sheet(isPresented: $doorList) {
            AtlasEntranceList(selection: selection, door: door, onDoor: onDoor)
                .presentationDetents([.medium, .large])
        }
    }

    @ViewBuilder private var address: some View {
        if let address = place.address, address != place.title {
            Text(verbatim: address).textSelection(.enabled).accessibilityIdentifier("atlas.card.address")
        }
        if place.kind == "estimate" || (place.kind == "building" && place.address == nil) {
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
            }.accessibilityIdentifier("atlas.browseSelection")
            if place.isArea {
                Text(verbatim: copy("addressBook.areaHint")).font(.footnote).foregroundStyle(.secondary)
            }
        } else if place.kind == "pin" || (place.number != nil && place.street == nil) {
            Text(verbatim: copy("addressBook.incomplete")).font(.footnote).foregroundStyle(.secondary)
        }
    }

    private var coordinatesRow: some View {
        HStack {
            VStack(alignment: .leading, spacing: 3) {
                Text(verbatim: copy(door == nil ? "card.point" : "card.entrancePoint"))
                    .font(.caption).foregroundStyle(.secondary)
                Text(verbatim: coordinates).monospacedDigit().textSelection(.enabled)
                    .environment(\.layoutDirection, .leftToRight).accessibilityIdentifier("atlas.coordinates")
            }
            Spacer()
            ShareLink(item: sharing) {
                Image(systemName: "square.and.arrow.up").frame(width: 44, height: 44)
            }
            .accessibilityLabel(copy("card.share")).accessibilityIdentifier("atlas.card.share")
        }
    }

    private var entrances: some View {
        VStack(alignment: .leading, spacing: 6) {
            ScrollViewReader { proxy in
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 8) {
                        ForEach(selection.badges(selected: door), id: \.door.id) { badge in
                            Button { onDoor(badge.selected ? nil : badge.door) } label: {
                                HStack(spacing: 7) {
                                    Text(verbatim: String(badge.number)).monospacedDigit()
                                        .font(.caption.bold()).frame(width: 24, height: 24)
                                        .background(.background, in: Circle())
                                        .foregroundStyle(Color(uiColor: .label))
                                    Text(verbatim: copy(badge.door.main ? "atlas.mainEntrance" : "atlas.entrance"))
                                        .font(.subheadline.weight(.semibold))
                                    if badge.selected { Image(systemName: "checkmark") }
                                }
                                .foregroundStyle(badge.selected ? Color.white : Color.primary)
                                .padding(.leading, 9).padding(.trailing, 13).frame(minHeight: 44)
                                .background(badge.selected ? Color(uiColor: .systemBlue) :
                                    Color(uiColor: .secondarySystemFill), in: Capsule())
                            }
                            .buttonStyle(.plain)
                            .id(badge.door.id)
                            .accessibilityLabel(AtlasCardText.name(badge, locale))
                            .accessibilityAddTraits(badge.selected ? .isSelected : [])
                            .accessibilityIdentifier("atlas.door." + badge.door.id)
                        }
                    }
                }
                .onChange(of: door?.id, initial: true) { _, id in
                    if let id { proxy.scrollTo(id, anchor: .center) }
                }
            }
            if selection.doors.count > 1 {
                Button { doorList = true } label: {
                    Label(copy("card.allDoors") + " · " + String(selection.doors.count), systemImage: "list.bullet")
                        .font(.footnote.weight(.semibold)).frame(minHeight: 36)
                }.accessibilityIdentifier("atlas.door.list")
            }
            if let door {
                Text(verbatim: copy(door.linked ? "atlas.linked" : "atlas.unlinked"))
                    .font(.footnote.weight(.medium))
            }
        }
    }

    @ViewBuilder private func sameFootprint(_ open: @escaping (AtlasPlace) -> Void) -> some View {
        if selection.footprintBuilding != nil || !selection.footprintPlaces.isEmpty {
            Divider()
            Text(verbatim: copy("card.footprint")).font(.headline).accessibilityIdentifier("atlas.footprint")
            Text(verbatim: copy("card.footprintHint")).font(.footnote).foregroundStyle(.secondary)
            if let building = selection.footprintBuilding {
                link(building, copy("atlas.building"), open: open, prefix: "atlas.building.")
            }
            let items = selection.footprintPlaces
            ForEach(showAll ? items : Array(items.prefix(4))) { item in
                link(item, copy(item.categoryKey), open: open, prefix: "atlas.occupant.")
            }
            if items.count > 4 {
                Button(showAll ? copy("card.less") : copy("addressBook.more")) { showAll.toggle() }
                    .accessibilityIdentifier("atlas.occupants.more")
            }
        }
    }

    @ViewBuilder private func nearby(_ open: @escaping (AtlasPlace) -> Void) -> some View {
        if !selection.nearby.isEmpty || selection.nearbyArea != nil {
            Divider()
            Text(verbatim: copy("atlas.nearby")).font(.headline)
            ForEach(selection.nearby) { row in
                link(row.place, "≈ " + String(row.metres) + " " + copy("atlas.metres"), open: open, prefix: "atlas.nearby.")
            }
            if let hint = selection.nearbyArea {
                link(hint.place, copy("addressBook.area") + " · ≈ " + String(hint.metres) + " " + copy("atlas.metres"),
                     open: open, prefix: "atlas.areaHint.")
            }
        }
    }

    private func link(_ item: AtlasPlace, _ subtitle: String, open: @escaping (AtlasPlace) -> Void, prefix: String) -> some View {
        Button { open(item) } label: {
            HStack(spacing: 10) {
                Image(systemName: item.categoryIcon).foregroundStyle(.secondary).frame(width: 24)
                VStack(alignment: .leading, spacing: 2) {
                    Text(verbatim: item.title).font(.subheadline.weight(.medium))
                    Text(verbatim: subtitle).font(.caption).foregroundStyle(.secondary)
                }.multilineTextAlignment(.leading)
                Spacer()
                Image(systemName: "chevron.forward").font(.caption.bold()).foregroundStyle(.tertiary)
            }.frame(minHeight: 44).contentShape(Rectangle())
        }.buttonStyle(.plain).accessibilityIdentifier(prefix + item.id)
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
                            if door == nil { Image(systemName: "checkmark") }
                        }
                    }.accessibilityIdentifier("atlas.door.reset")
                    ForEach(selection.badges(selected: door), id: \.door.id) { badge in
                        Button {
                            onDoor(badge.door)
                            dismiss()
                        } label: {
                            HStack(spacing: 12) {
                                Image(systemName: "door.left.hand.open").foregroundStyle(.blue)
                                VStack(alignment: .leading, spacing: 4) {
                                    Text(verbatim: AtlasCardText.name(badge, locale)).font(.headline)
                                    Text(verbatim: copy(badge.door.linked ? "atlas.linked" : "atlas.unlinked"))
                                        .font(.footnote).foregroundStyle(.secondary)
                                    Text(verbatim: AtlasCardText.coordinates(badge.door.point))
                                        .font(.caption.monospacedDigit()).environment(\.layoutDirection, .leftToRight)
                                }
                                Spacer()
                                if badge.selected { Image(systemName: "checkmark.circle.fill").foregroundStyle(.blue) }
                            }.multilineTextAlignment(.leading)
                        }
                        .accessibilityAddTraits(badge.selected ? .isSelected : [])
                        .accessibilityIdentifier("atlas.entrance." + badge.door.id)
                    }
                } header: {
                    Text(verbatim: selection.place.title)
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
