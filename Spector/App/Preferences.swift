import SwiftUI
import Combine
import Foundation
import UIKit
import ImageIO
import UniformTypeIdentifiers

enum AppAppearance: String, CaseIterable, Identifiable {
    case system, light, dark
    var id: String { rawValue }
    var key: String { "appearance.\(rawValue)" }
    var scheme: ColorScheme? {
        switch self {
        case .system: return nil
        case .light: return .light
        case .dark: return .dark
        }
    }
}

enum AppLanguage: String, CaseIterable, Identifiable {
    case english = "en", russian = "ru", arabic = "ar"
    var id: String { rawValue }
    var title: String {
        switch self {
        case .english: return "English"
        case .russian: return "Русский"
        case .arabic: return "العربية"
        }
    }
}

@MainActor
final class AppPreferences: ObservableObject {
    private let defaults: UserDefaults
    @Published var appearance: AppAppearance { didSet { defaults.set(appearance.rawValue, forKey: "appearance") } }
    @Published var language: AppLanguage { didSet { defaults.set(language.rawValue, forKey: "language") } }
    @Published var displayName: String { didSet { defaults.set(displayName, forKey: "spector.displayName") } }
    @Published var tripAlertsEnabled: Bool { didSet { defaults.set(tripAlertsEnabled, forKey: "spector.tripAlerts") } }
    @Published private(set) var avatar: UIImage?
    @Published var hapticsEnabled: Bool { didSet { defaults.set(hapticsEnabled, forKey: "spector.haptics") } }

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        appearance = AppAppearance(rawValue: defaults.string(forKey: "appearance") ?? "") ?? .system
        let preferred = Locale.preferredLanguages.first ?? "en"
        language = AppLanguage(rawValue: defaults.string(forKey: "language") ?? "") ??
            (preferred.hasPrefix("ar") ? .arabic : preferred.hasPrefix("ru") ? .russian : .english)
        displayName = defaults.string(forKey: "spector.displayName") ?? ""
        tripAlertsEnabled = defaults.bool(forKey: "spector.tripAlerts")
        avatar = defaults.data(forKey: "spector.avatar").flatMap { UIImage(data: $0) }
        hapticsEnabled = defaults.object(forKey: "spector.haptics") as? Bool ?? true
    }

    var locale: Locale { Locale(identifier: language.rawValue) }
    var direction: LayoutDirection { language == .arabic ? .rightToLeft : .leftToRight }
    var cleanDisplayName: String { String(displayName.trimmingCharacters(in: .whitespacesAndNewlines).prefix(60)) }
    var initials: String? {
        let result = cleanDisplayName.split(whereSeparator: { $0.isWhitespace })
            .prefix(2).compactMap(\.first).map { String($0).uppercased() }.joined()
        return result.isEmpty ? nil : result
    }

    // Keep the synchronous entry point available for the tiny images in unit tests.
    // PhotosPicker uses the asynchronous path so JPEG encoding never blocks scrolling.
    @discardableResult
    func setAvatar(from data: Data) -> Bool {
        installAvatar(Self.thumbnail(from: data))
    }

    func importAvatar(_ data: Data) async throws -> Bool {
        try Task.checkCancellation()
        let worker = Task.detached(priority: .userInitiated) {
            Self.thumbnail(from: data)
        }
        let encoded = await withTaskCancellationHandler {
            await worker.value
        } onCancel: {
            worker.cancel()
        }
        try Task.checkCancellation()
        return installAvatar(encoded)
    }

    private nonisolated static func thumbnail(from data: Data) -> Data? {
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: 256,
            kCGImageSourceShouldCacheImmediately: true
        ]
        let encoded = NSMutableData()
        guard !Task.isCancelled,
              let source = CGImageSourceCreateWithData(data as CFData, nil),
              let thumbnail = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary),
              !Task.isCancelled,
              let destination = CGImageDestinationCreateWithData(
                encoded as CFMutableData, UTType.jpeg.identifier as CFString, 1, nil
              ) else { return nil }
        let properties: [CFString: Any] = [kCGImageDestinationLossyCompressionQuality: 0.82]
        CGImageDestinationAddImage(destination, thumbnail, properties as CFDictionary)
        guard CGImageDestinationFinalize(destination), encoded.length <= 200_000 else { return nil }
        return encoded as Data
    }

    private func installAvatar(_ data: Data?) -> Bool {
        guard let data, let image = UIImage(data: data) else { return false }
        defaults.set(data, forKey: "spector.avatar")
        avatar = image
        return true
    }

    func removeAvatar() {
        defaults.removeObject(forKey: "spector.avatar")
        avatar = nil
    }

    // Avoid repeated filesystem lookups as each keystroke filters Settings.
    private static let localizationBundles: [String: Bundle] = {
        var result: [String: Bundle] = [:]
        for language in AppLanguage.allCases {
            if let path = Bundle.main.path(forResource: language.rawValue, ofType: "lproj"),
               let bundle = Bundle(path: path) {
                result[language.rawValue] = bundle
            }
        }
        return result
    }()

    func localized(_ key: String) -> String {
        let bundle = Self.localizationBundles[language.rawValue] ?? Bundle.main
        return bundle.localizedString(forKey: key, value: nil, table: nil)
    }
}
