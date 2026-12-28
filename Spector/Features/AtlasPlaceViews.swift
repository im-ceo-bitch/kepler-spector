import SwiftUI

@MainActor
struct AtlasSearchView: View {
    let index: AtlasIndex
    let region: AtlasCatalog.Region
    let onSelect: (AtlasPlace) -> Void
    @Environment(\.locale) private var locale
    @Environment(\.dismiss) private var dismiss
    @State private var text = ""
    @State private var results: [AtlasPlace] = []
    @State private var pending = false
    @State private var failed = false
    @FocusState private var focused: Bool

    private func copy(_ key: String) -> String { SpectorCopy.text(key, locale: locale) }

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                HStack {
                    Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
                    TextField(copy(region.overview ? "atlas.town" : "atlas.search"), text: $text)
                        .focused($focused).autocorrectionDisabled().submitLabel(.search)
                        .accessibilityIdentifier("atlas.query")
                    if pending { ProgressView().controlSize(.small) }
                    if !text.isEmpty {
                        Button { text = "" } label: { Image(systemName: "xmark.circle.fill") }
                            .accessibilityLabel(copy("atlas.clear"))
                    }
                }.padding(12).background(.quaternary, in: RoundedRectangle(cornerRadius: 16)).padding()
                List {
                    if failed {
                        Text(verbatim: copy("address.searchUnavailable"))
                    } else if !pending && results.isEmpty {
                        Text(verbatim: copy(AtlasTerms.fold(text).count < 2 ? "atlas.hint" : "atlas.none"))
                            .foregroundStyle(.secondary)
                    }
                    ForEach(results) { place in
                        Button { onSelect(place) } label: {
                            VStack(alignment: .leading, spacing: 4) {
                                Text(verbatim: place.title).font(.headline)
                                if let address = place.address, address != place.title {
                                    Text(verbatim: address).font(.subheadline).foregroundStyle(.secondary)
                                }
                                Text(verbatim: place.source).font(.caption).foregroundStyle(.secondary)
                            }.frame(maxWidth: .infinity, alignment: .leading).contentShape(Rectangle())
                        }.buttonStyle(.plain).accessibilityIdentifier("atlas.result." + place.id)
                    }
                }.listStyle(.plain).scrollDismissesKeyboard(.interactively)
            }
            .navigationTitle(copy("atlas." + region.id)).navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button(copy("common.close")) { dismiss() } }
            }
            .onAppear { focused = true }
            .task(id: text) {
                let input = text
                failed = false
                results = []
                pending = AtlasTerms.fold(input).count >= 2
                guard pending else { return }
                do {
                    try await Task.sleep(for: .milliseconds(150))
                    let items = try await index.search(input)
                    try Task.checkCancellation()
                    if input == text { results = items; pending = false }
                } catch {
                    if !Task.isCancelled && input == text { failed = true; pending = false }
                }
            }
        }
    }
}

@MainActor
struct AtlasCardView: View {
    let selection: AtlasSelection
    let door: AtlasDoor?
    let onDoor: (AtlasDoor?) -> Void
    let onPlace: (AtlasPlace) -> Void
    let onReport: () -> Void
    let onClose: () -> Void
    @Environment(\.locale) private var locale

    private var place: AtlasPlace { selection.place }
    private var coordinates: String {
        let point = door?.point ?? place.point
        return String(format: "%.6f, %.6f", locale: Locale(identifier: "en_US_POSIX"), point.latitude, point.longitude)
    }
    private func copy(_ key: String) -> String { SpectorCopy.text(key, locale: locale) }
    private var category: String {
        switch place.kind {
        case "hotel", "restaurant", "hospital", "airport", "cafe", "shopping", "building", "address",
             "taxi_stand", "road", "pin", "estimate", "city", "town", "village", "hamlet":
            return copy("atlas." + place.kind)
        case "coffee_shop": return copy("atlas.cafe")
        default: return copy("atlas.place")
        }
    }

    var body: some View {
        VStack(spacing: 0) {
            Divider()
            HStack(alignment: .top) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(verbatim: category).font(.caption.weight(.semibold)).foregroundStyle(.secondary)
                    Text(verbatim: place.title).font(.headline).lineLimit(2).accessibilityIdentifier("atlas.name")
                }
                Spacer()
                Button(action: onClose) { Image(systemName: "xmark.circle.fill").font(.title2).symbolRenderingMode(.hierarchical) }
                    .accessibilityLabel(copy("common.close"))
            }.padding(.horizontal).padding(.vertical, 10)
            ScrollView {
                VStack(alignment: .leading, spacing: 10) {
                    if let address = place.address, address != place.title {
                        Text(verbatim: address).font(.subheadline)
                    }
                    if place.kind == "estimate" || (place.kind == "building" && place.address == nil) {
                        Text(verbatim: copy("atlas.noAddress")).font(.footnote).foregroundStyle(.secondary)
                    }
                    if place.addressText != nil && place.number == nil {
                        Text(verbatim: copy("atlas.textOnly")).font(.footnote).foregroundStyle(.secondary)
                    }
                    if !selection.doors.isEmpty { doors }
                    fact("phone", place.phone)
                    fact("globe", place.website)
                    fact("clock", place.hours)
                    if place.kind == "taxi_stand" || door != nil {
                        Text(verbatim: copy("atlas.uncertain")).font(.footnote).foregroundStyle(.secondary)
                    }
                    Text(verbatim: coordinates).monospacedDigit().textSelection(.enabled)
                        .environment(\.layoutDirection, .leftToRight).accessibilityIdentifier("atlas.coordinates")
                    Text(verbatim: place.source).font(.caption).foregroundStyle(.secondary)
                    Button(action: onReport) {
                        Label(copy("atlas.observation.open"), systemImage: "flag")
                    }.accessibilityIdentifier("atlas.report")
                    if !selection.nearby.isEmpty {
                        Divider()
                        Text(verbatim: copy("atlas.nearby")).font(.subheadline.bold())
                        ForEach(selection.nearby) { row in
                            Button { onPlace(row.place) } label: {
                                HStack {
                                    Text(verbatim: row.place.title).multilineTextAlignment(.leading)
                                    Spacer()
                                    Text(verbatim: "≈ \(row.metres) " + copy("atlas.metres")).foregroundStyle(.secondary)
                                }.frame(minHeight: 38).contentShape(Rectangle())
                            }.buttonStyle(.plain)
                        }
                    }
                }.font(.subheadline).frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal).padding(.bottom)
            }.id(place.id)
        }.background(Color.spectorSurface)
    }

    @ViewBuilder private func fact(_ icon: String, _ value: String?) -> some View {
        if let value, !value.isEmpty {
            Label { Text(verbatim: value).textSelection(.enabled) } icon: { Image(systemName: icon) }
        }
    }
    private var doors: some View {
        VStack(alignment: .leading, spacing: 6) {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack {
                    ForEach(Array(selection.doors.enumerated()), id: \.element.id) { i, item in
                        let active = door?.id == item.id
                        let name = copy(item.main ? "atlas.mainEntrance" : "atlas.entrance")
                        let suffix = selection.doors.count > 1 ? " \(i + 1)" : ""
                        Button(name + suffix) { onDoor(active ? nil : item) }
                            .buttonStyle(.bordered).tint(active ? Color.accentColor : .secondary)
                            .accessibilityIdentifier("atlas.door." + item.id)
                    }
                }
            }
            if let door {
                Text(verbatim: copy(door.linked ? "atlas.linked" : "atlas.unlinked"))
                    .font(.footnote.weight(.medium))
            }
        }
    }
}
