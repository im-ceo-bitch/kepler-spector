import SwiftUI

/// iOS already presents a launch screen. Mount the trip UI immediately so
/// recovery, local maps and controls are usable without a second timed splash.
@MainActor
struct SpectorRootView: View {
    @ObservedObject var store: TripStore
    @ObservedObject var location: LocationProvider
    @EnvironmentObject private var bootstrap: PassengerBootstrap

    var body: some View {
        RideHomeView(store: store, location: location, splashFinished: true)
            .onChange(of: store.connectionChangePending) { _, pending in
                guard pending, case .passenger(let current) = bootstrap.state, current === store else { return }
                // Renewal and sign-out reach this point only after the Keychain
                // transaction. Recreate observers for the new credential now.
                bootstrap.reload()
            }
    }
}
