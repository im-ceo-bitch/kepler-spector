import SwiftUI

@main
@MainActor
struct SpectorApp: App {
    @StateObject private var preferences = AppPreferences()
    @StateObject private var trip = TripStore(service: DemoRideService(archive: SpectorApp.activeArchive),
                                              shortcuts: .passenger(), restorePassenger: SpectorApp.activeArchive != nil)

    private static var activeArchive: ActiveRideArchive? {
        #if DEBUG
        if ProcessInfo.processInfo.arguments.contains("-isolatedUITest") { return nil }
        #endif
        return .application
    }
    @StateObject private var location = LocationProvider()
    var body: some Scene {
        WindowGroup {
            SpectorRootView(store: trip, location: location)
                .environmentObject(preferences)
                .environment(\.locale, preferences.locale)
                .environment(\.layoutDirection, preferences.direction)
                .preferredColorScheme(preferences.appearance.scheme)
                .tint(.primary)
        }
    }
}
