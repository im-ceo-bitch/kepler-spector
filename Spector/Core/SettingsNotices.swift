import Foundation
import Combine
import CoreLocation
import UserNotifications

enum NotificationPermission: Equatable {
    case unknown, notDetermined, denied, allowed

    init(_ status: UNAuthorizationStatus) {
        switch status {
        case .notDetermined: self = .notDetermined
        case .denied: self = .denied
        case .authorized, .provisional, .ephemeral: self = .allowed
        @unknown default: self = .unknown
        }
    }

    var titleKey: String {
        switch self {
        case .unknown: return "settings.permissionUnknown"
        case .notDetermined: return "settings.permissionPending"
        case .denied: return "settings.permissionDenied"
        case .allowed: return "settings.permissionAllowed"
        }
    }
}

enum SettingsNotice: String, Identifiable {
    case notifications, location
    var id: String { rawValue }
    var titleKey: String {
        switch self {
        case .notifications: return "settings.alertsAction"
        case .location: return "settings.locationAction"
        }
    }

    static func current(tripAlerts: Bool, notifications: NotificationPermission, location: CLAuthorizationStatus) -> [Self] {
        var result: [Self] = []
        if tripAlerts && (notifications == .denied || notifications == .notDetermined) {
            result.append(.notifications)
        }
        if location == .denied || location == .restricted {
            result.append(.location)
        }
        return result
    }
}

@MainActor
final class NotificationPreferences: ObservableObject {
    @Published private(set) var permission: NotificationPermission = .unknown
    @Published private(set) var requesting = false
    @Published private(set) var requestFailed = false

    private var readGeneration = 0

    func refresh() async {
        readGeneration &+= 1
        let generation = readGeneration
        let settings = await UNUserNotificationCenter.current().notificationSettings()
        guard !Task.isCancelled, generation == readGeneration else { return }
        let value = NotificationPermission(settings.authorizationStatus)
        if permission != value { permission = value }
        if requestFailed && value != .notDetermined { requestFailed = false }
    }

    func request() async {
        guard !requesting else { return }
        requesting = true
        requestFailed = false
        defer { requesting = false }
        do {
            _ = try await UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .badge, .sound])
        } catch {
            requestFailed = true
        }
        await refresh()
    }
}
