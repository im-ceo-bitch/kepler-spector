import SwiftUI
import UIKit

/// Scope animations to a specific changing value. Never animate the entire map
/// or inject a time-based delay into a button action.
enum SpectorMotion {
    static func selection(reduceMotion: Bool) -> Animation? {
        reduceMotion ? nil : .spring(response: 0.28, dampingFraction: 0.88, blendDuration: 0.08)
    }
    static func reveal(reduceMotion: Bool) -> Animation? {
        reduceMotion ? nil : .easeOut(duration: 0.19)
    }
    static func panel(reduceMotion: Bool) -> Animation? {
        reduceMotion ? nil : .spring(response: 0.38, dampingFraction: 0.9, blendDuration: 0.1)
    }
    static func touch(down: Bool, reduceMotion: Bool) -> Animation? {
        guard !reduceMotion else { return nil }
        return down ? .easeOut(duration: 0.085) : selection(reduceMotion: false)
    }
    static let brand = Animation.easeOut(duration: 0.52)
    static let splashExit = Animation.easeInOut(duration: 0.22)
    static let splashHold: UInt64 = 880_000_000
    static let splashFade: UInt64 = 220_000_000
}

struct SpectorPressStyle: ButtonStyle {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.isEnabled) private var enabled
    func makeBody(configuration: Configuration) -> some View {
        let down = enabled && configuration.isPressed
        return configuration.label
            .scaleEffect(down && !reduceMotion ? 0.982 : 1)
            .opacity(down ? 0.80 : 1)
            .animation(SpectorMotion.touch(down: down, reduceMotion: reduceMotion), value: down)
    }
}

@MainActor
enum RideFeedback {
    private static let selection = UISelectionFeedbackGenerator()
    private static let notification = UINotificationFeedbackGenerator()
    private static var enabled: Bool {
        UserDefaults.standard.object(forKey: "spector.haptics") as? Bool ?? true
    }
    static func changed() { if enabled { selection.selectionChanged() } }
    static func phase(_ phase: RidePhase) {
        guard enabled else { return }
        switch phase {
        case .arrived, .completed: notification.notificationOccurred(.success)
        case .assigned, .inProgress, .cancelled: selection.selectionChanged()
        case .searching: break
        }
    }
}

struct HomeCardPressStyle: ButtonStyle {
    @Environment(\.accessibilityReduceMotion) private var reduced

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(!reduced && configuration.isPressed ? 0.968 : 1)
            .opacity(configuration.isPressed ? 0.87 : 1)
            .animation(SpectorMotion.touch(down: configuration.isPressed, reduceMotion: reduced),
                       value: configuration.isPressed)
    }
}
