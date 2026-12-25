import SwiftUI

@MainActor
final class PassengerBootstrap: ObservableObject {
    @Published private(set) var trip: TripStore?
    init() { reload() }
    private static var localFolder: URL {
        URL.applicationSupportDirectory.appending(path: "SpectorLocal", directoryHint: .isDirectory)
    }
    func reload() {
        #if DEBUG
        if ProcessInfo.processInfo.arguments.contains("-isolatedUITest") {
            trip = TripStore(service: DemoRideService(), shortcuts: .init(file: nil))
            return
        }
        #endif
        do {
            if let connection = try PassengerKeychain.read() {
                // A paired session stays in Spector mode even if it has expired or
                // the origin is unreachable. No phantom demo ride or Apple Maps.
                let folder = Self.localFolder.appending(path: connection.localScope, directoryHint: .isDirectory)
                trip = TripStore(shortcuts: .init(file: folder.appending(path: "shortcuts.json")),
                                 connection: connection, localArchive: .init(file: folder.appending(path: "passenger.json")))
            } else {
                trip = TripStore(service: DemoRideService(archive: .application), shortcuts: .passenger(),
                                 localArchive: .init(file: Self.localFolder.appending(path: "demo", directoryHint: .isDirectory).appending(path: "passenger.json")))
            }
        } catch {
            // Keychain unavailable / invalid: fail closed, rather than entering demo.
            trip = nil
        }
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
                if let trip = bootstrap.trip {
                    SpectorRootView(store: trip, location: location)
                } else {
                    VStack(spacing: 16) {
                        Image(systemName: "lock.shield").font(.largeTitle)
                        Text(verbatim: preferences.localized("backend.secureUnavailable")).multilineTextAlignment(.center)
                        SpectorPrimaryButton(title: "common.retry") { bootstrap.reload() }
                    }.padding(24)
                }
            }
            .environmentObject(preferences)
            .environment(\.locale, preferences.locale)
            .environment(\.layoutDirection, preferences.direction)
            .preferredColorScheme(preferences.appearance.scheme)
            .tint(.primary)
        }
    }
}
