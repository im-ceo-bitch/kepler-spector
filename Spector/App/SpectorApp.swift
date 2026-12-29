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

    // A fresh credential always goes to the service identified by this app.
    // The release a server returns must also validate against that same origin.
    static var serviceOrigin: PassengerOrigin? { try? PassengerOrigin(defaultOrigin) }

    static func signInError(_ error: Error) -> String {
        if let reason = error as? RideError {
            switch reason {
            case .unauthorized: return "passenger.rejected"
            case .conflict: return "passenger.sessionMismatch"
            default: break
            }
        }
        if let network = error as? URLError, network.code == .notConnectedToInternet { return "sync.offline" }
        return TripStore.key(for: error)
    }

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

    func connect(_ connection: PassengerConnection, taxi: AtlasTaxiIntent?) throws {
        guard case .unpaired = state, connection.origin == Self.serviceOrigin else { throw RideError.conflict }
        // Recheck the Keychain rather than overwrite a session created while this
        // view was waiting for the server. No session secrets in the bundle.
        guard try PassengerKeychain.read() == nil else {
            reload()
            throw RideError.conflict
        }
        try PassengerKeychain.save(connection)
        reload()
        if let taxi, case .passenger(let store) = state,
           store.connection?.localScope == connection.localScope {
            store.stageAfterPairing(taxi)
        }
    }
}

@main
@MainActor
struct SpectorApp: App {
    @StateObject private var preferences = AppPreferences()
    @StateObject private var bootstrap = PassengerBootstrap()
    @State private var localMap = false
    @StateObject private var location = LocationProvider()

    var body: some Scene {
        WindowGroup {
            Group {
                switch bootstrap.state {
                case .passenger(let trip):
                    SpectorRootView(store: trip, location: location)
                        .environmentObject(bootstrap)
                        .id(ObjectIdentifier(trip))
                case .unpaired:
                    PassengerWelcome(bootstrap: bootstrap)
                case .secureUnavailable:
                    VStack(spacing: 16) {
                        Image(systemName: "lock.shield").font(.largeTitle)
                        Text(verbatim: preferences.localized("backend.secureUnavailable")).multilineTextAlignment(.center)
                        SpectorPrimaryButton(title: "common.retry") { bootstrap.reload() }
                        Button(preferences.localized("offline.explore")) { localMap = true }
                            .frame(minHeight: 44)
                    }.padding(24)
                        .fullScreenCover(isPresented: $localMap) { SpectorAtlasBrowser() }
                }
            }
            .onReceive(NotificationCenter.default.publisher(for: UIApplication.didBecomeActiveNotification)) { _ in
                FieldVault.expireIfNeeded()
                retryWhenUnlocked()
            }
            .onReceive(NotificationCenter.default.publisher(for: UIApplication.protectedDataDidBecomeAvailableNotification)) { _ in
                retryWhenUnlocked()
            }
            .environmentObject(preferences)
            .environment(\.locale, preferences.locale)
            .environment(\.layoutDirection, preferences.direction)
            .preferredColorScheme(preferences.appearance.scheme)
            .tint(.primary)
        }
    }

    private func retryWhenUnlocked() {
        guard case .secureUnavailable = bootstrap.state, !localMap,
              UIApplication.shared.isProtectedDataAvailable else { return }
        bootstrap.reload()
    }
}

/// Bundled Spector cartography is usable before authorization. Ordering becomes
/// available only after the server validates the passenger session and map.
@MainActor
private struct PassengerWelcome: View {
    @ObservedObject var bootstrap: PassengerBootstrap
    @Environment(\.locale) private var locale
    private struct PairingRequest: Identifiable {
        let id = UUID()
        let taxi: AtlasTaxiIntent?
    }
    @State private var request: PairingRequest?

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                SpectorBrand()
                Spacer(minLength: 8)
                Button { request = .init(taxi: nil) } label: {
                    Label(SpectorCopy.text("passenger.taxi", locale: locale), systemImage: "car.side")
                        .font(.subheadline.weight(.semibold)).lineLimit(1).minimumScaleFactor(0.8)
                        .frame(minHeight: 44)
                }.accessibilityIdentifier("launch.connect")
            }.padding(.horizontal, 16)
            SpectorAtlasBrowser(launch: true) { intent in
                request = .init(taxi: intent)
            }
        }
        .background(Color.spectorSurface)
        .accessibilityIdentifier("launch.unpaired")
        .sheet(item: $request) { item in
            PassengerConnectSheet(bootstrap: bootstrap, taxi: item.taxi)
                .presentationDetents(item.taxi == nil ? [.medium, .large] : [.large])
                .presentationDragIndicator(.visible)
        }
    }
}

