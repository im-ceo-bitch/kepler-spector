import SwiftUI
import UIKit
import CoreLocation
import PhotosUI
import ActivityKit

// The previous ProfileView filename is retained for cumulative updates.
enum SettingsDestination: String, Hashable, CaseIterable {
    case account, important, history, saved, payment, preferences, notifications, safety,
         privacy, support, general, appearance, language, accessibility, about, diagnostics, location

    static let groups: [[Self]] = [
        [.history, .payment, .saved, .preferences],
        [.notifications, .safety, .support],
        [.general, .appearance, .language, .accessibility],
        [.privacy, .about]
    ]

    var titleKey: String {
        switch self {
        case .account: return "settings.account"
        case .important: return "settings.important"
        case .history: return "profile.history"
        case .saved: return "profile.saved"
        case .payment: return "settings.paymentMethods"
        case .preferences: return "preferences.title"
        case .notifications: return "settings.notifications"
        case .safety: return "safety.title"
        case .privacy: return "profile.privacy"
        case .support: return "profile.support"
        case .general: return "settings.general"
        case .appearance: return "appearance.title"
        case .language: return "language.title"
        case .accessibility: return "settings.accessibility"
        case .about: return "settings.about"
        case .diagnostics: return "backend.title"
        case .location: return "settings.location"
        }
    }

    // Make nested controls discoverable without adding duplicate root rows.
    var searchKeys: [String] {
        switch self {
        case .account: return [titleKey, "settings.name", "settings.editPhoto", "profile.title"]
        case .notifications: return [titleKey, "settings.tripAlerts", "settings.liveActivity", "Live Activity", "Dynamic Island"]
        case .accessibility: return [titleKey, "settings.haptics", "settings.reduceMotion", "settings.reduceTransparency"]
        case .general: return [titleKey, "settings.satellite"]
        case .appearance: return [titleKey, "appearance.dark", "appearance.light"]
        default: return [titleKey]
        }
    }

    var symbol: String {
        switch self {
        case .account: return "person.crop.circle"
        case .important: return "exclamationmark.circle"
        case .history: return "clock.arrow.circlepath"
        case .saved: return "mappin"
        case .payment: return "creditcard.fill"
        case .preferences: return "slider.horizontal.3"
        case .notifications: return "bell.fill"
        case .safety: return "shield.lefthalf.filled"
        case .privacy: return "hand.raised.fill"
        case .support: return "headphones"
        case .general: return "gearshape.fill"
        case .appearance: return "circle.lefthalf.filled"
        case .language: return "globe"
        case .accessibility: return "accessibility"
        case .about: return "info.circle.fill"
        case .diagnostics: return "server.rack"
        case .location: return "location.fill"
        }
    }

    var tint: Color {
        switch self {
        case .history: return Color(uiColor: .systemIndigo)
        case .payment, .support: return Color(uiColor: .systemGreen)
        case .important, .notifications: return Color(uiColor: .systemRed)
        case .preferences, .general, .appearance, .about, .diagnostics: return Color(uiColor: .systemGray)
        case .account: return Color(uiColor: .systemTeal)
        default: return Color(uiColor: .systemBlue)
        }
    }
}

