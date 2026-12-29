import Foundation

/// All dimensions in points. Bounds are the visible viewport, including its
/// insets. The physical dashboard never mirrors with the language direction.
struct DriveDeck: Equatable {
    let width, height, upper, lower: CGFloat
    let inset, keyWidth, keyHeight, gaugeWidth, gap, railGap: CGFloat
    let compact: Bool

    init(width: CGFloat, height: CGFloat, top: CGFloat, bottom: CGFloat) {
        let width = max(width, 320)
        let height = max(height, 520)
        self.width = width
        self.height = height
        compact = height - top - bottom < 680 || width < 353
        upper = max(6, top + 2)
        lower = max(12, bottom + 5)
        inset = width < 353 ? 10 : 16
        gap = width < 353 ? 5 : 7
        gaugeWidth = min(104, max(72, (width * 0.226).rounded()))
        keyWidth = min(91, floor((width - 2 * inset - gaugeWidth - gap * 4) / 4))
        keyHeight = min(84, max(60, (height * 0.094).rounded()))
        railGap = compact ? 2 : 9
    }

    var pair: CGFloat { keyWidth * 2 + gap }
    var span: CGFloat { 2 * (pair + gap) + gaugeWidth }
    var bottomHeight: CGFloat { 44 + railGap + keyHeight }
    var deckY: CGFloat { height - lower - bottomHeight }
    var headerHeight: CGFloat { compact ? 44 : 48 }
    var menuHeight: CGFloat { max(0, height - upper - headerHeight - lower) }
    var titleY: CGFloat { upper + headerHeight + (compact ? 5 : 13) }
    var selectY: CGFloat { max(titleY + (compact ? 79 : 97), height * 0.267) }
    var railWidth: CGFloat { min(176, max(132, pair)) }
    var buttonSize: CGFloat { railWidth / 3 }
    var margins: CGFloat { (width - span) / 2 }
    var messageY: CGFloat { deckY - (compact ? 28 : 34) }

    /// Snap to the next VoiceOver detent. Subtracting 0.2 five times can
    /// leave a nonzero Float and therefore a pressed pedal announced as 0%.
    static func adjustedLevel(_ level: Float, increasing: Bool) -> Float {
        guard level.isFinite else { return 0 }
        let p = min(1, max(0, level)) * 5
        let next = increasing ? p.rounded(.down) + 1 : p.rounded(.up) - 1
        return min(5, max(0, next)) / 5
    }

    static func kilometres(_ metres: Int, separator: String) -> String {
        let rounded = max(0, metres) / 10 + (metres % 10 >= 5 ? 1 : 0)
        return String(rounded / 100) + separator + String(format: "%02d", rounded % 100)
    }

    static func progress(remaining: Int, total: Int) -> CGFloat {
        guard total > 0 else { return 0 }
        return min(1, max(0, 1 - CGFloat(remaining) / CGFloat(total)))
    }
}

struct DriveFramePolicy {
    static func requestedRate(maximum: Int, lowPower: Bool, hot: Bool, parked: Bool) -> Int {
        min(maximum, hot || lowPower || parked ? 30 : 60)
    }
}
