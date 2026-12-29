import SwiftUI

/// The game never receives a booking. Its presentation is scoped to a single
/// passenger order, even across a reassignment or an application resume.
struct SpectorDriveLaunch: Identifiable {
    let id: UUID

    static func permitted(_ phase: RidePhase) -> Bool {
        phase == .searching || phase == .assigned
    }

    func permits(rideID: UUID?, phase: RidePhase?, expired: Bool, changing: Bool) -> Bool {
        guard rideID == id, let phase, !expired, !changing else { return false }
        return Self.permitted(phase)
    }

    func opensOrder(_ url: URL) -> Bool {
        RideLink.id(from: url) == id
    }

    static func pickup(phase: RidePhase, stale: Bool, eta: Date?, now: Date) -> Date? {
        guard phase == .assigned, !stale, let eta, eta > now else { return nil }
        return eta
    }

    // RideHome normally observes every 3 s. A presentation transition can
    // suspend that view's task. Wait through three ordinary observation cycles
    // and use the store's guarded read only if its confirmation stops advancing.
    static func fallbackDue(confirmed: Date?, failed: Bool, now: Date) -> Bool {
        guard let confirmed, confirmed <= now else { return true }
        return now.timeIntervalSince(confirmed) >= (failed ? 30 : 9)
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
        launch.permits(rideID: store.ride?.id, phase: store.ride?.phase,
                       expired: store.hasExpiredPairing, changing: store.connectionChangePending)
    }

    var body: some View {
        GeometryReader { geo in
            let top = geo.safeAreaInsets.top
            let bottom = geo.safeAreaInsets.bottom
            let deck = DriveDeck(width: geo.size.width, height: geo.size.height + top + bottom,
                                 top: top, bottom: bottom)
            ZStack(alignment: .top) {
                if loadFailed {
                    VStack(spacing: 16) {
                        Image(systemName: "exclamationmark.triangle").font(.title)
                        Text(verbatim: preferences.localized("drive.unavailable"))
                            .multilineTextAlignment(.center).font(.callout)
                        Button {
                            loadFailed = false
                        } label: {
                            Text(verbatim: preferences.localized("common.retry"))
                                .font(.headline).padding(.horizontal, 24).frame(minHeight: 48)
                                .foregroundStyle(.black).background(.white, in: Capsule())
                        }
                        .buttonStyle(.plain)
                        .accessibilityIdentifier("drive.retry")
                        Button(action: close) {
                            Text(verbatim: preferences.localized("drive.return"))
                                .font(.headline).padding()
                                .background(.white.opacity(0.15), in: Capsule())
                        }.buttonStyle(.plain)
                    }
                    .padding().frame(maxWidth: .infinity, maxHeight: .infinity)
                } else {
                    SpectorDriveGame(active: scenePhase == .active && allowed, deck: deck,
                                     fail: { loadFailed = true })
                }
                rideBar(deck).padding(.top, deck.upper)
            }
            .foregroundStyle(.white)
            .frame(width: deck.width, height: deck.height)
            .background(Color.black)
            .offset(y: -top)
        }
        .background(Color.black.ignoresSafeArea())
        .preferredColorScheme(.dark)
        .statusBarHidden(true)
        .onChange(of: allowed, initial: true) { _, permitted in if !permitted { close() } }
        .onOpenURL { url in if launch.opensOrder(url) { close() } }
        .task(id: scenePhase == .active && allowed ? store.statusWatch : nil) {
            guard scenePhase == .active, allowed, let token = store.statusWatch else { return }
            await watchConfirmation(token)
        }
    }

    private func watchConfirmation(_ token: UUID) async {
        while !Task.isCancelled {
            do { try await Task.sleep(for: .seconds(3)) } catch { return }
            guard !Task.isCancelled, store.statusWatch == token, store.ride?.id == launch.id else { return }
            store.checkPairingExpiry()
            guard allowed else { close(); return }
            guard SpectorDriveLaunch.fallbackDue(confirmed: store.confirmedAt, failed: store.statusFailed,
                                                now: Date()) else { continue }
            // TripStore serializes with its in-flight request and checks the ride
            // revision again after await. Do not restart the network observer.
            await store.refreshStatus()
            if store.statusFailed {
                do { try await Task.sleep(for: .seconds(27)) } catch { return }
            }
        }
    }

    private func rideBar(_ deck: DriveDeck) -> some View {
        TimelineView(.periodic(from: .now, by: 5)) { _ in
            // A store update can be newer than the timeline's scheduled date.
            let now = Date()
            let stale = store.statusFreshness(at: now) == .stale
            HStack(spacing: 10) {
                if let ride = store.ride, ride.id == launch.id {
                    let eta = SpectorDriveLaunch.pickup(phase: ride.phase, stale: stale, eta: store.eta,
                                                        now: now)
                    Button(action: close) {
                        HStack(spacing: 8) {
                            Circle().fill(stale ? Color.orange : Color(red: 0.59, green: 0.96, blue: 0.76))
                                .frame(width: 7, height: 7).accessibilityHidden(true)
                            Text(verbatim: preferences.localized(stale ? "drive.checkRide" : ride.phase.titleKey))
                                .lineLimit(2).minimumScaleFactor(0.8)
                                .multilineTextAlignment(.leading)
                            if let eta {
                                HStack(spacing: 4) {
                                    Text(verbatim: preferences.localized("activity.pickup"))
                                    Text(eta, style: .time).monospacedDigit()
                                }
                                .font(.system(size: 12, weight: .medium))
                                .lineLimit(1).minimumScaleFactor(0.82).layoutPriority(1)
                            }
                        }
                        .font(.system(size: 14, weight: .medium))
                        .frame(minHeight: 44)
                        .contentShape(Rectangle())
                        .shadow(color: .black.opacity(0.55), radius: 3, y: 1)
                    }
                    .buttonStyle(.plain)
                    .accessibilityHint(Text(verbatim: preferences.localized("drive.return")))
                    .accessibilityIdentifier("drive.rideStatus")
                }
                Spacer(minLength: 0)
                Button(action: close) {
                    Image(systemName: "xmark")
                        .font(.system(size: 15, weight: .semibold))
                        .frame(width: 36, height: 36)
                        .background(.black.opacity(0.38), in: Circle())
                        .overlay(Circle().strokeBorder(.white.opacity(0.20), lineWidth: 0.75))
                        .frame(width: 44, height: 44).contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(Text(verbatim: preferences.localized("drive.return")))
                .accessibilityIdentifier("drive.close")
            }
            .padding(.leading, deck.inset + 3).padding(.trailing, deck.inset - 4)
            .frame(height: deck.headerHeight)
        }
    }
}