@MainActor
struct ProfileView: View {
    @ObservedObject var store: TripStore
    @ObservedObject var location: LocationProvider
    @EnvironmentObject private var preferences: AppPreferences
    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var scenePhase
    @StateObject private var notificationPreferences = NotificationPreferences()
    @State private var route: [SettingsDestination] = []
    @State private var search = ""
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.dynamicTypeSize) private var dynamicType

    private var query: String { search.trimmingCharacters(in: .whitespacesAndNewlines) }

    private var matches: [SettingsDestination] {
        let term = query
        return SettingsDestination.allCases.filter { page in
            page.searchKeys.contains { preferences.localized($0).localizedStandardContains(term) }
        }
    }

    private var notices: [SettingsNotice] {
        SettingsNotice.current(tripAlerts: preferences.tripAlertsEnabled,
                               notifications: notificationPreferences.permission,
                               location: location.authorizationStatus)
    }

    var body: some View {
        NavigationStack(path: $route) {
            List {
                if query.isEmpty {
                    Section {
                        NavigationLink(value: SettingsDestination.account) { accountRow }
                            .accessibilityIdentifier("settings.account")
                        NavigationLink(value: SettingsDestination.important) {
                            HStack(spacing: 12) {
                                Text("settings.important")
                                Spacer(minLength: 8)
                                if !notices.isEmpty {
                                    Text(verbatim: String(notices.count))
                                        .font(.subheadline.weight(.semibold).monospacedDigit())
                                        .foregroundStyle(Color.white)
                                        .padding(.horizontal, 7).padding(.vertical, 3)
                                        .frame(minWidth: 26, minHeight: 26)
                                        .background(Color(uiColor: .systemRed), in: Capsule())
                                        .contentTransition(reduceMotion ? .identity : .numericText())
                                        .transition(.opacity)
                                        .accessibilityLabel(Text("settings.importantCount"))
                                        .accessibilityValue(Text(verbatim: String(notices.count)))
                                }
                            }
                            .frame(minHeight: 44)
                            .animation(SpectorMotion.reveal(reduceMotion: reduceMotion), value: notices.count)
                        }
                        .accessibilityIdentifier("settings.important")
                    }
                    ForEach(Array(SettingsDestination.groups.enumerated()), id: \.offset) { _, group in
                        Section {
                            ForEach(group, id: \.self) { page in settingsLink(page) }
                        }
                    }
                } else {
                    let results = matches
                    if results.isEmpty {
                        ContentUnavailableView.search(text: query)
                            .listRowBackground(Color.clear)
                            .listRowSeparator(.hidden)
                    } else {
                        Section { ForEach(results, id: \.self) { settingsLink($0) } }
                    }
                }
            }
            .listStyle(.insetGrouped)
            .navigationTitle("profile.settings")
            .navigationBarTitleDisplayMode(.large)
            .searchable(text: $search, prompt: Text("settings.search"))
            .scrollDismissesKeyboard(.interactively)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button { dismiss() } label: {
                        Image(systemName: "xmark").fontWeight(.semibold)
                    }
                    .accessibilityLabel(Text("common.close"))
                }
            }
            .navigationDestination(for: SettingsDestination.self) { page in destination(page) }
            .accessibilityIdentifier("settings.root")
        }
        .task(id: scenePhase) {
            if scenePhase == .active { await notificationPreferences.refresh() }
        }
    }

    private var accountRow: some View {
        let layout = dynamicType.isAccessibilitySize
            ? AnyLayout(VStackLayout(alignment: .leading, spacing: 10))
            : AnyLayout(HStackLayout(spacing: 14))
        return layout {
            AccountAvatar(initials: preferences.initials, image: preferences.avatar, size: 60)
            VStack(alignment: .leading, spacing: 5) {
                if !preferences.cleanDisplayName.isEmpty {
                    Text(verbatim: preferences.cleanDisplayName).font(.title3.weight(.semibold)).lineLimit(2)
                } else {
                    Text("profile.guest").font(.title3.weight(.semibold))
                }
                Text("settings.accountSubtitle").font(.subheadline).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.vertical, 7)
        .accessibilityElement(children: .combine)
    }

    private func settingsLink(_ page: SettingsDestination) -> some View {
        NavigationLink(value: page) {
            SettingsRow(page: page, value: secondaryValue(page))
        }
        .accessibilityIdentifier("settings.link.\(page.rawValue)")
    }

    private func secondaryValue(_ page: SettingsDestination) -> String? {
        switch page {
        case .appearance: return preferences.localized(preferences.appearance.key)
        case .language: return preferences.language.title
        case .payment: return preferences.localized(store.payment.titleKey)
        default: return nil
        }
    }

    @ViewBuilder private func destination(_ page: SettingsDestination) -> some View {
        switch page {
        case .account: AccountSettingsView()
        case .important: ImportantSettingsView(notices: notices)
        case .history: TripHistoryView(store: store, onRepeat: { dismiss() })
        case .saved: SavedPlacesView(store: store, onUse: { dismiss() })
        case .payment: PaymentSettingsList(store: store)
        case .preferences: RidePreferencesList(store: store)
        case .notifications: NotificationSettingsView(model: notificationPreferences)
        case .safety: SettingsSafetyView(ride: store.ride, isDemo: store.isDemo)
        case .privacy: InfoView(kind: .privacy)
        case .support: InfoView(kind: .support)
        case .general: GeneralSettingsView(store: store)
        case .appearance: AppearanceSettingsView()
        case .language: LanguageSettingsView()
        case .accessibility: AccessibilitySettingsView()
        case .about: AboutSettingsView(isDemo: store.isDemo)
        case .diagnostics: BackendStatusView(store: store)
        case .location: LocationSettingsView(location: location)
        }
    }
}

