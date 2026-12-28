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
    @Environment(\.locale) private var copyLocale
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

    init(store: TripStore, location: LocationProvider, initialDestination: SettingsDestination? = nil) {
        self.store = store
        self.location = location
        _route = State(initialValue: initialDestination.map { [$0] } ?? [])
    }

    private var query: String { search.trimmingCharacters(in: .whitespacesAndNewlines) }

    private var matches: [SettingsDestination] {
        let term = query
        return SettingsDestination.allCases.filter { page in
            page.searchKeys.contains { preferences.localized($0).localizedStandardContains(term) }
        }
    }

    private var notices: [SettingsNotice] {
        SettingsNotice.current(tripAlerts: false,
                               notifications: notificationPreferences.permission,
                               location: location.authorizationStatus)
    }

    var body: some View {
        NavigationStack(path: $route) {
            SettingsCanvas {
                if query.isEmpty {
                    TripCard(radius: SpectorDesign.Radius.hero) {
                        NavigationLink(value: SettingsDestination.account) { accountRow }
                            .buttonStyle(SpectorPressStyle())
                            .accessibilityIdentifier("settings.account")
                    }
                    TripCard(radius: SpectorDesign.Radius.compact) {
                        NavigationLink(value: SettingsDestination.diagnostics) {
                            SettingsRow(page: .diagnostics, value: preferences.localized(connectionStatusKey), showsChevron: true)
                        }
                        .buttonStyle(SpectorPressStyle())
                        .accessibilityIdentifier("settings.connection")
                    }
                    if !notices.isEmpty {
                        SettingsGroup {
                            NavigationLink(value: SettingsDestination.important) {
                                HStack(spacing: 10) {
                                    SettingsRow(page: .important)
                                    Text(verbatim: String(notices.count))
                                        .font(.subheadline.weight(.semibold).monospacedDigit())
                                        .padding(.horizontal, 10).padding(.vertical, 5)
                                        .background(Color(uiColor: .systemRed).opacity(0.12), in: Capsule())
                                        .foregroundStyle(Color(uiColor: .systemRed))
                                        .accessibilityLabel(Text(verbatim: SpectorCopy.text("settings.importantCount", locale: copyLocale)))
                                        .accessibilityValue(Text(verbatim: String(notices.count)))
                                    SettingsChevron()
                                }
                            }.buttonStyle(SpectorPressStyle())
                            .accessibilityIdentifier("settings.important")
                        }
                    }
                    ForEach(Array(SettingsDestination.groups.enumerated()), id: \.offset) { _, group in
                        SettingsGroup {
                            ForEach(group, id: \.self) { page in
                                settingsLink(page)
                                if page != group.last { Divider() }
                            }
                        }
                    }
                } else if matches.isEmpty {
                    ContentUnavailableView.search(text: query)
                        .frame(maxWidth: .infinity)
                } else {
                    SettingsGroup {
                        ForEach(matches, id: \.self) { page in
                            settingsLink(page)
                            if page != matches.last { Divider() }
                        }
                    }
                }
            }
            .navigationTitle(SpectorCopy.text("profile.settings", locale: copyLocale))
            .navigationBarTitleDisplayMode(.large)
            .searchable(text: $search, prompt: Text(verbatim: SpectorCopy.text("settings.search", locale: copyLocale)))
            .scrollDismissesKeyboard(.interactively)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button { dismiss() } label: {
                        Image(systemName: "xmark").fontWeight(.semibold)
                    }
                    .accessibilityLabel(Text(verbatim: SpectorCopy.text("common.close", locale: copyLocale)))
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
                    Text(verbatim: SpectorCopy.text("profile.guest", locale: copyLocale)).font(.title3.weight(.semibold))
                }
                Text(verbatim: SpectorCopy.text("settings.accountSubtitle", locale: copyLocale)).font(.subheadline).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            SettingsChevron()
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.vertical, 7)
        .accessibilityElement(children: .combine)
    }

    private func settingsLink(_ page: SettingsDestination) -> some View {
        NavigationLink(value: page) {
            SettingsRow(page: page, value: secondaryValue(page), showsChevron: true)
        }
        .buttonStyle(SpectorPressStyle())
        .accessibilityIdentifier("settings.link.\(page.rawValue)")
    }

    private var connectionStatusKey: String {
        if store.connectionChangePending { return "backend.restart" }
        guard let connection = store.connection else { return "backend.localDemo" }
        if store.hasExpiredPairing { return "backend.pairingExpired" }
        if store.recoveryFailed { return "backend.recoveryRequired" }
        return "backend.sandbox"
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
        case .about: AboutSettingsView(connected: store.isConnected)
        case .diagnostics: BackendStatusView(store: store)
        case .location: LocationSettingsView(location: location)
        }
    }
}

