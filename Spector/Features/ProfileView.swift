import SwiftUI

@MainActor
struct ProfileView: View {
    @ObservedObject var store: TripStore
    @EnvironmentObject private var preferences: AppPreferences
    @Environment(\.dismiss) private var dismiss
    @Environment(\.colorScheme) private var scheme
    @State private var modal: ProfileModal?
    private enum ProfileModal: String, Identifiable { case payment, preferences; var id: String { rawValue } }
    var body: some View {
        NavigationStack {
            List {
                Section {
                    HStack(spacing: 13) {
                        Image(SpectorArtwork.mark(for: scheme)).resizable().scaledToFit().frame(width: 52, height: 52).clipShape(RoundedRectangle(cornerRadius: 17))
                        VStack(alignment: .leading, spacing: 5) { Text("profile.guest").font(.headline); DemoNotice() }
                    }.padding(.vertical, 7)
                }
                Section("profile.mobility") {
                    NavigationLink { TripHistoryView(store: store) } label: { SectionRow(icon: "clock.arrow.circlepath", title: "profile.history") }
                    NavigationLink { SavedPlacesView(store: store) } label: { SectionRow(icon: "bookmark", title: "profile.saved") }
                    Button { modal = .payment } label: { SectionRow(icon: "creditcard", title: "payment.title") }
                    Button { modal = .preferences } label: { SectionRow(icon: "slider.horizontal.3", title: "preferences.title") }
                }
                Section("profile.settings") {
                    Picker(selection: $preferences.appearance) { ForEach(AppAppearance.allCases) { mode in Text(LocalizedStringKey(mode.key)).tag(mode) } } label: { Label("appearance.title", systemImage: "circle.lefthalf.filled") }
                    Picker(selection: $preferences.language) { ForEach(AppLanguage.allCases) { language in Text(verbatim: language.title).tag(language) } } label: { Label("language.title", systemImage: "globe") }
                    NavigationLink { InfoView(kind: .privacy) } label: { SectionRow(icon: "hand.raised", title: "profile.privacy") }
                    NavigationLink { InfoView(kind: .support) } label: { SectionRow(icon: "questionmark.circle", title: "profile.support") }
                }
                Section("profile.developer") {
                    NavigationLink { BackendStatusView() } label: { SectionRow(icon: "server.rack", title: "backend.title") }
                    HStack { Text("profile.version"); Spacer(); Text(verbatim: Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "0.2.0").foregroundStyle(.secondary) }
                }
            }.navigationTitle("profile.title").navigationBarTitleDisplayMode(.inline)
                .toolbar { ToolbarItem(placement: .confirmationAction) { Button("common.done") { dismiss() } } }
        }.sheet(item: $modal) { item in
            switch item { case .payment: PaymentPicker(store: store); case .preferences: RidePreferencesView(store: store) }
        }
    }
}

@MainActor
private struct SavedPlacesView: View {
    @ObservedObject var store: TripStore
    @State private var adding = false
    @StateObject private var location = LocationProvider()
    var body: some View {
        List {
            if store.savedPlaces.isEmpty { ContentUnavailableView("profile.noSaved", systemImage: "bookmark") }
            ForEach(store.savedPlaces) { place in
                VStack(alignment: .leading, spacing: 4) { Text(verbatim: place.name).font(.headline); Text(verbatim: place.detail).font(.caption).foregroundStyle(.secondary) }
            }.onDelete { offsets in store.savedPlaces.remove(atOffsets: offsets) }
            Button { adding = true } label: { Label("profile.addSaved", systemImage: "plus") }
        }.navigationTitle("profile.saved").toolbar { EditButton() }
            .sheet(isPresented: $adding) { AddressSearchView(store: store, location: location, target: .saved) }
    }
}