struct SettingsRow: View {
    let page: SettingsDestination
    var value: String? = nil
    @ScaledMetric(relativeTo: .body) private var iconSize: CGFloat = 29
    @Environment(\.dynamicTypeSize) private var dynamicType

    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: page.symbol)
                .font(.system(size: min(22, iconSize * 0.55), weight: .semibold))
                .foregroundStyle(Color.white)
                .frame(width: min(iconSize, 42), height: min(iconSize, 42))
                .background(page.tint, in: RoundedRectangle(cornerRadius: min(iconSize, 42) * 0.24, style: .continuous))
                .accessibilityHidden(true)
            if let value {
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: 10) {
                        Text(LocalizedStringKey(page.titleKey)).fixedSize(horizontal: true, vertical: false)
                        Spacer(minLength: 0)
                        Text(verbatim: value).foregroundStyle(.secondary).fixedSize(horizontal: true, vertical: false)
                    }
                    VStack(alignment: .leading, spacing: 3) {
                        Text(LocalizedStringKey(page.titleKey))
                        Text(verbatim: value).font(.subheadline).foregroundStyle(.secondary)
                    }
                }
            } else {
                Text(LocalizedStringKey(page.titleKey))
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .frame(minHeight: dynamicType.isAccessibilitySize ? 52 : 38)
        .contentShape(Rectangle())
        .accessibilityElement(children: .combine)
    }
}

struct AccountAvatar: View {
    let initials: String?
    var image: UIImage? = nil
    var size: CGFloat = 60
    var body: some View {
        ZStack {
            Circle().fill(Color(uiColor: .secondarySystemFill))
            if let image {
                Image(uiImage: image).resizable().scaledToFill()
                    .frame(width: size, height: size).clipShape(Circle())
            } else if let initials {
                Text(verbatim: initials)
                    .font(.system(size: size * 0.36, weight: .semibold))
                    .lineLimit(1).minimumScaleFactor(0.6)
            } else {
                Image(systemName: "person.fill").font(.system(size: size * 0.4, weight: .medium))
                    .foregroundStyle(.secondary)
            }
        }
        .frame(width: size, height: size)
        .accessibilityHidden(true)
    }
}

@MainActor
private struct AccountSettingsView: View {
    @EnvironmentObject private var preferences: AppPreferences
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var draftName = ""
    @State private var loadedName = false
    @State private var selectedPhoto: PhotosPickerItem?
    @State private var photoError = false
    @State private var photoLoading = false
    @State private var confirmRemoval = false
    @FocusState private var nameFocused: Bool

    private var cleanDraft: String {
        String(draftName.trimmingCharacters(in: .whitespacesAndNewlines).prefix(60))
    }

    var body: some View {
        Form {
            Section {
                VStack(spacing: 7) {
                    AccountAvatar(initials: preferences.initials, image: preferences.avatar, size: 88)
                        .overlay {
                            if photoLoading {
                                Circle().fill(Color.spectorSurface.opacity(0.72))
                                ProgressView()
                            }
                        }
                        .animation(SpectorMotion.reveal(reduceMotion: reduceMotion), value: photoLoading)
                    Text(verbatim: preferences.cleanDisplayName.isEmpty ? preferences.localized("profile.guest") : preferences.cleanDisplayName)
                        .font(.title2.bold()).multilineTextAlignment(.center)
                    Text("settings.localAccount").font(.subheadline).foregroundStyle(.secondary)
                    PhotosPicker(selection: $selectedPhoto, matching: .images) {
                        Label("settings.editPhoto", systemImage: "photo")
                            .font(.subheadline.weight(.medium))
                            .frame(minHeight: 44)
                    }
                    .buttonStyle(.borderless)
                    .disabled(photoLoading)
                }
                .frame(maxWidth: .infinity).padding(.top, 8)
                .listRowBackground(Color.clear)
            }
            Section {
                TextField("settings.name", text: $draftName)
                    .textContentType(.name).textInputAutocapitalization(.words)
                    .focused($nameFocused)
                    .submitLabel(.done)
                    .onChange(of: draftName) { _, value in
                        if value.count > 60 { draftName = String(value.prefix(60)) }
                    }
                    .onSubmit(save)
                Button("settings.save", action: save)
                    .disabled(cleanDraft == preferences.cleanDisplayName)
                if preferences.avatar != nil {
                    Button("settings.removePhoto", role: .destructive) { confirmRemoval = true }
                        .disabled(photoLoading)
                        .confirmationDialog("settings.photoConfirm", isPresented: $confirmRemoval, titleVisibility: .visible) {
                            Button("settings.removePhoto", role: .destructive) { preferences.removeAvatar() }
                            Button("common.back", role: .cancel) {}
                        }
                }
            } header: { Text("settings.personalData") } footer: { Text("settings.localAccountDetail") }
            Section {
                NavigationLink(value: SettingsDestination.privacy) { SettingsRow(page: .privacy) }
                NavigationLink(value: SettingsDestination.safety) { SettingsRow(page: .safety) }
            }
        }
        .navigationTitle("settings.account")
        .navigationBarTitleDisplayMode(.inline)
        .scrollDismissesKeyboard(.interactively)
        .onAppear {
            guard !loadedName else { return }
            draftName = preferences.cleanDisplayName
            loadedName = true
        }
        .task(id: selectedPhoto) {
            guard let item = selectedPhoto else { return }
            photoLoading = true
            defer {
                if selectedPhoto == item {
                    photoLoading = false
                    selectedPhoto = nil
                }
            }
            do {
                guard let data = try await item.loadTransferable(type: Data.self) else {
                    if !Task.isCancelled { photoError = true }
                    return
                }
                try Task.checkCancellation()
                guard selectedPhoto == item else { return }
                let installed = try await preferences.importAvatar(data)
                if !installed { photoError = true }
            } catch {
                if !Task.isCancelled { photoError = true }
            }
        }
        .alert("common.error", isPresented: $photoError) {
            Button("common.ok", role: .cancel) { }
        } message: { Text("settings.photoError") }
    }
    private func save() {
        nameFocused = false
        let newName = cleanDraft
        draftName = newName
        guard newName != preferences.cleanDisplayName else { return }
        preferences.displayName = newName
        selectionHaptic()
    }
}

