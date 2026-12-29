import SwiftUI
import UIKit
import Combine

@MainActor
final class PassengerBootstrap: ObservableObject {
    enum State {
        case unpaired
        case passenger(TripStore)
        case secureUnavailable
    }

    @Published private(set) var state: State = .secureUnavailable
    static let defaultOrigin = "https://spector.iumrah.app"

    init() { reload() }
    private static var localFolder: URL {
        URL.applicationSupportDirectory.appending(path: "SpectorLocal", directoryHint: .isDirectory)
    }

    func reload() {
        #if DEBUG
        if ProcessInfo.processInfo.arguments.contains("-isolatedUnpairedUITest") {
            state = .unpaired
            return
        }
        if ProcessInfo.processInfo.arguments.contains("-isolatedUITest") {
            state = .passenger(TripStore(service: DemoRideService(), shortcuts: .init(file: nil)))
            return
        }
        #endif
        do {
            if let connection = try PassengerKeychain.read() {
                // An expired or unreachable connection remains associated with
                // its trip and journal. Never transition to demo or another account.
                let folder = Self.localFolder.appending(path: connection.localScope, directoryHint: .isDirectory)
                state = .passenger(TripStore(shortcuts: .init(file: folder.appending(path: "shortcuts.json")),
                                             connection: connection,
                                             localArchive: .init(file: folder.appending(path: "passenger.json"))))
            } else {
                state = .unpaired
            }
        } catch {
            state = .secureUnavailable
        }
    }

    func connect(_ connection: PassengerConnection) throws {
        guard case .unpaired = state else { throw RideError.conflict }
        // Recheck the Keychain rather than overwrite a session created while this
        // view was waiting for the server. No session secrets in the bundle.
        guard try PassengerKeychain.read() == nil else {
            reload()
            throw RideError.conflict
        }
        try PassengerKeychain.save(connection)
        reload()
    }
}

@main
@MainActor
struct SpectorApp: App {
    @StateObject private var preferences = AppPreferences()
    @StateObject private var bootstrap = PassengerBootstrap()
    @StateObject private var location = LocationProvider()

    var body: some Scene {
        WindowGroup {
            Group {
                switch bootstrap.state {
                case .passenger(let trip):
                    SpectorRootView(store: trip, location: location)
                case .unpaired:
                    PassengerWelcome(bootstrap: bootstrap)
                case .secureUnavailable:
                    VStack(spacing: 16) {
                        Image(systemName: "lock.shield").font(.largeTitle)
                        Text(verbatim: preferences.localized("backend.secureUnavailable")).multilineTextAlignment(.center)
                        SpectorPrimaryButton(title: "common.retry") { bootstrap.reload() }
                    }.padding(24)
                }
            }
            .onReceive(NotificationCenter.default.publisher(for: UIApplication.didBecomeActiveNotification)) { _ in
                FieldVault.expireIfNeeded()
            }
            .environmentObject(preferences)
            .environment(\.locale, preferences.locale)
            .environment(\.layoutDirection, preferences.direction)
            .preferredColorScheme(preferences.appearance.scheme)
            .tint(.primary)
        }
    }
}