struct SettingsRow: View {
    @Environment(\.locale) private var copyLocale
    let page: SettingsDestination
    var value: String? = nil
    var showsChevron = false
    @ScaledMetric(relativeTo: .body) private var iconSize: CGFloat = 38
    @Environment(\.dynamicTypeSize) private var dynamicType

    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: page.symbol)
                .font(.system(size: min(22, iconSize * 0.55), weight: .semibold))
                .foregroundStyle(Color.primary)
                .frame(width: min(iconSize, 44), height: min(iconSize, 44))
                .background(Color.spectorSurface, in: Circle())
                .accessibilityHidden(true)
            if let value {
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: 10) {
                        Text(verbatim: SpectorCopy.text(page.titleKey, locale: copyLocale)).fixedSize(horizontal: true, vertical: false)
                        Spacer(minLength: 0)
                        Text(verbatim: value).foregroundStyle(.secondary).fixedSize(horizontal: true, vertical: false)
                    }
                    VStack(alignment: .leading, spacing: 3) {
                        Text(verbatim: SpectorCopy.text(page.titleKey, locale: copyLocale))
                        Text(verbatim: value).font(.subheadline).foregroundStyle(.secondary)
                    }
                }
            } else {
                Text(verbatim: SpectorCopy.text(page.titleKey, locale: copyLocale))
            }
            if showsChevron {
                Spacer(minLength: 0)
                SettingsChevron()
            }
        }
        .foregroundStyle(Color.primary)
        .frame(maxWidth: .infinity, alignment: .leading)
        .frame(minHeight: 52)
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
    @Environment(\.locale) private var copyLocale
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
        SettingsCanvas {
            TripCard(radius: SpectorDesign.Radius.hero) {
                VStack(spacing: 12) {
                    AccountAvatar(initials: preferences.initials, image: preferences.avatar, size: 96)
                        .overlay {
                            if photoLoading {
                                Circle().fill(Color.spectorSurface.opacity(0.72))
                                ProgressView()
                            }
                        }
                    Text(verbatim: preferences.cleanDisplayName.isEmpty ? preferences.localized("profile.guest") : preferences.cleanDisplayName)
                        .font(.title2.bold()).multilineTextAlignment(.center)
                    Text(verbatim: SpectorCopy.text("settings.localAccount", locale: copyLocale))
                        .font(.subheadline).foregroundStyle(.secondary)
                    PhotosPicker(selection: $selectedPhoto, matching: .images) {
                        SettingsActionLabel(title: "settings.editPhoto", symbol: "photo")
                    }
                    .buttonStyle(SpectorPressStyle()).disabled(photoLoading)
                }.frame(maxWidth: .infinity)
            }
            SettingsGroup("settings.personalData") {
                TextField(SpectorCopy.text("settings.name", locale: copyLocale), text: $draftName)
                    .textContentType(.name).textInputAutocapitalization(.words)
                    .focused($nameFocused).submitLabel(.done)
                    .padding(14).background(Color.spectorSurface, in: SpectorDesign.card(SpectorDesign.Radius.compact))
                    .onChange(of: draftName) { _, value in
                        if value.count > 60 { draftName = String(value.prefix(60)) }
                    }.onSubmit(save)
                SpectorPrimaryButton(title: "settings.save", enabled: cleanDraft != preferences.cleanDisplayName) { save() }
                if preferences.avatar != nil {
                    SpectorDestructiveButton(title: "settings.removePhoto", enabled: !photoLoading) { confirmRemoval = true }
                }
                TripInlineNotice(title: "settings.localAccountDetail", symbol: "iphone")
            }
            SettingsGroup {
                NavigationLink(value: SettingsDestination.privacy) { SettingsRow(page: .privacy, showsChevron: true) }
                    .buttonStyle(SpectorPressStyle())
                Divider()
                NavigationLink(value: SettingsDestination.safety) { SettingsRow(page: .safety, showsChevron: true) }
                    .buttonStyle(SpectorPressStyle())
            }
        }
        .confirmationDialog(SpectorCopy.text("settings.photoConfirm", locale: copyLocale), isPresented: $confirmRemoval, titleVisibility: .visible) {
            Button(SpectorCopy.text("settings.removePhoto", locale: copyLocale), role: .destructive) { preferences.removeAvatar() }
            Button(SpectorCopy.text("common.back", locale: copyLocale), role: .cancel) {}
        }
        .navigationTitle(SpectorCopy.text("settings.account", locale: copyLocale))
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
        .alert(SpectorCopy.text("common.error", locale: copyLocale), isPresented: $photoError) {
            Button(SpectorCopy.text("common.ok", locale: copyLocale), role: .cancel) { }
        } message: { Text(verbatim: SpectorCopy.text("settings.photoError", locale: copyLocale)) }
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
    @Environment(\.locale) private var copyLocale
    let notices: [SettingsNotice]
    var body: some View {
        SettingsCanvas {
            if notices.isEmpty {
                TripCard {
                    ContentUnavailableView(SpectorCopy.text("settings.noImportant", locale: copyLocale), systemImage: "checkmark.circle",
                        description: Text(verbatim: SpectorCopy.text("settings.noImportantDetail", locale: copyLocale)))
                }
            } else {
                SettingsGroup {
                    ForEach(notices) { notice in
                        NavigationLink(value: notice == .notifications ? SettingsDestination.notifications : .location) {
                            HStack {
                                TripInlineNotice(title: notice.titleKey, symbol: "exclamationmark.circle", warning: true)
                                SettingsChevron()
                            }.frame(minHeight: 52)
                        }.buttonStyle(SpectorPressStyle())
                        if notice != notices.last { Divider() }
                    }
                }
            }
        }
        .navigationTitle(SpectorCopy.text("settings.important", locale: copyLocale))
        .navigationBarTitleDisplayMode(.inline)
    }
}

@MainActor
private struct NotificationSettingsView: View {
    @Environment(\.locale) private var copyLocale
    @ObservedObject var model: NotificationPreferences
    @EnvironmentObject private var preferences: AppPreferences
    @Environment(\.openURL) private var openURL
    @Environment(\.scenePhase) private var scenePhase
    @AppStorage("spector.liveActivity") private var wantsLiveActivities = true
    @State private var activitiesAllowed = ActivityAuthorizationInfo().areActivitiesEnabled

