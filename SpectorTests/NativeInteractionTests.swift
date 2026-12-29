import XCTest
import SwiftUI
import UIKit
import CoreLocation
@testable import Spector

final class NativeInteractionTests: XCTestCase {
    func testMapTitleMatchesSelectedLabelLanguage() {
        let names = ["name_ar": "الرياض", "name_en": "Riyadh", "name": "الرياض"]
        XCTAssertEqual(AtlasPlace.tileTitle(names, language: "ar"), "الرياض")
        XCTAssertEqual(AtlasPlace.tileTitle(names, language: "en"), "Riyadh")
        XCTAssertEqual(AtlasPlace.tileTitle(["name_ru": "Ташкент", "name": "Toshkent"], language: "ru"), "Ташкент")
        XCTAssertEqual(AtlasPlace.tileTitle(["name_ar": " ", "name_en": "RUH"], language: "ar"), "RUH")
        XCTAssertNil(AtlasPlace.tileTitle(["number": "29"], language: "en"))
    }

    @MainActor
    func testMapCopyAndLayoutFollowAppLanguage() throws {
        let suite = "MapLanguage.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let prefs = AppPreferences(defaults: defaults)
        for language in AppLanguage.allCases {
            prefs.language = language
            XCTAssertEqual(prefs.direction, language == .arabic ? .rightToLeft : .leftToRight)
            for key in ["map.mode.standard", "map.mode.driving", "map.theme.system", "map.theme.day",
                        "map.theme.night", "map.appearance", "map.source.preview", "map.source.bundled",
                        "map.mode.unavailable", "map.theme.noNight", "drive.download", "drive.loading", "drive.optional"] {
                let label = SpectorCopy.text(key, locale: prefs.locale)
                XCTAssertFalse(label.isEmpty)
                XCTAssertNotEqual(label, key)
                XCTAssertNotEqual(label, prefs.localized("common.error"))
                if language != .english {
                    XCTAssertNotEqual(label, SpectorCopy.text(key, language: "en"))
                }
            }
        }
    }

    func testExplicitLocalizationAndFallback() {
        XCTAssertEqual(SpectorCopy.text("ride.cancel", locale: Locale(identifier: "ru_RU")), "Отменить заказ")
        XCTAssertEqual(SpectorCopy.text("ride.cancel", locale: Locale(identifier: "ar_SA")), "إلغاء الطلب")
        XCTAssertEqual(SpectorCopy.text("ride.cancel", locale: Locale(identifier: "en_US")), "Cancel request")
        XCTAssertEqual(SpectorCopy.text("ride.cancel", language: "uz_UZ"), "Cancel request")
        XCTAssertEqual(SpectorCopy.text("missing.test.key", language: "ru"), "Что-то пошло не так")
        XCTAssertEqual(SpectorCopy.text("address.search", language: "ru"), "Поиск адреса")
        XCTAssertEqual(SpectorCopy.text("address.clearSearch", language: "ar"), "مسح البحث")
        XCTAssertEqual(SpectorCopy.text(FareClass.comfort.titleKey, language: "ar"), "كومفورت")
        for fare in FareClass.allCases {
            XCTAssertEqual(SpectorCopy.text(fare.titleKey, language: "en"), fare.title)
        }
        for language in ["en", "ru", "ar"] {
            for key in ["home.where", "ride.cancel", "active.cancelQuestion", "order.book", "ride.phase.searching",
                        "address.search", "address.searching", "address.quickActions", "address.clearSearch"] {
                XCTAssertNotEqual(SpectorCopy.text(key, language: language), key)
            }
        }
    }

    func testDesignGeometry() {
        XCTAssertEqual(SpectorDesign.Radius.compact, 28)
        XCTAssertEqual(SpectorDesign.Radius.card, 36)
        XCTAssertEqual(SpectorDesign.Radius.hero, 42)
        XCTAssertGreaterThanOrEqual(SpectorDesign.Size.tap, 44)
        XCTAssertEqual(SpectorDesign.Size.primary, 56)
    }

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
