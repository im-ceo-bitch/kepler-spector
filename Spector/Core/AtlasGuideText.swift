import Foundation

/// Text displayed and spoken from the same decision, independently of the
/// language used by the map labels. No address is sent to a voice service.
struct AtlasGuideText {
    let locale: Locale
    var code: String { locale.language.languageCode?.identifier ?? "en" }
    var voice: String { ["ar": "ar-SA", "ru": "ru-RU"][code] ?? "en-US" }
    func copy(_ key: String) -> String { SpectorCopy.text(key, locale: locale) }

    func action(_ step: AtlasManeuvers.Step) -> String {
        if step.isUTurn { return copy("guide.turn.uturn") }
        if step.isExit {
            switch step.kind {
            case .left, .slight_left, .sharp_left: return copy("guide.turn.exitLeft")
            case .right, .slight_right, .sharp_right: return copy("guide.turn.exitRight")
            default: return copy("guide.turn.exit")
            }
        }
        return copy("guide.turn." + step.kind.rawValue)
    }

    func instruction(_ step: AtlasManeuvers.Step, in metres: Double?) -> String {
        let turn = action(step)
        guard let metres, metres.isFinite, metres >= 10 else { return turn }
        let interval: Double = metres < 100 ? 10 : (metres < 1_000 ? 50 : 100)
        let value = Int((min(metres, 2_000_000) / interval).rounded() * interval)
        let unit: String
        if value < 1_000 {
            unit = value.formatted(.number.locale(locale)) + " " + copy("guide.metres")
        } else if value == 1_000 {
            unit = copy("guide.kilometre")
        } else {
            let km = value / 1_000
            let key: String
            if value % 1_000 != 0 {
                key = "guide.kmFraction"
            } else if code == "ru" {
                switch km % 100 {
                case 11...14: key = "guide.kmMany"
                default:
                    key = km % 10 == 1 ? "guide.kmOne" : ((2...4).contains(km % 10) ? "guide.kmFew" : "guide.kmMany")
                }
            } else if code == "ar" && km == 2 {
                key = "guide.kmPair"
            } else {
                key = code == "ar" && !(3...10).contains(km % 100) ? "guide.kmOne" : "guide.kmMany"
            }
            let number = (Double(value) / 1_000).formatted(.number.precision(.fractionLength(0...1)).locale(locale))
            unit = key == "guide.kmPair" ? copy(key) : number + " " + copy(key)
        }
        return copy("guide.in").replacingOccurrences(of: "{distance}", with: unit)
            .replacingOccurrences(of: "{action}", with: turn)
    }

    func spoken(_ event: AtlasDriveSession.Speech) -> String {
        switch event {
        case .arrived: return copy("guide.state.arrived")
        case .rerouted: return copy("guide.updated")
        case .instruction(let cue):
            var words = instruction(cue.step, in: cue.phase == .prepare ? cue.distance : nil)
            if let follow = cue.then {
                words += ". " + copy("guide.then").replacingOccurrences(of: "{action}", with: action(follow))
            }
            return words
        }
    }
}