@MainActor
private struct PassengerConnectSheet: View {
    @ObservedObject var bootstrap: PassengerBootstrap
    let taxi: AtlasTaxiIntent?
    @Environment(\.locale) private var locale
    @Environment(\.dismiss) private var dismiss
    @State private var code = ""
    @State private var errorKey: String?
    @State private var busy = false
    @State private var task: Task<Void, Never>?

    private var origin: PassengerOrigin? { PassengerBootstrap.serviceOrigin }
    private var canConnect: Bool {
        !busy && origin != nil && PassengerConnection.validCode(code.trimmingCharacters(in: .whitespacesAndNewlines))
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    if let taxi {
                        TaxiIntentSummary(intent: taxi)
                        TripInlineNotice(title: "taxi.pair", symbol: "person.crop.circle")
                            .accessibilityIdentifier("taxi.pair")
                    } else {
                        Text(verbatim: SpectorCopy.text("launch.pairingDetail", locale: locale))
                            .font(.subheadline).foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    PassengerCodeField(code: $code, action: submit)
                        .onChange(of: code) { _, value in
                            if !value.isEmpty { errorKey = nil }
                        }
                    if let errorKey { TripInlineNotice(title: errorKey, warning: true) }
                    SpectorPrimaryButton(title: "backend.connect", busy: busy, enabled: canConnect, action: submit)
                        .accessibilityIdentifier("launch.submit")
                    TripInlineNotice(title: "backend.sandboxNotice", symbol: "info.circle")
                }
                .padding(24)
                .disabled(busy)
            }
            .scrollDismissesKeyboard(.interactively)
            .navigationTitle(SpectorCopy.text("backend.title", locale: locale))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(SpectorCopy.text("common.close", locale: locale)) {
                        task?.cancel()
                        dismiss()
                    }.accessibilityIdentifier("launch.close")
                }
            }
            .onDisappear { task?.cancel(); code = "" }
        }
    }

    private func submit() {
        guard canConnect, task == nil else { return }
        task = Task { await connect() }
    }

    private func connect() async {
        guard canConnect, let origin else { task = nil; return }
        busy = true; errorKey = nil
        defer { busy = false; code = ""; task = nil }
        do {
            let connection = try await PassengerConnection.pair(origin: origin, code: code)
            try Task.checkCancellation()
            try bootstrap.connect(connection, taxi: taxi)
            dismiss()
        } catch {
            if !Task.isCancelled { errorKey = PassengerBootstrap.signInError(error) }
        }
    }
}

/// Passenger credentials are opaque operator-issued tokens. No clipboard
/// reads or automatic submission. Pasting always requires an explicit tap.
@MainActor
struct PassengerCodeField: View {
    @Binding var code: String
    let action: () -> Void
    @Environment(\.locale) private var locale

    var body: some View {
        let trimmed = code.trimmingCharacters(in: .whitespacesAndNewlines)
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                SecureField(SpectorCopy.text("backend.code", locale: locale), text: $code)
                    .environment(\.layoutDirection, .leftToRight)
                    .keyboardType(.asciiCapable)
                    .textInputAutocapitalization(.never).autocorrectionDisabled()
                    .privacySensitive()
                    .submitLabel(.go).onSubmit(action)
                    .frame(minHeight: 44)
                    .accessibilityIdentifier("launch.code")
                PasteButton(payloadType: String.self) { values in
                    guard let value = values.first else { return }
                    code = String(value.trimmingCharacters(in: .whitespacesAndNewlines).prefix(65))
                }
                .labelStyle(.iconOnly)
                .accessibilityIdentifier("launch.paste")
            }
            .padding(.horizontal, 12).padding(.vertical, 4)
            .background(Color(uiColor: .tertiarySystemFill), in: SpectorDesign.card(SpectorDesign.Radius.compact))
            if !trimmed.isEmpty && !PassengerConnection.validCode(trimmed) {
                TripInlineNotice(title: "passenger.format", symbol: "key")
                    .accessibilityIdentifier("launch.format")
            }
        }
    }
}
