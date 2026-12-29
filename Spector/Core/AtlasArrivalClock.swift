import Foundation

/// The journey's day and time are both interpreted at the destination.
/// Language and 12/24-hour preferences come from the interface locale.
struct AtlasArrivalClock: Sendable {
    let timeZone: TimeZone
    private let zoneKey: String

    init?(regionID: String) {
        let identifier: String
        switch regionID {
        case "sa-riyadh-ruh", "sa-national":
            identifier = "Asia/Riyadh"
            zoneKey = "guide.riyadhTime"
        case "uz-tashkent":
            identifier = "Asia/Tashkent"
            zoneKey = "guide.tashkentTime"
        default: return nil
        }
        guard let zone = TimeZone(identifier: identifier) else { return nil }
        timeZone = zone
    }

    private var calendar: Calendar {
        var result = Calendar(identifier: .gregorian)
        result.timeZone = timeZone
        return result
    }

    func time(_ date: Date, locale: Locale) -> String {
        date.formatted(Date.FormatStyle(date: .omitted, time: .shortened, locale: locale,
                                        calendar: calendar, timeZone: timeZone))
    }

    func day(_ date: Date, from now: Date, locale: Locale) -> String? {
        let local = calendar
        let offset = local.dateComponents([.day], from: local.startOfDay(for: now),
                                         to: local.startOfDay(for: date)).day
        switch offset {
        case 0: return nil
        case 1: return SpectorCopy.text("guide.tomorrow", locale: locale)
        default:
            return date.formatted(Date.FormatStyle(date: .abbreviated, time: .omitted, locale: locale,
                                                    calendar: local, timeZone: timeZone))
        }
    }

    /// The city reminder matters when a device is still on a different clock.
    func label(_ date: Date, from now: Date, locale: Locale,
               deviceZone: TimeZone = .autoupdatingCurrent) -> String? {
        let sameClock = deviceZone.secondsFromGMT(for: date) == timeZone.secondsFromGMT(for: date)
        let zone = sameClock ? nil : SpectorCopy.text(zoneKey, locale: locale)
        let parts = [day(date, from: now, locale: locale), zone].compactMap { $0 }
        return parts.isEmpty ? nil : parts.joined(separator: " · ")
    }
}