    var body: some View {
        SettingsCanvas {
            SettingsGroup {
                Toggle(SpectorCopy.text("settings.liveActivity", locale: copyLocale), isOn: Binding(
                    get: { activitiesAllowed && wantsLiveActivities },
                    set: { wantsLiveActivities = $0 }
                ))
                .tint(.primary).frame(minHeight: 48)
                .disabled(!activitiesAllowed)
                .accessibilityIdentifier("settings.liveActivity")
                TripInlineNotice(title: "settings.liveDetail")
                if !activitiesAllowed {
                    TripInlineNotice(title: "settings.liveUnavailable", warning: true)
                    Button(action: openSystemSettings) {
                        SettingsActionLabel(title: "settings.openSystem", symbol: "gear")
                    }.buttonStyle(SpectorPressStyle())
                }
            }
            SettingsGroup {
                TripSectionTitle(title: "settings.tripAlerts")
                TripInlineNotice(title: "settings.pushUnavailable", symbol: "bell.slash")
                LabeledContent(SpectorCopy.text("settings.permission", locale: copyLocale)) {
                    Text(verbatim: SpectorCopy.text(model.permission.titleKey, locale: copyLocale))
                }
                if model.permission == .denied {
                    Button(action: openSystemSettings) {
                        SettingsActionLabel(title: "settings.openSystem", symbol: "gear")
                    }.buttonStyle(SpectorPressStyle())
                }
            }
        }
        .navigationTitle(SpectorCopy.text("settings.notifications", locale: copyLocale))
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
    @Environment(\.locale) private var copyLocale
    @ObservedObject var location: LocationProvider
    @Environment(\.openURL) private var openURL
    var body: some View {
        SettingsCanvas {
            SettingsGroup {
                LabeledContent(SpectorCopy.text("settings.permission", locale: copyLocale)) {
                    switch location.authorizationStatus {
                    case .authorizedAlways, .authorizedWhenInUse: Text(verbatim: SpectorCopy.text("settings.permissionAllowed", locale: copyLocale))
                    case .denied, .restricted: Text(verbatim: SpectorCopy.text("settings.permissionDenied", locale: copyLocale))
                    default: Text(verbatim: SpectorCopy.text("settings.permissionPending", locale: copyLocale))
                    }
                }
                Button {
                    if let url = URL(string: UIApplication.openSettingsURLString) { openURL(url) }
                } label: { SettingsActionLabel(title: "settings.openSystem", symbol: "gear") }
                    .buttonStyle(SpectorPressStyle())
                TripInlineNotice(title: "privacy.location")
            }
        }
        .navigationTitle(SpectorCopy.text("settings.location", locale: copyLocale))
        .navigationBarTitleDisplayMode(.inline)
    }
}

@MainActor
private struct GeneralSettingsView: View {
    @Environment(\.locale) private var copyLocale
    @ObservedObject var store: TripStore
    @EnvironmentObject private var preferences: AppPreferences
    var body: some View {
        SettingsCanvas {
            SettingsGroup {
                if store.isConnected {
                    TripInlineNotice(title: "settings.spectorMapOnly", symbol: "map")
                } else {
                    Toggle(SpectorCopy.text("settings.satellite", locale: copyLocale), isOn: $store.satellite).tint(.primary)
                        .frame(minHeight: 48)
                }
                Divider()
                NavigationLink(value: SettingsDestination.location) { SettingsRow(page: .location, showsChevron: true) }
                    .buttonStyle(SpectorPressStyle())
            }
            SettingsGroup {
                NavigationLink(value: SettingsDestination.appearance) {
                    SettingsRow(page: .appearance, value: preferences.localized(preferences.appearance.key), showsChevron: true)
                }.buttonStyle(SpectorPressStyle())
                Divider()
                NavigationLink(value: SettingsDestination.language) {
                    SettingsRow(page: .language, value: preferences.language.title, showsChevron: true)
                }.buttonStyle(SpectorPressStyle())
            }
        }
        .navigationTitle(SpectorCopy.text("settings.general", locale: copyLocale))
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
    @Environment(\.locale) private var copyLocale
    @EnvironmentObject private var preferences: AppPreferences
    var body: some View {
        SettingsCanvas {
            SettingsGroup {
                ForEach(AppAppearance.allCases) { mode in
                    SettingsChoice(label: Text(verbatim: SpectorCopy.text(mode.key, locale: copyLocale)), symbol: symbol(mode),
                                   selected: preferences.appearance == mode) {
                        preferences.appearance = mode
                    }
                    if mode != AppAppearance.allCases.last { Divider() }
                }
            }
        }
        .navigationTitle(SpectorCopy.text("appearance.title", locale: copyLocale))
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
    @Environment(\.locale) private var copyLocale
    @EnvironmentObject private var preferences: AppPreferences
    var body: some View {
        SettingsCanvas {
            SettingsGroup {
                ForEach(AppLanguage.allCases) { language in
                    SettingsChoice(label: Text(verbatim: language.title), selected: preferences.language == language) {
                        preferences.language = language
                    }
                    if language != AppLanguage.allCases.last { Divider() }
                }
            }
        }
        .navigationTitle(SpectorCopy.text("language.title", locale: copyLocale))
        .navigationBarTitleDisplayMode(.inline)
    }
}

@MainActor
private struct AccessibilitySettingsView: View {
    @Environment(\.locale) private var copyLocale
    @EnvironmentObject private var preferences: AppPreferences
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    var body: some View {
        SettingsCanvas {
            SettingsGroup {
                Toggle(SpectorCopy.text("settings.haptics", locale: copyLocale), isOn: $preferences.hapticsEnabled)
                    .tint(.primary).frame(minHeight: 48)
                    .onChange(of: preferences.hapticsEnabled) { _, enabled in
                        if enabled { selectionHaptic() }
                    }
                    .accessibilityIdentifier("settings.haptics")
            }
            SettingsGroup {
                LabeledContent(SpectorCopy.text("settings.reduceMotion", locale: copyLocale)) {
                    Text(verbatim: SpectorCopy.text(reduceMotion ? "settings.on" : "settings.off", locale: copyLocale))
                }.frame(minHeight: 44)
                Divider()
                LabeledContent(SpectorCopy.text("settings.reduceTransparency", locale: copyLocale)) {
                    Text(verbatim: SpectorCopy.text(reduceTransparency ? "settings.on" : "settings.off", locale: copyLocale))
                }.frame(minHeight: 44)
                Divider()
                TripInlineNotice(title: "settings.accessibilityDetail", symbol: "accessibility")
                TripInlineNotice(title: "settings.dynamicType", symbol: "textformat.size")
            }
        }
        .navigationTitle(SpectorCopy.text("settings.accessibility", locale: copyLocale))
        .navigationBarTitleDisplayMode(.inline)
    }
}

private struct SettingsSafetyView: View {
    @Environment(\.locale) private var copyLocale
    let ride: Ride?
    let isDemo: Bool
    var body: some View {
        SettingsCanvas {
            SettingsGroup {
                TripInlineNotice(title: "safety.checkCar", symbol: "car.side")
                Divider()
                TripInlineNotice(title: "safety.emergency", symbol: "exclamationmark.shield")
                Divider()
                TripInlineNotice(title: "settings.safetyScope", warning: true)
                if let ride, isDemo {
                    ShareLink(item: "SPECTOR DEMO · \(ride.displayID)") {
                        SettingsActionLabel(title: "safety.shareDemo", symbol: "square.and.arrow.up")
                    }.buttonStyle(SpectorPressStyle())
                }
            }
            SettingsGroup {
                NavigationLink(value: SettingsDestination.location) { SettingsRow(page: .location, showsChevron: true) }
                    .buttonStyle(SpectorPressStyle())
            }
        }
        .navigationTitle(SpectorCopy.text("safety.title", locale: copyLocale))
        .navigationBarTitleDisplayMode(.inline)
    }
}

private struct AboutSettingsView: View {
    @Environment(\.locale) private var copyLocale
    let connected: Bool

    private var version: String {
        let short = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "—"
        if let build = Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String {
            return "\(short) (\(build))"
        }
        return short
    }

    var body: some View {
        SettingsCanvas {
            TripCard(radius: SpectorDesign.Radius.hero) {
                VStack(spacing: 16) {
                    SpectorWordmark(width: 180)
                    LabeledContent(SpectorCopy.text("profile.version", locale: copyLocale), value: version)
                    DemoNotice(connected: connected)
                }.frame(maxWidth: .infinity).padding(.vertical, 12)
            }
            SettingsGroup {
                NavigationLink(value: SettingsDestination.diagnostics) { SettingsRow(page: .diagnostics, showsChevron: true) }
                    .buttonStyle(SpectorPressStyle())
                Divider()
                NavigationLink(value: SettingsDestination.privacy) { SettingsRow(page: .privacy, showsChevron: true) }
                    .buttonStyle(SpectorPressStyle())
            }
        }
        .navigationTitle(SpectorCopy.text("settings.about", locale: copyLocale))
        .navigationBarTitleDisplayMode(.inline)
    }
}

@MainActor
private struct SavedPlacesView: View {
    @Environment(\.locale) private var copyLocale
    @ObservedObject var store: TripStore
    let onUse: () -> Void
    @State private var adding = false
    @State private var error: DraftEditError?
    private struct StopReview: Identifiable {
        let id = UUID()
        let place: RidePlace
        let target: AddressTarget
    }
    @State private var inspecting: StopReview?
    @State private var confirmed: StopReview?
    @State private var pendingRemove: RidePlace?
    @StateObject private var location = LocationProvider()

    var body: some View {
        SettingsCanvas {
            LocalDataNotice(store: store)
            if store.savedPlaces.isEmpty && !store.localDataReadFailed {
                TripCard(radius: SpectorDesign.Radius.hero) {
                    ContentUnavailableView(SpectorCopy.text("profile.noSaved", locale: copyLocale), systemImage: "bookmark")
                }
            }
            ForEach(store.savedPlaces) { place in
                TripCard(radius: SpectorDesign.Radius.compact) {
                    HStack(alignment: .center, spacing: 12) {
                        Image(systemName: "bookmark.fill")
                            .font(.title3)
                            .frame(width: 40, height: 40)
                            .background(Color.spectorSurface, in: Circle())
                            .accessibilityHidden(true)
                        PlaceLabel(place: place)
                        Spacer(minLength: 4)
                        Menu {
                            Button { choose(place, for: .destination) } label: {
                                Label(SpectorCopy.text("settings.addressUse", locale: copyLocale), systemImage: "flag.fill")
                            }.disabled(!store.canEditTripOptions)
                            Button { choose(place, for: .pickup) } label: {
                                Label(SpectorCopy.text("settings.addressFrom", locale: copyLocale), systemImage: "circle.inset.filled")
                            }.disabled(!store.canEditTripOptions)
                            Button(role: .destructive) { pendingRemove = place } label: {
                                Label(SpectorCopy.text("settings.removeSaved", locale: copyLocale), systemImage: "trash")
                            }.disabled(!store.canEditLocalData)
                        } label: {
                            Image(systemName: "ellipsis.circle").font(.title2)
                                .frame(minWidth: 44, minHeight: 44)
                                .contentShape(Rectangle())
                        }
                        .accessibilityLabel(Text(verbatim: SpectorCopy.text("settings.savedActions", locale: copyLocale)))
                        .accessibilityValue(Text(verbatim: place.name))
                    }
                }
            }
            SpectorPrimaryButton(title: "profile.addSaved", enabled: store.canEditLocalData && store.savedPlaces.count < PassengerLocalData.placeLimit) {
                adding = true
            }.accessibilityIdentifier("settings.addSaved")
            TripInlineNotice(title: "settings.savedSession", symbol: "iphone")
            if store.savedPlaces.count >= PassengerLocalData.placeLimit {
                TripInlineNotice(title: "settings.savedLimit")
            }
        }
        .navigationTitle(SpectorCopy.text("profile.saved", locale: copyLocale))
        .navigationBarTitleDisplayMode(.inline)
        .sheet(isPresented: $adding) {
            AddressSearchView(store: store, location: location, target: .saved)
                .presentationDragIndicator(.visible)
        }
        .sheet(item: $inspecting, onDismiss: {
            guard let choice = confirmed else { return }
            confirmed = nil
            use(choice.place, for: choice.target)
        }) { review in
            if let connection = store.connection, connection.release.contains(review.place.point) {
                SpectorPinPicker(connection: connection, service: store.mapService, pickup: review.target == .pickup,
                                 start: review.place.point, source: review.place, enabled: store.canEditTripOptions) { chosen in
                    guard inspecting?.id == review.id, confirmed == nil else { return }
                    confirmed = StopReview(place: chosen, target: review.target)
                    inspecting = nil
                }
            } else {
                TripInlineNotice(title: "map.outsideCoverage", symbol: "map")
            }
        }
        .confirmationDialog(SpectorCopy.text("settings.removeSaved", locale: copyLocale),
                            isPresented: Binding(get: { pendingRemove != nil }, set: { if !$0 { pendingRemove = nil } }),
                            titleVisibility: .visible, presenting: pendingRemove) { place in
            Button(SpectorCopy.text("settings.removeSaved", locale: copyLocale), role: .destructive) {
                _ = store.removeSavedPlace(place.id)
                pendingRemove = nil
            }
            Button(SpectorCopy.text("common.back", locale: copyLocale), role: .cancel) {}
        } message: { place in Text(verbatim: place.name) }
        .alert(SpectorCopy.text("common.error", locale: copyLocale), isPresented: Binding(get: { error != nil }, set: { if !$0 { error = nil } })) {
            Button(SpectorCopy.text("common.ok", locale: copyLocale), role: .cancel) {}
        } message: { Text(verbatim: SpectorCopy.text(error?.titleKey ?? "booking.editUnavailable", locale: copyLocale)) }
    }

    private func choose(_ place: RidePlace, for target: AddressTarget) {
        guard store.canEditTripOptions, inspecting == nil, confirmed == nil else { return }
        if let connection = store.connection, target == .pickup || connection.maps06Enabled || place.directedStop != nil {
            let pin = place.passengerPin
            guard connection.release.contains(pin.point) else { error = .invalidPoint; return }
            inspecting = StopReview(place: pin, target: target)
        } else {
            use(place, for: target)
        }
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
    @Environment(\.locale) private var copyLocale
    @ObservedObject var store: TripStore
    let onRepeat: () -> Void
    @State private var filter = HistoryFilter.all
    @State private var clearing = false
    @Environment(\.dynamicTypeSize) private var type

    private var filtered: [Ride] { store.history.filter { filter.includes($0.phase) } }
    var body: some View {
        SettingsCanvas {
            SettingsStatusNotice(title: store.isConnected ? "history.connectedLocal" : "history.demoLocal", symbol: "iphone")
            LocalDataNotice(store: store)
            if !store.history.isEmpty {
                if type >= .xxLarge {
                    filterPicker.pickerStyle(.menu)
                } else {
                    filterPicker.pickerStyle(.segmented)
                }
            }
            if filtered.isEmpty && !store.localDataReadFailed {
                TripCard(radius: SpectorDesign.Radius.hero) {
                    ContentUnavailableView(SpectorCopy.text("history.empty", locale: copyLocale), systemImage: "clock.arrow.circlepath",
                        description: Text(verbatim: SpectorCopy.text(store.history.isEmpty ? "history.emptyDetail" : "history.filterEmpty", locale: copyLocale)))
                }
            }
            ForEach(filtered) { ride in
                NavigationLink {
                    TripSummaryView(ride: ride, store: store, onRepeat: onRepeat)
                } label: {
                    TripCard(radius: SpectorDesign.Radius.card) {
                        HStack(alignment: .top, spacing: 10) {
                            VStack(alignment: .leading, spacing: 9) {
                                Label(SpectorCopy.text(ride.phase.titleKey, locale: copyLocale), systemImage: ride.phase.presentationSymbol)
                                    .font(.subheadline.weight(.medium)).foregroundStyle(.secondary)
                                Text(verbatim: ride.request.draft.destination?.name ?? "—")
                                    .font(.title3.weight(.semibold)).fixedSize(horizontal: false, vertical: true)
                                Text(ride.createdAt, format: .dateTime.day().month(.abbreviated).year().hour().minute())
                                    .font(.subheadline).foregroundStyle(.secondary)
                                TripAmountRow(title: "settings.quotedPrice", amount: ride.request.quote.total)
                            }
                            Spacer(minLength: 0)
                            SettingsChevron()
                        }.foregroundStyle(Color.primary)
                    }
                }
                .buttonStyle(SpectorPressStyle())
                .accessibilityIdentifier("history.trip.\(ride.id.uuidString)")
            }
            if !store.history.isEmpty {
                SpectorDestructiveButton(title: "history.clearLocal", enabled: store.canEditLocalData) { clearing = true }
                    .accessibilityIdentifier("history.clear")
            }
        }
        .navigationTitle(SpectorCopy.text("profile.history", locale: copyLocale))
        .navigationBarTitleDisplayMode(.inline)
        .confirmationDialog(SpectorCopy.text("history.clearLocal", locale: copyLocale), isPresented: $clearing, titleVisibility: .visible) {
            Button(SpectorCopy.text("history.clearLocal", locale: copyLocale), role: .destructive) {
                if store.clearLocalHistory() { filter = .all }
            }
            Button(SpectorCopy.text("common.back", locale: copyLocale), role: .cancel) {}
        } message: { Text(verbatim: SpectorCopy.text("history.clearLocalDetail", locale: copyLocale)) }
        .accessibilityIdentifier("history.root")
    }

    private var filterPicker: some View {
        Picker(SpectorCopy.text("history.filter", locale: copyLocale), selection: $filter) {
            ForEach(HistoryFilter.allCases, id: \.self) { item in
                Text(verbatim: SpectorCopy.text(item.titleKey, locale: copyLocale)).tag(item)
            }
        }.accessibilityIdentifier("history.filter")
    }
}

@MainActor
private struct TripSummaryView: View {
    @Environment(\.locale) private var copyLocale
    let ride: Ride
    @ObservedObject var store: TripStore
    let onRepeat: () -> Void

    var body: some View {
        SettingsCanvas {
            TripCard(radius: SpectorDesign.Radius.hero) {
                VStack(alignment: .leading, spacing: 12) {
                    Label(SpectorCopy.text(ride.phase.titleKey, locale: copyLocale), systemImage: ride.phase.presentationSymbol)
                        .font(.title2.bold())
                    Text(verbatim: SpectorCopy.text(ride.request.quote.fare.titleKey, locale: copyLocale))
                        .font(.subheadline).foregroundStyle(.secondary)
                    VehicleArtwork(fare: ride.request.quote.fare).accessibilityHidden(true)
                    LabeledContent(SpectorCopy.text("history.id", locale: copyLocale), value: ride.displayID)
                    LabeledContent(SpectorCopy.text("settings.tripDate", locale: copyLocale)) {
                        Text(ride.createdAt, format: .dateTime.day().month(.abbreviated).year().hour().minute())
                    }
                    if let stars = ride.rating {
                        LabeledContent(SpectorCopy.text("settings.rating", locale: copyLocale), value: "\(stars)/5")
                    }
                }
            }
            SettingsGroup("booking.routeTitle") { TripReadOnlyRoute(draft: ride.request.draft) }
            SettingsGroup {
                LabeledContent(SpectorCopy.text("payment.title", locale: copyLocale)) {
                    Text(verbatim: SpectorCopy.text(ride.request.payment.titleKey, locale: copyLocale))
                }
                Divider()
                TripAmountRow(title: "settings.quotedPrice", amount: ride.request.quote.total, prominent: true)
                TripInlineNotice(title: "history.noReceipt", symbol: "info.circle")
                DemoNotice(connected: ride.serverRevision != nil)
            }
            SpectorPrimaryButton(title: "history.repeat", enabled: store.canRepeat(ride)) {
                if store.repeatTrip(ride) { onRepeat() }
            }
            .accessibilityIdentifier("history.repeatRoute")
            TripInlineNotice(title: "history.repeatRequiresReview")
            if ride.serverRevision == nil {
                ShareLink(item: "SPECTOR DEMO · \(ride.displayID)") {
                    SettingsActionLabel(title: "history.share", symbol: "square.and.arrow.up")
                }.buttonStyle(SpectorPressStyle())
            }
        }
        .navigationTitle(SpectorCopy.text("history.details", locale: copyLocale))
        .navigationBarTitleDisplayMode(.inline)
    }
}

@MainActor
private struct InfoView: View {
    @Environment(\.locale) private var copyLocale
    enum Kind: Equatable { case privacy, support }
    let kind: Kind

    var body: some View {
        SettingsCanvas {
            if kind == .privacy {
                SettingsGroup {
                    TripInlineNotice(title: "privacy.location", symbol: "location")
                    Divider()
                    TripInlineNotice(title: "settings.localData", symbol: "iphone")
                    Divider()
                    TripInlineNotice(title: "home.privacy", symbol: "house")
                    Divider()
                    TripInlineNotice(title: "privacy.backend", symbol: "map")
                }
                SettingsGroup {
                    NavigationLink(value: SettingsDestination.history) { SettingsRow(page: .history, showsChevron: true) }.buttonStyle(SpectorPressStyle())
                    Divider()
                    NavigationLink(value: SettingsDestination.saved) { SettingsRow(page: .saved, showsChevron: true) }.buttonStyle(SpectorPressStyle())
                    Divider()
                    NavigationLink(value: SettingsDestination.location) { SettingsRow(page: .location, showsChevron: true) }.buttonStyle(SpectorPressStyle())
                }
            } else {
                SettingsGroup {
                    TripInlineNotice(title: "support.demo", symbol: "headphones")
                    Divider()
                    TripInlineNotice(title: "support.emergency", symbol: "exclamationmark.shield")
                }
                SettingsGroup {
                    NavigationLink(value: SettingsDestination.safety) { SettingsRow(page: .safety, showsChevron: true) }.buttonStyle(SpectorPressStyle())
                }
            }
        }
        .navigationTitle(SpectorCopy.text(kind == .privacy ? "profile.privacy" : "profile.support", locale: copyLocale))
        .navigationBarTitleDisplayMode(.inline)
    }
}

@MainActor
private struct BackendStatusView: View {
    @ObservedObject var store: TripStore
    @State private var pairingCode = ""
    @State private var pairing = false
    @State private var changed = false
    @State private var pairError: String?
    @State private var confirmDisconnect = false
    @State private var pairTask: Task<Void, Never>?
    @Environment(\.locale) private var copyLocale
    @State private var url = ""
    @State private var checking: URL?
    @State private var result: BackendHealthClient.Result?
    @State private var failed = false
    @FocusState private var editing: Bool

    private var origin: PassengerOrigin? { try? PassengerOrigin(url) }
    private var endpoint: URL? { origin?.url }
    private var mayPair: Bool {
        !pairing && !store.actionBusy && !store.recovering && !store.connectionChangePending && (store.isConnected || store.mayChangeConnection)
            && origin != nil && PassengerConnection.validCode(pairingCode.trimmingCharacters(in: .whitespacesAndNewlines))
    }

    var body: some View {
        SettingsCanvas {
            SettingsGroup {
                if let connection = store.connection {
                    Label(SpectorCopy.text("backend.sandbox", locale: copyLocale), systemImage: "checkmark.shield")
                        .font(.headline)
                    LabeledContent(SpectorCopy.text("backend.origin", locale: copyLocale), value: connection.origin.url.host ?? "")
                    LabeledContent(SpectorCopy.text("backend.mapVersion", locale: copyLocale), value: String(connection.release.version.prefix(12)))
                    LabeledContent(SpectorCopy.text("backend.expires", locale: copyLocale)) {
                        Text(connection.expires, format: .dateTime.day().month().hour().minute())
                    }
                    if connection.driverSimulationEnabled, store.mayChangeConnection, let service = store.mobileService {
                        SandboxDiagnostics(service: service).id(connection.sessionID)
                    }
                    if store.hasExpiredPairing {
                        TripInlineNotice(title: "backend.pairingExpired", warning: true)
                    }
                    if !store.ready && !store.connectionChangePending {
                        TripInlineNotice(title: "backend.recoveryRequired", warning: true)
                    }
                } else {
                    Label(SpectorCopy.text("backend.localDemo", locale: copyLocale), systemImage: "flask").font(.headline)
                }
                TripInlineNotice(title: "backend.pairingNotice")
            }
            SettingsGroup {
                TextField("https://", text: $url)
                    .keyboardType(.URL).textInputAutocapitalization(.never).autocorrectionDisabled()
                    .focused($editing)
                    .disabled(pairing || store.connectionChangePending || store.isConnected)
                    .submitLabel(.go).onSubmit(check)
                    .padding(14).background(Color.spectorSurface, in: SpectorDesign.card(SpectorDesign.Radius.compact))
                    .accessibilityLabel(Text(verbatim: SpectorCopy.text("backend.origin", locale: copyLocale)))
                    .onChange(of: url) { _, _ in checking = nil; result = nil; failed = false }
                if !url.isEmpty && endpoint == nil && !editing {
                    TripInlineNotice(title: "settings.invalidURL", warning: true)
                }
                SpectorPrimaryButton(title: "backend.check", busy: checking != nil, enabled: endpoint != nil) { check() }
                if let origin = try? PassengerOrigin(url) {
                    NavigationLink {
                        SpectorMapPreview(origin: origin, useAtlas: false)
                    } label: {
                        SettingsActionLabel(title: "map.spectorPreview", symbol: "map")
                    }.buttonStyle(SpectorPressStyle())
                }
                TripInlineNotice(title: "backend.explanation")
                if let result {
                    Divider()
                    Label(SpectorCopy.text(result.isReady ? "backend.ready" : "backend.notReady", locale: copyLocale),
                          systemImage: result.isReady ? "checkmark.circle" : "exclamationmark.circle")
                    LabeledContent("/health/live", value: String(result.liveStatus))
                    LabeledContent("/health/ready", value: String(result.readyStatus))
                }
                if failed { TripInlineNotice(title: "backend.failed", warning: true) }
            }
            SettingsGroup {
                SecureField(SpectorCopy.text("backend.code", locale: copyLocale), text: $pairingCode)
                    .textInputAutocapitalization(.never).autocorrectionDisabled()
                    .disabled(pairing || store.connectionChangePending)
                    .padding(14).background(Color.spectorSurface, in: SpectorDesign.card(SpectorDesign.Radius.compact))
                SpectorPrimaryButton(title: store.isConnected ? "backend.rotate" : "backend.connect",
                                     busy: pairing, enabled: mayPair) {
                    pairTask = Task { await connect() }
                }
                if store.isConnected {
                    SpectorDestructiveButton(title: "backend.disconnect", enabled: store.mayChangeConnection && !pairing) {
                        confirmDisconnect = true
                    }
                }
                if changed || store.connectionChangePending {
                    TripInlineNotice(title: "backend.restart", symbol: "checkmark.circle")
                }
                if let pairError { TripInlineNotice(title: pairError, warning: true) }
                TripInlineNotice(title: "backend.codeNotice", symbol: "lock.shield")
            }
        }
        .navigationTitle(SpectorCopy.text("backend.title", locale: copyLocale))
        .navigationBarTitleDisplayMode(.inline)
        .scrollDismissesKeyboard(.interactively)
        .onAppear {
            if let connection = store.connection { url = connection.origin.url.absoluteString }
        }
        .onDisappear { pairTask?.cancel(); pairingCode = "" }
        .confirmationDialog(SpectorCopy.text("backend.disconnectQuestion", locale: copyLocale), isPresented: $confirmDisconnect, titleVisibility: .visible) {
            Button(SpectorCopy.text("backend.disconnect", locale: copyLocale), role: .destructive) {
                pairTask = Task { await disconnect() }
            }
            Button(SpectorCopy.text("common.back", locale: copyLocale), role: .cancel) {}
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

    private func connect() async {
        guard mayPair, let origin else { return }
        editing = false; pairing = true; pairError = nil
        defer { pairing = false; pairingCode = "" }
        do {
            let connection = try await PassengerConnection.pair(origin: origin, code: pairingCode)
            try Task.checkCancellation()
            if let old = store.connection {
                // Same origin and same passenger session only. Never abandon an
                // unknown/active ride by pairing a different account.
                guard old.origin == connection.origin, old.sessionID == connection.sessionID else { throw RideError.conflict }
            } else { guard store.mayChangeConnection else { throw RideError.conflict } }
            try PassengerKeychain.save(connection)
            changed = true; store.markConnectionChanged()
        } catch {
            if !Task.isCancelled { pairError = TripStore.key(for: error) }
        }
    }

    private func disconnect() async {
        guard let connection = store.connection, store.mayChangeConnection, !pairing else { return }
        pairing = true; pairError = nil
        defer { pairing = false }
        do {
            let client = PassengerHTTP(origin: connection.origin, code: connection.code, expires: connection.expires)
            let active: PassengerRideDTO? = try await client.get("/v1/mobile/bookings/active")
            try Task.checkCancellation()
            guard active == nil, store.mayChangeConnection else { throw RideError.conflict }
            try PassengerKeychain.clear()
            changed = true; store.markConnectionChanged()
        } catch {
            if !Task.isCancelled { pairError = TripStore.key(for: error) }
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

/// Available only to the paired sandbox owner. Never starts a job on appearance.
@MainActor
private struct SandboxDiagnostics: View {
    let service: MobileRideService
    @Environment(\.locale) private var locale
    @State private var allowed = false
    @State private var busy = false
    @State private var failed = false
    @State private var confirm = false
    @State private var count = 1000
    @State private var jobs: [PassengerRun] = []
    @State private var pendingID: UUID?
    private func label(_ key: String) -> String { SpectorCopy.text("mobile." + key, locale: locale) }

    var body: some View {
        VStack(alignment: .leading) {
            if allowed {
                DisclosureGroup(label("runs")) {
                    Picker(label("runSize"), selection: $count) {
                        ForEach([1000,10000,100000,1000000], id: \.self) { n in Text(String(n)).tag(n) }
                    }.disabled(pendingID != nil)
                    Button(label("runStart")) { confirm = true }
                        .confirmationDialog(label("runStart") + " · " + String(count), isPresented: $confirm, titleVisibility: .visible) {
                            Button(label("runStart")) {
                                let id = pendingID ?? UUID()
                                pendingID = id
                                let size = count
                                perform {
                                    _ = try await service.startRun(id: id, requests: size)
                                    pendingID = nil
                                }
                            }
                        }
                    Button(label("runRefresh")) { perform {} }
                    if failed { Text(verbatim: label("runFailed")).font(.caption) }
                    ForEach(jobs) { job in
                        VStack(alignment: .leading, spacing: 6) {
                            Text(verbatim: job.scenario_name + " · " + String(job.id.uuidString.prefix(8)))
                            Text(verbatim: label(job.status) + " · " + String(job.processed_requests) + "/" + String(job.total_requests))
                            if let report = job.report {
                                LabeledContent(label("runDelta"), value: String(report.delta.completed_by_horizon))
                            }
                            Button(label("runRefresh")) {
                                perform {
                                    let latest = try await service.readRun(id: job.id)
                                    if let index = jobs.firstIndex(where: { $0.id == job.id }) { jobs[index] = latest }
                                }
                            }
                            if job.status == "running" && !job.cancellation_requested {
                                Button(label("runStop"), role: .destructive) {
                                    perform { _ = try await service.cancelRun(id: job.id) }
                                }
                            }
                        }.font(.footnote)
                    }
                }.disabled(busy)
            }
        }
        .task { allowed = await service.runsEnabled }
    }

    private func perform(_ action: @escaping @MainActor () async throws -> Void) {
        guard !busy, allowed else { return }
        busy = true
        failed = false
        Task { @MainActor in
            defer { busy = false }
            do {
                try await action()
                jobs = try await service.runs()
                if jobs.contains(where: { $0.id == pendingID }) { pendingID = nil }
            } catch { failed = true }
        }
    }
}