private struct ImportantSettingsView: View {
    let notices: [SettingsNotice]
    var body: some View {
        List {
            if notices.isEmpty {
                ContentUnavailableView("settings.noImportant", systemImage: "checkmark.circle",
                                       description: Text("settings.noImportantDetail"))
                    .listRowBackground(Color.clear)
            } else {
                Section {
                    ForEach(notices) { notice in
                        NavigationLink(value: notice == .notifications ? SettingsDestination.notifications : .location) {
                            Label {
                                Text(LocalizedStringKey(notice.titleKey))
                            } icon: {
                                Image(systemName: "exclamationmark.circle.fill").foregroundStyle(.red)
                            }
                            .frame(minHeight: 44)
                        }
                    }
                }
            }
        }
        .listStyle(.insetGrouped)
        .navigationTitle("settings.important")
        .navigationBarTitleDisplayMode(.inline)
    }
}

@MainActor
private struct NotificationSettingsView: View {
    @ObservedObject var model: NotificationPreferences
    @EnvironmentObject private var preferences: AppPreferences
    @Environment(\.openURL) private var openURL
    @Environment(\.scenePhase) private var scenePhase
    @AppStorage("spector.liveActivity") private var wantsLiveActivities = true
    @State private var activitiesAllowed = ActivityAuthorizationInfo().areActivitiesEnabled

    var body: some View {
        Form {
            Section {
                Toggle("settings.liveActivity", isOn: Binding(
                    get: { activitiesAllowed && wantsLiveActivities },
                    set: { wantsLiveActivities = $0 }
                ))
                .tint(.green)
                .disabled(!activitiesAllowed)
                .accessibilityIdentifier("settings.liveActivity")
                if !activitiesAllowed {
                    Label("settings.liveUnavailable", systemImage: "info.circle")
                        .font(.footnote).foregroundStyle(.secondary)
                    Button("settings.openSystem", action: openSystemSettings)
                }
            } footer: {
                Text("settings.liveDetail")
            }
            Section {
                Toggle("settings.tripAlerts", isOn: $preferences.tripAlertsEnabled)
                    .tint(.green).disabled(model.requesting)
                LabeledContent("settings.permission") {
                    Text(LocalizedStringKey(model.permission.titleKey))
                }
                if preferences.tripAlertsEnabled && model.permission == .notDetermined {
                    Button {
                        Task { await model.request() }
                    } label: {
                        HStack {
                            Text("settings.allowNotifications")
                            Spacer()
                            if model.requesting { ProgressView() }
                        }
                    }
                    .disabled(model.requesting)
                }
                if model.permission == .denied && activitiesAllowed {
                    Button("settings.openSystem", action: openSystemSettings)
                }
                if model.requestFailed && preferences.tripAlertsEnabled {
                    Text("settings.permissionFailed").font(.footnote).foregroundStyle(.secondary)
                }
            } footer: { Text("settings.alertsDemoDetail") }
        }
        .navigationTitle("settings.notifications")
        .navigationBarTitleDisplayMode(.inline)
        .task(id: scenePhase) {
            guard scenePhase == .active else { return }
            activitiesAllowed = ActivityAuthorizationInfo().areActivitiesEnabled
            await model.refresh()
        }
    }

    private func openSystemSettings() {
        if let url = URL(string: UIApplication.openSettingsURLString) { openURL(url) }
    }
}

@MainActor
private struct LocationSettingsView: View {
    @ObservedObject var location: LocationProvider
    @Environment(\.openURL) private var openURL
    var body: some View {
        Form {
            Section {
                LabeledContent("settings.permission") {
                    switch location.authorizationStatus {
                    case .authorizedAlways, .authorizedWhenInUse: Text("settings.permissionAllowed")
                    case .denied, .restricted: Text("settings.permissionDenied")
                    default: Text("settings.permissionPending")
                    }
                }
                Button("settings.openSystem") {
                    if let url = URL(string: UIApplication.openSettingsURLString) { openURL(url) }
                }
            } footer: { Text("privacy.location") }
        }
        .navigationTitle("settings.location")
        .navigationBarTitleDisplayMode(.inline)
    }
}

