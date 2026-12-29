import SwiftUI
import CryptoKit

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
    private enum Stage {
        case checking, offer, loading, available(URL)
        case failed(retryDownload: Bool)
    }
    @State private var stage: Stage = .checking
    @State private var operation: Task<Void, Never>?
    @State private var requestedBytes: Int64 = 0
    @State private var readyBytes: Int64 = 0
    @State private var closing = false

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
                if case let .available(resources) = stage, allowed {
                    SpectorDriveGame(resources: resources, active: scenePhase == .active && allowed, deck: deck,
                                     fail: { stage = .failed(retryDownload: false) })
                        .id(resources)
                } else {
                    preparation(deck)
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
        .onAppear {
            guard allowed, !closing else { return }
            switch stage {
            case .checking: prepare(download: false)
            case .loading: prepare(download: true)
            default: break
            }
        }
        .onDisappear { operation?.cancel() }
        .onChange(of: allowed, initial: true) { _, permitted in if !permitted { dismissGame() } }
        .onOpenURL { url in if launch.opensOrder(url) { dismissGame() } }
        .task(id: scenePhase == .active && allowed ? store.statusWatch : nil) {
            guard scenePhase == .active, allowed, let token = store.statusWatch else { return }
            await watchConfirmation(token)
        }
        .task(id: scenePhase == .active && allowed ? store.statusWatch : nil) {
            guard scenePhase == .active, allowed, store.statusWatch != nil else { return }
            await store.observeETA(id: launch.id)
        }
    }

    private func dismissGame() {
        guard !closing else { return }
        closing = true
        operation?.cancel()
        close()
    }

    private func prepare(download: Bool) {
        guard allowed, !closing else { dismissGame(); return }
        operation?.cancel()
        readyBytes = 0
        stage = download ? .loading : .checking
        operation = Task {
            do {
                let path = try await DriveAssets.prepare(download: download) { done, total in
                    guard !Task.isCancelled, allowed, !closing else { return }
                    requestedBytes = total
                    readyBytes = done
                }
                try Task.checkCancellation()
                guard allowed, !closing else { dismissGame(); return }
                stage = path.map(Stage.available) ?? .offer
            } catch {
                guard !Task.isCancelled, !closing else { return }
                stage = .failed(retryDownload: download)
            }
        }
    }

    /// A bundle never needs connectivity. A separate pack is fetched only
    /// after an explicit tap. The order bar remains reachable at every stage.
    private func preparation(_ deck: DriveDeck) -> some View {
        ScrollView {
            VStack(spacing: 16) {
                switch stage {
                case .checking, .available:
                    ProgressView().tint(.white)
                case .offer:
                    prompt(failure: false, download: true)
                case .loading:
                    Text(verbatim: preferences.localized("drive.transfer")).font(.headline)
                    if requestedBytes > 0 {
                        ProgressView(value: Double(readyBytes), total: Double(requestedBytes))
                            .tint(.white).frame(maxWidth: 260)
                            .accessibilityLabel(Text(verbatim: preferences.localized("drive.transfer")))
                            .accessibilityIdentifier("drive.transfer")
                    } else {
                        ProgressView().tint(.white)
                    }
                case .failed(let retryDownload):
                    prompt(failure: true, download: retryDownload)
                }
                Button(action: dismissGame) {
                    Text(verbatim: preferences.localized("drive.return"))
                        .font(.headline).padding(.horizontal, 24).frame(minHeight: 48)
                        .background(.white.opacity(0.15), in: Capsule())
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("drive.return")
            }
            .multilineTextAlignment(.center)
            .padding(.horizontal, 24).padding(.vertical, 12)
            .frame(maxWidth: .infinity, minHeight: deck.menuHeight)
        }
        .scrollBounceBehavior(.basedOnSize)
        .padding(.top, deck.upper + deck.headerHeight)
        .padding(.bottom, deck.lower)
    }

    @ViewBuilder private func prompt(failure: Bool, download: Bool) -> some View {
        Image(systemName: failure ? "exclamationmark.triangle" : "gamecontroller")
            .font(.title).accessibilityHidden(true)
        Text(verbatim: preferences.localized(failure ? "drive.unavailable" : "drive.optional"))
            .font(.callout)
        Button { prepare(download: download) } label: {
            VStack(spacing: 2) {
                Text(verbatim: preferences.localized(failure ? "common.retry" : "drive.download"))
                    .font(.headline)
                if !failure, requestedBytes > 0 {
                    Text(verbatim: ByteCountFormatStyle(style: .file, locale: preferences.locale).format(requestedBytes))
                        .font(.caption.weight(.medium)).monospacedDigit()
                }
            }
            .padding(.horizontal, 24).padding(.vertical, 9).frame(minHeight: 48)
            .foregroundStyle(.black).background(.white, in: Capsule())
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier(failure ? "drive.retry" : "drive.download")
    }

    private func watchConfirmation(_ token: UUID) async {
        while !Task.isCancelled {
            do { try await Task.sleep(for: .seconds(3)) } catch { return }
            guard !Task.isCancelled, store.statusWatch == token, store.ride?.id == launch.id else { return }
            store.checkPairingExpiry()
            guard allowed else { dismissGame(); return }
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
        // The covered home screen may no longer own a deadline task. Wake
        // at the actual expiry even when there is no new network response.
        let start = Date()
        let events: [Date?] = [store.telemetryDeadline, store.eta, store.connection?.expires,
                               store.confirmedAt?.addingTimeInterval(RideStatusFreshness.maximumAge)]
        let schedule = [start] + events.compactMap { $0 }.filter { $0 > start }.sorted()
        return TimelineView(.explicit(schedule)) { _ in
            // A store update can be newer than the timeline's scheduled date.
            let now = Date()
            let stale = store.statusFreshness(at: now) == .stale
            HStack(spacing: 10) {
                if let ride = store.ride, ride.id == launch.id {
                    let eta = SpectorDriveLaunch.pickup(phase: ride.phase, stale: stale, eta: store.eta,
                                                        now: now)
                    let checking = !stale && ride.phase == .assigned && eta == nil && store.isConnected
                    let status = stale ? "drive.checkRide" : (checking ? "active.etaPickupPending" : ride.phase.titleKey)
                    Button(action: dismissGame) {
                        HStack(spacing: 8) {
                            Circle().fill(stale ? Color.orange : Color(red: 0.59, green: 0.96, blue: 0.76))
                                .frame(width: 7, height: 7).accessibilityHidden(true)
                            Text(verbatim: preferences.localized(status))
                                .lineLimit(2).minimumScaleFactor(0.8)
                                .multilineTextAlignment(.leading)
                            if let eta {
                                HStack(spacing: 4) {
                                    Text(verbatim: preferences.localized("activity.pickup"))
                                    if !Calendar.current.isDateInToday(eta) {
                                        Text(eta, format: .dateTime.day().month(.abbreviated))
                                    }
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
                Button(action: dismissGame) {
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

/// The signed app chooses the origin, names, maximum file lengths and hashes.
/// A check for local assets never opens a network connection.
enum DriveAssets {
    enum Failure: Error { case invalidPack }
    typealias Progress = @MainActor @Sendable (_ installed: Int64, _ requested: Int64) -> Void

    static var bundleDirectory: URL? {
        Bundle.main.resourceURL?.appendingPathComponent("SpectorDrive", isDirectory: true)
    }

    /// Renderer defaults must never access the manifest-only test bundle.
    static var defaultDirectory: URL? {
        guard let folder = bundleDirectory,
              !FileManager.default.fileExists(atPath: folder.appendingPathComponent("origin.txt").path)
        else { return nil }
        return folder
    }

    /// On-disk bytes for the packed resources, before Metal expands the meshes.
    static let sizes: [String: Int64] = [
        "car.bin": 8_177_628,
        "road.bin": 14_316_516,
        "canyon.bin": 14_704_044,
        "oasis.bin": 19_956_492,
        "noise.rgba": 1_638_400,
        "shade.rg": 8_388_608,
        "logo.rgba": 1_600_640,
        "sign.rgba": 2_097_152,
        "reflection.rgba": 8_388_608,
        "stone.rgba": 1_638_400,
        "horn.wav": 35_324,
        "comfort.sdb": 245_252,
        "fleet.sdf": 15_316_306,
        "traffic.bin": 3_086_968,
        "road.runs": 832,
        "canyon.runs": 856,
        "oasis.runs": 712,
    ]
    static let filenames = Set(sizes.keys)

    static func origin(_ text: String) throws -> URL {
        let raw = text.trimmingCharacters(in: .whitespacesAndNewlines)
        let pattern = #"^https://[a-z0-9.-]+(?::[0-9]{1,5})?(?:/[A-Za-z0-9._~-]+)*$"#
        guard raw.utf8.count <= 2048, raw.range(of: pattern, options: .regularExpression) != nil,
              let parts = URLComponents(string: raw), parts.scheme == "https",
              let host = parts.host, host.split(separator: ".", omittingEmptySubsequences: false).allSatisfy({
                  (1...63).contains($0.count) && $0.first != "-" && $0.last != "-"
              }), parts.port.map({ (1...65535).contains($0) }) ?? true,
              parts.user == nil, parts.password == nil, parts.query == nil, parts.fragment == nil,
              !parts.path.split(separator: "/").contains(where: { $0 == "." || $0 == ".." }),
              let url = parts.url, url.absoluteString == raw else { throw Failure.invalidPack }
        return url
    }

    private static func sha(_ bytes: Data) -> String {
        SHA256.hash(data: bytes).map { String(format: "%02x", $0) }.joined()
    }

    static func manifest(_ data: Data) throws -> [String: String] {
        guard data.count <= 4096, let lines = String(data: data, encoding: .utf8) else { throw Failure.invalidPack }
        var hashes: [String: String] = [:]
        for line in lines.split(whereSeparator: { $0.isNewline }) {
            let fields = line.components(separatedBy: "  ")
            guard fields.count == 2, filenames.contains(fields[1]), hashes[fields[1]] == nil,
                  AtlasCatalog.digest(fields[0]) else { throw Failure.invalidPack }
            hashes[fields[1]] = fields[0]
        }
        guard hashes.count == filenames.count else { throw Failure.invalidPack }
        return hashes
    }

    static func verified(_ file: URL, hash: String) -> Bool {
        guard let limit = sizes[file.lastPathComponent] else { return false }
        return verified(file, hash: hash, length: 1...limit)
    }

    private static func verified(_ file: URL, hash: String, length: ClosedRange<Int64>) -> Bool {
        guard file.isFileURL,
              let attributes = try? FileManager.default.attributesOfItem(atPath: file.path),
              attributes[.type] as? FileAttributeType == .typeRegular,
              let size = (attributes[.size] as? NSNumber)?.int64Value, length.contains(size),
              let bytes = try? Data(contentsOf: file, options: .mappedIfSafe),
              bytes.count == size else { return false }
        return sha(bytes) == hash
    }

    static func prepare(download: Bool, progress: Progress? = nil) async throws -> URL? {
        try Task.checkCancellation()
        guard let bundle = bundleDirectory else { throw Failure.invalidPack }
        let data = try Data(contentsOf: bundle.appendingPathComponent("SHA256SUMS"))
        if let full = defaultDirectory {
            for (name, hash) in try manifest(data) {
                try Task.checkCancellation()
                guard verified(full.appendingPathComponent(name), hash: hash) else { throw Failure.invalidPack }
            }
            try Task.checkCancellation()
            return full
        }

        let source = bundle.appendingPathComponent("origin.txt")
        let root = try origin(String(contentsOf: source, encoding: .utf8))
        guard let caches = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first else {
            throw Failure.invalidPack
        }
        let directory = caches.appendingPathComponent("SpectorDrive", isDirectory: true)
            .appendingPathComponent(sha(data), isDirectory: true)
        return try await resolve(root: root, directory: directory, manifest: data,
                                 download: download, progress: progress)
    }

    private static func checkDirectory(_ directory: URL) throws {
        let manager = FileManager.default
        for folder in [directory.deletingLastPathComponent(), directory] where manager.fileExists(atPath: folder.path) {
            let attributes = try manager.attributesOfItem(atPath: folder.path)
            guard attributes[.type] as? FileAttributeType == .typeDirectory else { throw Failure.invalidPack }
        }
    }

    /// Keep verified files on cancellation. Only a complete pack can reach Metal.
    static func resolve(root: URL, directory: URL, manifest data: Data, download: Bool,
                        progress: Progress? = nil) async throws -> URL? {
        try Task.checkCancellation()
        guard try origin(root.absoluteString) == root, directory.isFileURL else { throw Failure.invalidPack }
        try checkDirectory(directory)
        let hashes = try manifest(data)
        var missing: [(name: String, hash: String, size: Int64)] = []
        for (name, hash) in hashes.sorted(by: { $0.key < $1.key }) {
            try Task.checkCancellation()
            guard let size = sizes[name] else { throw Failure.invalidPack }
            if !verified(directory.appendingPathComponent(name), hash: hash) {
                missing.append((name, hash, size))
            }
        }
        try Task.checkCancellation()
        guard !missing.isEmpty else { return directory }
        let total = missing.reduce(Int64(0)) { $0 + $1.size }
        await progress?(0, total)
        try Task.checkCancellation()
        guard download else { return nil }

        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try checkDirectory(directory)
        let config = URLSessionConfiguration.ephemeral
        config.httpCookieStorage = nil
        config.httpShouldSetCookies = false
        config.urlCredentialStorage = nil
        config.urlCache = nil
        config.timeoutIntervalForRequest = 20
        config.timeoutIntervalForResource = 180
        let transferDelegate = DriveTransfer()
        let session = URLSession(configuration: config, delegate: transferDelegate, delegateQueue: nil)
        defer { session.invalidateAndCancel() }

        var installed: Int64 = 0
        for (name, hash, size) in missing {
            try Task.checkCancellation()
            let url = root.appendingPathComponent(name)
            var request = URLRequest(url: url)
            request.setValue("identity", forHTTPHeaderField: "Accept-Encoding")
            let (temporary, response) = try await session.download(for: request, delegate: transferDelegate)
            defer { try? FileManager.default.removeItem(at: temporary) }
            try Task.checkCancellation()
            guard let http = response as? HTTPURLResponse, http.statusCode == 200, http.url == url,
                  verified(temporary, hash: hash, length: size...size) else { throw Failure.invalidPack }
            try Task.checkCancellation()
            try checkDirectory(directory)
            let file = directory.appendingPathComponent(name)
            if FileManager.default.fileExists(atPath: file.path) {
                let attributes = try FileManager.default.attributesOfItem(atPath: file.path)
                guard attributes[.type] as? FileAttributeType == .typeRegular else { throw Failure.invalidPack }
                try Data(contentsOf: temporary, options: .mappedIfSafe).write(to: file, options: .atomic)
            } else {
                try FileManager.default.moveItem(at: temporary, to: file)
            }
            installed += size
            await progress?(installed, total)
        }
        try Task.checkCancellation()
        return directory
    }
}

private final class DriveTransfer: NSObject, URLSessionDownloadDelegate, @unchecked Sendable {
    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) {
        completionHandler(nil)
    }

    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didWriteData bytesWritten: Int64,
                    totalBytesWritten: Int64, totalBytesExpectedToWrite: Int64) {
        guard let name = downloadTask.originalRequest?.url?.lastPathComponent, let limit = DriveAssets.sizes[name],
              max(totalBytesWritten, totalBytesExpectedToWrite) <= limit else {
            downloadTask.cancel()
            return
        }
    }

    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didFinishDownloadingTo location: URL) {
        // URLSession.download(for:delegate:) supplies this URL to the awaiting task.
    }
}