@MainActor
private struct TripHistoryView: View {
    @ObservedObject var store: TripStore
    var body: some View {
        List {
            if store.history.isEmpty { ContentUnavailableView("history.empty", systemImage: "clock.arrow.circlepath", description: Text("history.emptyDetail")) }
            ForEach(store.history) { ride in
                NavigationLink { TripSummaryView(ride: ride, store: store) } label: {
                    VStack(alignment: .leading, spacing: 5) {
                        HStack { Text(verbatim: ride.request.draft.destination?.name ?? "—").font(.headline); Spacer(); Text(verbatim: ride.request.quote.total.display).font(.subheadline.monospacedDigit()) }
                        HStack { Text(LocalizedStringKey(ride.phase.titleKey)); Spacer(); Text(ride.createdAt, style: .date) }.font(.caption).foregroundStyle(.secondary)
                    }.padding(.vertical, 5)
                }
            }
        }.navigationTitle("profile.history")
    }
}

@MainActor
private struct TripSummaryView: View {
    let ride: Ride
    @ObservedObject var store: TripStore
    @Environment(\.dismiss) private var dismiss
    var body: some View {
        List {
            Section { DemoNotice(); LabeledContent("history.id", value: ride.displayID); LabeledContent("fare.choose", value: ride.request.quote.fare.title); LabeledContent("history.total", value: ride.request.quote.total.display); Text(LocalizedStringKey(ride.phase.titleKey)); if let stars = ride.rating { LabeledContent("ride.rate", value: "\(stars)/5") } }
            Section("address.pickup") { Text(verbatim: ride.request.draft.pickup.name) }
            Section("address.destination") { if let destination = ride.request.draft.destination { Text(verbatim: destination.name) } }
            if !ride.request.draft.stops.isEmpty { Section("address.stop") { ForEach(ride.request.draft.stops) { Text(verbatim: $0.name) } } }
            Section { Button("history.repeat") { store.repeatTrip(ride); dismiss() }.disabled(store.ride != nil || store.actionBusy); ShareLink(item: "SPECTOR DEMO · \(ride.displayID) · \(ride.request.quote.total.display)") { Label("history.share", systemImage: "square.and.arrow.up") } } footer: { Text("history.noReceipt") }
        }.navigationTitle("history.details")
    }
}

@MainActor
private struct InfoView: View {
    enum Kind: Equatable { case privacy, support }
    let kind: Kind
    var body: some View {
        List {
            if kind == .privacy { Section("profile.privacy") { Text("privacy.location"); Text("privacy.demoData"); Text("privacy.backend") } }
            else { Section("profile.support") { Text("support.demo"); Text("support.emergency") } }
        }.navigationTitle(kind == .privacy ? "profile.privacy" : "profile.support")
    }
}

@MainActor
private struct BackendStatusView: View {
    @State private var url = ""
    @State private var busy = false
    @State private var result: BackendHealthClient.Result?
    @State private var failed = false
    var body: some View {
        Form {
            Section("backend.title") {
                Text("backend.explanation").font(.footnote).foregroundStyle(.secondary)
                TextField("https://", text: $url).keyboardType(.URL).textInputAutocapitalization(.never).autocorrectionDisabled()
                Button {
                    guard !busy, let baseURL = URL(string: url.trimmingCharacters(in: .whitespacesAndNewlines)) else { return }
                    busy = true; result = nil; failed = false
                    Task {
                        defer { busy = false }
                        do { result = try await BackendHealthClient().check(baseURL: baseURL) } catch { failed = true }
                    }
                } label: { HStack { Text("backend.check"); Spacer(); if busy { ProgressView() } } }.disabled(busy || !url.lowercased().hasPrefix("https://"))
            }
            if let result {
                Section("backend.status") {
                    LabeledContent("/health/live", value: String(result.liveStatus)); LabeledContent("/health/ready", value: String(result.readyStatus))
                    Label(result.isReady ? "backend.ready" : "backend.notReady", systemImage: result.isReady ? "checkmark.circle" : "exclamationmark.circle")
                }
            }
            if failed { Section { Label("backend.failed", systemImage: "exclamationmark.triangle").foregroundStyle(.secondary) } }
        }.navigationTitle("backend.title")
    }
}