@MainActor
private struct GeneralSettingsView: View {
    @ObservedObject var store: TripStore
    @EnvironmentObject private var preferences: AppPreferences
    var body: some View {
        Form {
            Section {
                Toggle("settings.satellite", isOn: $store.satellite).tint(.green)
                NavigationLink(value: SettingsDestination.location) { SettingsRow(page: .location) }
            }
            Section {
                NavigationLink(value: SettingsDestination.appearance) {
                    SettingsRow(page: .appearance, value: preferences.localized(preferences.appearance.key))
                }
                NavigationLink(value: SettingsDestination.language) {
                    SettingsRow(page: .language, value: preferences.language.title)
                }
            }
        }
        .navigationTitle("settings.general")
        .navigationBarTitleDisplayMode(.inline)
    }
}

@MainActor
private struct SettingsChoice: View {
    let label: Text
    var symbol: String? = nil
    let selected: Bool
    let action: () -> Void
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        Button {
            guard !selected else { return }
            action()
            selectionHaptic()
        } label: {
            HStack(spacing: 12) {
                if let symbol {
                    Image(systemName: symbol).frame(width: 24).accessibilityHidden(true)
                }
                label
                Spacer(minLength: 8)
                Image(systemName: "checkmark")
                    .font(.body.weight(.semibold))
                    .opacity(selected ? 1 : 0)
                    .scaleEffect(reduceMotion || selected ? 1 : 0.84)
                    .animation(SpectorMotion.selection(reduceMotion: reduceMotion), value: selected)
                    .accessibilityHidden(true)
            }
            .foregroundStyle(Color.primary)
            .frame(minHeight: 44).contentShape(Rectangle())
        }
        .buttonStyle(SpectorPressStyle())
        .accessibilityAddTraits(selected ? .isSelected : [])
    }
}

@MainActor
private struct AppearanceSettingsView: View {
    @EnvironmentObject private var preferences: AppPreferences
    var body: some View {
        List(AppAppearance.allCases) { mode in
            SettingsChoice(label: Text(LocalizedStringKey(mode.key)), symbol: symbol(mode),
                           selected: preferences.appearance == mode) {
                preferences.appearance = mode
            }
        }
        .listStyle(.insetGrouped)
        .navigationTitle("appearance.title")
        .navigationBarTitleDisplayMode(.inline)
    }

    private func symbol(_ mode: AppAppearance) -> String {
        switch mode {
        case .system: return "circle.lefthalf.filled"
        case .light: return "sun.max.fill"
        case .dark: return "moon.fill"
        }
    }
}

@MainActor
private struct LanguageSettingsView: View {
    @EnvironmentObject private var preferences: AppPreferences
    var body: some View {
        List(AppLanguage.allCases) { language in
            SettingsChoice(label: Text(verbatim: language.title), selected: preferences.language == language) {
                preferences.language = language
            }
        }
        .listStyle(.insetGrouped)
        .navigationTitle("language.title")
        .navigationBarTitleDisplayMode(.inline)
    }
}

@MainActor
private struct AccessibilitySettingsView: View {
    @EnvironmentObject private var preferences: AppPreferences
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    var body: some View {
        Form {
            Section {
                Toggle("settings.haptics", isOn: $preferences.hapticsEnabled)
                    .tint(.green)
                    .onChange(of: preferences.hapticsEnabled) { _, enabled in
                        if enabled { selectionHaptic() }
                    }
            }
            Section {
                LabeledContent("settings.reduceMotion") { Text(LocalizedStringKey(reduceMotion ? "settings.on" : "settings.off")) }
                LabeledContent("settings.reduceTransparency") { Text(LocalizedStringKey(reduceTransparency ? "settings.on" : "settings.off")) }
            } footer: { Text("settings.accessibilityDetail") }
        }
        .navigationTitle("settings.accessibility")
        .navigationBarTitleDisplayMode(.inline)
    }
}

private struct SettingsSafetyView: View {
    let ride: Ride?
    let isDemo: Bool
    var body: some View {
        List {
            Section {
                Label("safety.checkCar", systemImage: "car.side")
                Label("safety.emergency", systemImage: "exclamationmark.shield")
                if let ride, isDemo {
                    ShareLink(item: "SPECTOR DEMO · \(ride.displayID)") {
                        Label("safety.shareDemo", systemImage: "square.and.arrow.up")
                    }
                }
            } footer: { Text("safety.disclaimer") }
            Section { NavigationLink(value: SettingsDestination.location) { SettingsRow(page: .location) } }
        }
        .navigationTitle("safety.title")
        .navigationBarTitleDisplayMode(.inline)
    }
}