/// Bundled Spector cartography is usable before authorization. Ordering becomes
/// available only after the server validates the passenger session and map.
@MainActor
private struct PassengerWelcome: View {
    @ObservedObject var bootstrap: PassengerBootstrap
    @Environment(\.locale) private var locale
    @State private var showingConnect = false
    @State private var planning = false

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                SpectorBrand()
                Spacer()
                Button { planning = true } label: {
                    Label(SpectorCopy.text("journey.open", locale: locale), systemImage: "map")
                        .font(.subheadline.weight(.semibold))
                }.accessibilityIdentifier("launch.planRoute")
            }
            .padding(.horizontal, 20)
            .padding(.vertical, 12)
            .background(Color.spectorSurface)
            if let origin = try? PassengerOrigin(PassengerBootstrap.defaultOrigin) {
                SpectorMapPreview(origin: origin, initialZoom: 14)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                Text(verbatim: SpectorCopy.text("map.spectorUnavailable", locale: locale))
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
            VStack(alignment: .leading, spacing: 12) {
                Text(verbatim: SpectorCopy.text("launch.title", locale: locale))
                    .font(.title2.weight(.semibold))
                Text(verbatim: SpectorCopy.text("launch.detail", locale: locale))
                    .font(.subheadline).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                SpectorPrimaryButton(title: "backend.connect") { showingConnect = true }
                    .accessibilityIdentifier("launch.connect")
            }
            .padding(20)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Color.spectorSurface)
        }
        .background(Color.spectorSurface)
        .accessibilityIdentifier("launch.unpaired")
        .fullScreenCover(isPresented: $planning) { SpectorAtlasBrowser() }
        .sheet(isPresented: $showingConnect) {
            PassengerConnectSheet(bootstrap: bootstrap)
                .presentationDetents([.large])
        }
    }
}

@MainActor
private struct PassengerConnectSheet: View {
    @ObservedObject var bootstrap: PassengerBootstrap
    @Environment(\.locale) private var locale
    @Environment(\.dismiss) private var dismiss
    @State private var address = PassengerBootstrap.defaultOrigin
    @State private var code = ""
    @State private var errorKey: String?
    @State private var busy = false
    @State private var task: Task<Void, Never>?

    private var origin: PassengerOrigin? { try? PassengerOrigin(address) }
    private var canConnect: Bool {
        !busy && origin != nil && PassengerConnection.validCode(code.trimmingCharacters(in: .whitespacesAndNewlines))
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    Text(verbatim: SpectorCopy.text("launch.pairingDetail", locale: locale))
                        .font(.subheadline).foregroundStyle(.secondary)
                    VStack(alignment: .leading, spacing: 6) {
                        Text(verbatim: SpectorCopy.text("backend.origin", locale: locale)).font(.footnote)
                        TextField("https://", text: $address)
                            .keyboardType(.URL).textInputAutocapitalization(.never).autocorrectionDisabled()
                            .textFieldStyle(.roundedBorder)
                            .accessibilityIdentifier("launch.origin")
                    }
                    VStack(alignment: .leading, spacing: 6) {
                        Text(verbatim: SpectorCopy.text("backend.code", locale: locale)).font(.footnote)
                        SecureField(SpectorCopy.text("backend.code", locale: locale), text: $code)
                            .textInputAutocapitalization(.never).autocorrectionDisabled()
                            .textFieldStyle(.roundedBorder)
                            .accessibilityIdentifier("launch.code")
                    }
                    if origin == nil {
                        TripInlineNotice(title: "settings.invalidURL", warning: true)
                    }
                    SpectorPrimaryButton(title: "backend.connect", busy: busy, enabled: canConnect) {
                        guard canConnect, task == nil else { return }
                        task = Task { await connect() }
                    }.accessibilityIdentifier("launch.submit")
                    if let errorKey { TripInlineNotice(title: errorKey, warning: true) }
                    TripInlineNotice(title: "backend.codeNotice", symbol: "lock.shield")
                    TripInlineNotice(title: "backend.sandboxNotice")
                }
                .padding(24)
                .disabled(busy)
            }
            .navigationTitle(SpectorCopy.text("backend.connect", locale: locale))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(SpectorCopy.text("common.close", locale: locale)) { dismiss() }
                }
            }
            .onDisappear { task?.cancel(); code = "" }
        }
    }

    private func connect() async {
        guard canConnect, let origin else { task = nil; return }
        busy = true; errorKey = nil
        defer { busy = false; code = ""; task = nil }
        do {
            let connection = try await PassengerConnection.pair(origin: origin, code: code)
            try Task.checkCancellation()
            try bootstrap.connect(connection)
            dismiss()
        } catch {
            if !Task.isCancelled { errorKey = TripStore.key(for: error) }
        }
    }
}
