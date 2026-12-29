import SwiftUI

/// Map data and carrier availability are independent. Inspect exactly the
/// position the person was looking at, without requesting GPS or a booking.
@MainActor
struct AtlasCoverageView: View {
    let catalog: AtlasCatalog
    let region: AtlasCatalog.Region
    let center: GeoPoint
    let zoom: Double
    let language: String
    let driving: Bool
    let dark: Bool
    let sourceKey: String
    let failed: Bool
    @Environment(\.locale) private var locale
    @Environment(\.dismiss) private var dismiss
    @State private var result: AtlasIndex.Coverage?
    @State private var unreadable = false
    @State private var detail = false

    private func copy(_ key: String) -> String { SpectorCopy.text(key, locale: locale) }

    var body: some View {
        NavigationStack {
            List {
                Section {
                    if unreadable || failed {
                        status("atlas.unavailable", icon: "exclamationmark.circle")
                    } else if let result {
                        switch result {
                        case .local: status("coverage.local", icon: "checkmark.circle")
                        case .missing: status("coverage.missing", icon: "map")
                        case .outside: status("map.outsideCoverage", icon: "location.slash")
                        case .onlineRequired: status("coverage.online", icon: "wifi")
                        }
                    } else {
                        HStack { ProgressView(); Text(verbatim: copy("offline.wait")) }
                    }
                    LabeledContent(copy("coverage.source"), value: copy(sourceKey))
                    LabeledContent(copy("coverage.language"), value: copy("atlas.lang." + language))
                    LabeledContent(copy("map.appearance"), value: copy(driving ? "map.mode.driving" : "map.mode.standard")
                                   + " · " + copy(dark ? "map.theme.night" : "map.theme.day"))
                } header: {
                    Text(verbatim: copy("atlas." + region.id))
                }
                Section {
                    note("car", region.overview ? "journey.overview" :
                         region.id == "sa-riyadh-ruh" ? "road.available" : "coverage.tashkent")
                    if !region.overview {
                        note("door.left.hand.open", "coverage.doors")
                    }
                    note("car.side", "coverage.taxi")
                }
                Section {
                    DisclosureGroup(isExpanded: $detail) {
                        Text(verbatim: region.attribution).font(.footnote).textSelection(.enabled)
                    } label: {
                        Label(copy("atlas.sources"), systemImage: "info.circle")
                    }
                }
            }
            .listStyle(.insetGrouped)
            .navigationTitle(copy("coverage.title"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button(copy("common.done")) { dismiss() }.accessibilityIdentifier("coverage.close")
                }
            }
        }
        .presentationDetents([.medium, .large])
        .presentationDragIndicator(.visible)
        .task {
            guard !failed else { return }
            do {
                let source = try AtlasIndex(catalog: catalog, region: region)
                let value = try await source.coverage(at: center, zoom: zoom)
                try Task.checkCancellation()
                result = value
            } catch {
                if !Task.isCancelled { unreadable = true }
            }
        }
    }

    private func status(_ key: String, icon: String) -> some View {
        Label(copy(key), systemImage: icon)
            .font(.body.weight(.medium))
            .fixedSize(horizontal: false, vertical: true)
            .accessibilityIdentifier(key)
    }

    private func note(_ icon: String, _ key: String) -> some View {
        Label {
            Text(verbatim: copy(key)).font(.subheadline).fixedSize(horizontal: false, vertical: true)
        } icon: {
            Image(systemName: icon).foregroundStyle(.secondary)
        }
    }
}