private struct AboutSettingsView: View {
    let isDemo: Bool

    private var version: String {
        let short = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "—"
        if let build = Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String {
            return "\(short) (\(build))"
        }
        return short
    }

    var body: some View {
        List {
            Section {
                VStack(spacing: 12) {
                    SpectorWordmark(width: 180)
                    Text(verbatim: "SPEED · SAFETY · SYSTEM")
                        .font(.caption).tracking(1.5).foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)
                }
                .frame(maxWidth: .infinity).padding(.vertical, 18)
                LabeledContent("profile.version", value: version)
                if isDemo { DemoNotice() }
            }
            Section {
                NavigationLink(value: SettingsDestination.diagnostics) { SettingsRow(page: .diagnostics) }
                NavigationLink(value: SettingsDestination.privacy) { SettingsRow(page: .privacy) }
            }
        }
        .navigationTitle("settings.about")
        .navigationBarTitleDisplayMode(.inline)
    }
}

@MainActor
private struct SavedPlacesView: View {
    @ObservedObject var store: TripStore
    let onUse: () -> Void
    @State private var adding = false
    @State private var error: DraftEditError?
    @StateObject private var location = LocationProvider()

    var body: some View {
        List {
            if store.savedPlaces.isEmpty {
                ContentUnavailableView("profile.noSaved", systemImage: "bookmark")
                    .listRowBackground(Color.clear)
            } else {
                Section {
                    ForEach(store.savedPlaces) { place in
                        Menu {
                            Button { use(place, for: .destination) } label: {
                                Label("settings.addressUse", systemImage: "flag.fill")
                            }
                            Button { use(place, for: .pickup) } label: {
                                Label("settings.addressFrom", systemImage: "circle.inset.filled")
                            }
                        } label: {
                            HStack(spacing: 12) {
                                Image(systemName: "bookmark").foregroundStyle(.secondary)
                                    .accessibilityHidden(true)
                                PlaceLabel(place: place)
                                Spacer(minLength: 4)
                                Image(systemName: "ellipsis.circle").foregroundStyle(.secondary)
                                    .accessibilityHidden(true)
                            }
                            .foregroundStyle(.primary)
                            .frame(minHeight: 44)
                            .contentShape(Rectangle())
                        }
                        .disabled(store.ride != nil || store.actionBusy)
                    }
                    .onDelete { store.savedPlaces.remove(atOffsets: $0) }
                }
            }
            Section {
                Button { adding = true } label: { Label("profile.addSaved", systemImage: "plus") }
            } footer: { Text("settings.savedSession") }
        }
        .listStyle(.insetGrouped)
        .navigationTitle("profile.saved")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                EditButton()
            }
        }
        .sheet(isPresented: $adding) {
            AddressSearchView(store: store, location: location, target: .saved)
                .presentationDragIndicator(.visible)
        }
        .alert("common.error", isPresented: Binding(get: { error != nil }, set: { if !$0 { error = nil } })) {
            Button("common.ok", role: .cancel) {}
        } message: { Text(LocalizedStringKey(error?.titleKey ?? "booking.editUnavailable")) }
    }

    private func use(_ place: RidePlace, for target: AddressTarget) {
        if let issue = store.applyAddress(place, target: target) { error = issue; return }
        selectionHaptic()
        onUse()
    }
}

private struct PlaceLabel: View {
    let place: RidePlace
    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(verbatim: place.name).font(.body.weight(.medium))
            if !place.detail.isEmpty {
                Text(verbatim: place.detail).font(.subheadline).foregroundStyle(.secondary)
            }
        }
        .multilineTextAlignment(.leading)
        .accessibilityElement(children: .combine)
    }
}

@MainActor
private struct TripHistoryView: View {
    @ObservedObject var store: TripStore
    let onRepeat: () -> Void

    var body: some View {
        List {
            if store.history.isEmpty {
                ContentUnavailableView("history.empty", systemImage: "clock.arrow.circlepath",
                                       description: Text("history.emptyDetail"))
                    .listRowBackground(Color.clear)
            }
            ForEach(store.history) { ride in
                NavigationLink {
                    TripSummaryView(ride: ride, store: store, onRepeat: onRepeat)
                } label: {
                    VStack(alignment: .leading, spacing: 6) {
                        Text(verbatim: ride.request.draft.destination?.name ?? "—")
                            .font(.headline)
                        ViewThatFits(in: .horizontal) {
                            HStack(spacing: 8) {
                                phase(ride).fixedSize(horizontal: true, vertical: false)
                                Spacer(minLength: 0)
                                date(ride).fixedSize(horizontal: true, vertical: false)
                            }
                            VStack(alignment: .leading, spacing: 4) { phase(ride); date(ride) }
                        }
                        .font(.subheadline).foregroundStyle(.secondary)
                        if ride.phase == .completed {
                            Text(verbatim: ride.request.quote.total.display)
                                .font(.subheadline.weight(.medium).monospacedDigit())
                        }
                    }
                    .padding(.vertical, 5)
                    .accessibilityElement(children: .combine)
                }
            }
        }
        .listStyle(.insetGrouped)
        .navigationTitle("profile.history")
        .navigationBarTitleDisplayMode(.inline)
    }

