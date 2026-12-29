import SwiftUI

/// A passenger-only, offline mini-game. It cannot mutate the booking or access trip data.
struct SpectorDriveLaunch: Identifiable {
    let id: UUID

    static func permitted(_ phase: RidePhase) -> Bool {
        phase == .searching || phase == .assigned
    }
}

@MainActor
struct SpectorDriveView: View {
    @ObservedObject var store: TripStore
    let launch: SpectorDriveLaunch
    let close: () -> Void
    @EnvironmentObject private var preferences: AppPreferences
    @Environment(\.scenePhase) private var scenePhase
    @State private var loadFailed = false

    private var allowed: Bool {
        guard let ride = store.ride, ride.id == launch.id else { return false }
        return SpectorDriveLaunch.permitted(ride.phase) && !store.hasExpiredPairing && !store.connectionChangePending
    }

    var body: some View {
        VStack(spacing: 0) {
            TimelineView(.periodic(from: .now, by: 15)) { context in
                HStack(spacing: 10) {
                    Image(systemName: "car.fill")
                        .font(.system(size: 20, weight: .semibold))
                        .frame(width: 35, height: 35)
                    VStack(alignment: .leading, spacing: 2) {
                        if let ride = store.ride {
                            Text(verbatim: preferences.localized(ride.phase.titleKey))
                                .font(.subheadline.weight(.semibold))
                                .accessibilityIdentifier("drive.rideStatus")
                            if store.statusFreshness(at: context.date) == .stale {
                                Text(verbatim: preferences.localized("drive.checkRide"))
                                    .font(.caption).foregroundStyle(.orange)
                            } else {
                                Text(verbatim: preferences.localized("drive.waiting"))
                                    .font(.caption).foregroundStyle(.secondary)
                            }
                        }
                    }
                    Spacer(minLength: 8)
                    Button(action: close) {
                        Image(systemName: "xmark")
                            .font(.system(size: 18, weight: .semibold))
                            .frame(width: 44, height: 44)
                            .background(.white.opacity(0.12), in: Circle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(Text(verbatim: preferences.localized("drive.return")))
                    .accessibilityIdentifier("drive.close")
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 6)
                .background(Color.black)
            }
            if loadFailed {
                VStack(spacing: 14) {
                    Image(systemName: "exclamationmark.triangle").font(.title)
                    Text(verbatim: preferences.localized("drive.unavailable"))
                        .multilineTextAlignment(.center).font(.callout)
                    Button(action: close) {
                        Text(verbatim: preferences.localized("drive.return"))
                            .font(.headline).padding()
                            .background(.white.opacity(0.15), in: Capsule())
                    }.buttonStyle(.plain)
                }.frame(maxWidth: .infinity, maxHeight: .infinity).padding()
            } else {
                SpectorDriveGame(active: scenePhase == .active && allowed,
                                 fail: { loadFailed = true })
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .accessibilityIdentifier("drive.game")
            }
        }
        .background(Color.black.ignoresSafeArea())
        .preferredColorScheme(.dark)
        .onAppear { if !allowed { close() } }
        .onChange(of: allowed) { _, nowAllowed in if !nowAllowed { close() } }
        .onChange(of: store.ride?.id) { _, id in if id != launch.id { close() } }
    }
}
