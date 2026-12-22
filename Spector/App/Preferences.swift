import SwiftUI
import Combine

enum AppAppearance: String, CaseIterable, Identifiable { case system, light, dark; var id: String { rawValue }; var key: String { "appearance.\(rawValue)" }; var scheme: ColorScheme? { self == .light ? .light : self == .dark ? .dark : nil } }
enum AppLanguage: String, CaseIterable, Identifiable { case english = "en", russian = "ru", arabic = "ar"; var id: String { rawValue }; var title: String { self == .english ? "English" : self == .russian ? "Русский" : "العربية" } }

@MainActor
final class AppPreferences: ObservableObject {
    @Published var appearance: AppAppearance = AppAppearance(rawValue: UserDefaults.standard.string(forKey: "appearance") ?? "") ?? .system { didSet { UserDefaults.standard.set(appearance.rawValue, forKey: "appearance") } }
    @Published var language: AppLanguage = AppLanguage(rawValue: UserDefaults.standard.string(forKey: "language") ?? "") ?? (Locale.preferredLanguages.first?.hasPrefix("ar") == true ? .arabic : Locale.preferredLanguages.first?.hasPrefix("ru") == true ? .russian : .english) { didSet { UserDefaults.standard.set(language.rawValue, forKey: "language") } }
    var locale: Locale { Locale(identifier: language.rawValue) }
    var direction: LayoutDirection { language == .arabic ? .rightToLeft : .leftToRight }
}