    private func phase(_ ride: Ride) -> some View {
        Text(LocalizedStringKey(ride.phase.titleKey))
    }

    private func date(_ ride: Ride) -> some View {
        Text(ride.createdAt, format: .dateTime.day().month(.abbreviated).year().hour().minute())
    }
}

@MainActor
private struct TripSummaryView: View {
    let ride: Ride
    @ObservedObject var store: TripStore
    let onRepeat: () -> Void
    @Environment(\.dynamicTypeSize) private var dynamicType

    private var summaryLayout: AnyLayout {
        dynamicType.isAccessibilitySize
            ? AnyLayout(VStackLayout(alignment: .leading, spacing: 10))
            : AnyLayout(HStackLayout(spacing: 12))
    }

    var body: some View {
        List {
            Section {
                summaryLayout {
                    VehicleArtwork(fare: ride.request.quote.fare).frame(width: 88)
                    VStack(alignment: .leading, spacing: 4) {
                        Text(LocalizedStringKey(ride.phase.titleKey)).font(.headline)
                        Text(verbatim: ride.request.quote.fare.title).font(.subheadline).foregroundStyle(.secondary)
                    }
                }
                LabeledContent("history.id", value: ride.displayID)
                LabeledContent("settings.tripDate") {
                    Text(ride.createdAt, format: .dateTime.day().month(.abbreviated).year().hour().minute())
                }
                if let stars = ride.rating {
                    LabeledContent("settings.rating", value: "\(stars)/5")
                }
            }

            Section("booking.routeTitle") {
                point(ride.request.draft.pickup, title: "address.pickup")
                ForEach(ride.request.draft.stops) { point($0, title: "address.stop") }
                if let destination = ride.request.draft.destination {
                    point(destination, title: "address.destination")
                }
            }

            Section {
                LabeledContent("payment.title") { Text(LocalizedStringKey(ride.request.payment.titleKey)) }
                LabeledContent(LocalizedStringKey(ride.phase == .cancelled ? "settings.quotedPrice" : "history.total"),
                               value: ride.request.quote.total.display)
                if store.isDemo { DemoNotice() }
            } footer: {
                if store.isDemo { Text("history.noReceipt") }
            }

            Section {
                Button {
                    store.repeatTrip(ride)
                    onRepeat()
                } label: {
                    Label("history.repeat", systemImage: "arrow.clockwise")
                }
                .disabled(store.ride != nil || store.actionBusy || !ride.request.draft.isValid)
                if store.isDemo {
                    ShareLink(item: "SPECTOR DEMO · \(ride.displayID)") {
                        Label("history.share", systemImage: "square.and.arrow.up")
                    }
                }
            }
        }
        .navigationTitle("history.details")
        .navigationBarTitleDisplayMode(.inline)
    }

    private func point(_ place: RidePlace, title: LocalizedStringKey) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title).font(.caption).foregroundStyle(.secondary)
            PlaceLabel(place: place)
        }
        .padding(.vertical, 2)
    }
}

@MainActor
private struct InfoView: View {
    enum Kind: Equatable { case privacy, support }
    let kind: Kind

    var body: some View {
        List {
            if kind == .privacy {
                Section {
                    Label("privacy.location", systemImage: "location")
                    Label("settings.localData", systemImage: "iphone")
                    Label("home.privacy", systemImage: "house")
                    Label("privacy.backend", systemImage: "map")
                }
                Section {
                    NavigationLink(value: SettingsDestination.location) { SettingsRow(page: .location) }
                    NavigationLink(value: SettingsDestination.notifications) { SettingsRow(page: .notifications) }
                }
            } else {
                Section {
                    Label("support.demo", systemImage: "headphones")
                    Label("support.emergency", systemImage: "exclamationmark.shield")
                }
                Section {
                    NavigationLink(value: SettingsDestination.safety) { SettingsRow(page: .safety) }
                }
            }
        }
        .listStyle(.insetGrouped)
        .navigationTitle(LocalizedStringKey(kind == .privacy ? "profile.privacy" : "profile.support"))
        .navigationBarTitleDisplayMode(.inline)
    }
}

@MainActor
private struct BackendStatusView: View {
    @ObservedObject var store: TripStore
    @State private var url = ""
    @State private var pairCode = ""
    @State private var pairing = false
    @State private var pairingError: String?
    @State private var confirmingDisconnect = false
    @State private var checking: URL?
    @State private var result: BackendHealthClient.Result?
    @State private var failed = false
    @FocusState private var editing: Bool

