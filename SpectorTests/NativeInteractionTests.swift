import XCTest
import SwiftUI
import UIKit
import CoreLocation
@testable import Spector

final class NativeInteractionTests: XCTestCase {
    func testThreeUniqueNativeDetents() {
        XCTAssertEqual(RidePanelPosition.detents.count, 3)
        XCTAssertEqual(RidePanelPosition.compact.detent, .height(214))
        XCTAssertEqual(RidePanelPosition.expanded.detent, .fraction(0.61))
        XCTAssertEqual(RidePanelPosition.full.detent, .large)
    }

    func testNoticeCountUsesRealPermissionStatesOnly() {
        XCTAssertEqual(SettingsNotice.current(tripAlerts: false, notifications: .denied, location: .notDetermined), [])
        XCTAssertEqual(SettingsNotice.current(tripAlerts: true, notifications: .unknown, location: .notDetermined), [])
        XCTAssertEqual(SettingsNotice.current(tripAlerts: true, notifications: .notDetermined, location: .authorizedWhenInUse), [.notifications])
        XCTAssertEqual(SettingsNotice.current(tripAlerts: true, notifications: .denied, location: .denied), [.notifications, .location])
        XCTAssertEqual(SettingsNotice.current(tripAlerts: true, notifications: .allowed, location: .authorizedWhenInUse), [])
        XCTAssertEqual(SettingsNotice.current(tripAlerts: false, notifications: .allowed, location: .restricted), [.location])
    }

    func testNotificationAuthorizationMapping() {
        XCTAssertEqual(NotificationPermission(.notDetermined), .notDetermined)
        XCTAssertEqual(NotificationPermission(.denied), .denied)
        XCTAssertEqual(NotificationPermission(.authorized), .allowed)
        XCTAssertEqual(NotificationPermission(.provisional), .allowed)
    }

    @MainActor
    func testLocalProfileAndPreferencesPersist() throws {
        let suite = "SpectorTests.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let prefs = AppPreferences(defaults: defaults)
        XCTAssertNil(prefs.initials)
        XCTAssertTrue(prefs.hapticsEnabled)
        prefs.displayName = "  Aziz Kodirov  "
        prefs.language = .russian
        prefs.appearance = .dark
        prefs.tripAlertsEnabled = true
        prefs.hapticsEnabled = false
        XCTAssertEqual(prefs.initials, "AK")
        let restored = AppPreferences(defaults: defaults)
        XCTAssertEqual(restored.cleanDisplayName, "Aziz Kodirov")
        XCTAssertEqual(restored.initials, "AK")
        XCTAssertEqual(restored.language, .russian)
        XCTAssertEqual(restored.appearance, .dark)
        XCTAssertTrue(restored.tripAlertsEnabled)
        XCTAssertFalse(restored.hapticsEnabled)
    }

    @MainActor
    func testLocalAvatarIsBoundedAndRemovable() throws {
        let suite = "SpectorTests.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let prefs = AppPreferences(defaults: defaults)
        let renderer = UIGraphicsImageRenderer(size: CGSize(width: 400, height: 400))
        let image = renderer.image { context in
            UIColor.black.setFill()
            context.fill(CGRect(x: 0, y: 0, width: 400, height: 400))
        }
        XCTAssertFalse(prefs.setAvatar(from: Data([0, 1, 2])))
        XCTAssertTrue(prefs.setAvatar(from: try XCTUnwrap(image.pngData())))
        let bytes = try XCTUnwrap(defaults.data(forKey: "spector.avatar"))
        XCTAssertLessThanOrEqual(bytes.count, 200_000)
        let restored = AppPreferences(defaults: defaults)
        XCTAssertNotNil(restored.avatar)
        let thumbnail = try XCTUnwrap(restored.avatar?.cgImage)
        XCTAssertLessThanOrEqual(max(thumbnail.width, thumbnail.height), 256)
        restored.removeAvatar()
        XCTAssertNil(restored.avatar)
        XCTAssertNil(defaults.data(forKey: "spector.avatar"))
    }
}