    private var endpoint: URL? {
        let trimmed = url.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let value = URL(string: trimmed), PassengerClient.acceptsOrigin(value) else { return nil }
        return value
    }

    var body: some View {
        Form {
            Section {
                TextField("https://", text: $url)
                    .keyboardType(.URL).textInputAutocapitalization(.never).autocorrectionDisabled()
                    .accessibilityLabel(Text("backend.origin"))
                    .accessibilityIdentifier("backend.origin")
                    .focused($editing)
                    .submitLabel(.go)
                    .onSubmit(check)
                    .onChange(of: url) { _, _ in
                        checking = nil
                        result = nil
                        failed = false
                    }
                if !url.isEmpty && endpoint == nil && !editing {
                    Text("settings.invalidURL").font(.footnote).foregroundStyle(.secondary)
                }
                Button(action: check) {
                    HStack {
                        Text("backend.check")
                        Spacer()
                        if checking != nil { ProgressView() }
                    }
                    .frame(minHeight: 44)
                    .contentShape(Rectangle())
                }
                .disabled(checking != nil || endpoint == nil)
            } footer: { Text("backend.explanation") }

            Section {
                if let service = store.passengerService {
                    Label("backend.paired", systemImage: "checkmark.shield")
                    Text(verbatim: service.client.origin.absoluteString)
                        .font(.footnote).foregroundStyle(.secondary)
                    if !service.session.map.labelsAvailable {
                        Label("backend.noMapLabels", systemImage: "text.bubble")
                            .font(.footnote).foregroundStyle(.secondary)
                    }
                }
                SecureField("backend.code", text: $pairCode)
                    .textInputAutocapitalization(.never).autocorrectionDisabled()
                    .accessibilityIdentifier("backend.code")
                Button(action: connect) {
                    HStack {
                        Text("backend.pair")
                        Spacer()
                        if pairing { ProgressView() }
                    }
                    .frame(minHeight: 44)
                }
                .disabled(pairing || endpoint == nil || pairCode.isEmpty || store.ride != nil)
                .accessibilityIdentifier("backend.pair")
                if store.passengerConfigured {
                    Button("backend.disconnect", role: .destructive) { confirmingDisconnect = true }
                        .disabled(pairing || store.ride != nil)
                }
                if let pairingError {
                    Label(LocalizedStringKey(pairingError), systemImage: "exclamationmark.circle")
                        .foregroundStyle(.secondary)
                }
            } header: {
                Text("backend.sandbox")
            } footer: {
                Text("backend.pairExplanation")
            }

            if let result {
                Section("backend.status") {
                    Label(LocalizedStringKey(result.isReady ? "backend.ready" : "backend.notReady"),
                          systemImage: result.isReady ? "checkmark.circle" : "exclamationmark.circle")
                    LabeledContent("/health/live", value: String(result.liveStatus))
                    LabeledContent("/health/ready", value: String(result.readyStatus))
                }
            }
            if failed {
                Section { Label("backend.failed", systemImage: "exclamationmark.triangle").foregroundStyle(.secondary) }
            }
        }
        .navigationTitle("backend.title")
        .navigationBarTitleDisplayMode(.inline)
        .scrollDismissesKeyboard(.interactively)
        .onAppear { if url.isEmpty { url = store.passengerOrigin?.absoluteString ?? "" } }
        .confirmationDialog("backend.disconnectQuestion", isPresented: $confirmingDisconnect, titleVisibility: .visible) {
            Button("backend.disconnect", role: .destructive) {
                Task {
                    do { try await store.disconnectPassenger() }
                    catch { pairingError = TripStore.key(for: error) }
                }
            }
            Button("common.back", role: .cancel) {}
        }
        .task(id: checking) {
            guard let target = checking else { return }
            defer { if !Task.isCancelled && checking == target { checking = nil } }
            do {
                let value = try await BackendHealthClient().check(baseURL: target)
                try Task.checkCancellation()
                if checking == target { result = value }
            } catch {
                if !Task.isCancelled, checking == target { failed = true }
            }
        }
    }

    private func connect() {
        guard !pairing, let endpoint else { return }
        editing = false
        pairing = true
        pairingError = nil
        let code = pairCode.trimmingCharacters(in: .whitespacesAndNewlines)
        Task {
            defer { pairing = false }
            do {
                try await store.connectPassenger(origin: endpoint, code: code)
                pairCode = ""
            } catch { pairingError = TripStore.key(for: error) }
        }
    }

    private func check() {
        editing = false
        guard checking == nil, let endpoint else { return }
        result = nil
        failed = false
        checking = endpoint
    }
}
