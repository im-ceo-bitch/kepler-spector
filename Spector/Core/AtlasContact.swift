import Foundation

/// Local directory metadata is untrusted text. No location, route, pin or account
/// fields are accepted by this model. A display value alone cannot launch an app.
struct AtlasContact: Equatable, Sendable {
    struct Item: Equatable, Identifiable, Sendable {
        enum Kind: String, Sendable { case hours, phone, website }
        let kind: Kind
        let value: String
        let label: String
        let destination: URL?
        var id: String { kind.rawValue + "." + value }
    }

    let items: [Item]

    init(phone: String?, website: String?, hours: String?) {
        var rows = [Item]()
        if let hours = Self.clean(hours, maxBytes: 512) {
            rows.append(Item(kind: .hours, value: hours, label: hours, destination: nil))
        }
        if let raw = Self.clean(phone, maxBytes: 64), let number = Self.number(raw),
           let dial = URL(string: "tel:" + number) {
            rows.append(Item(kind: .phone, value: number, label: number, destination: dial))
        }
        // A few listings contain a semicolon-delimited list of complete URLs.
        if let raw = Self.clean(website, maxBytes: 2048) {
            let candidates = raw.split(separator: ";", omittingEmptySubsequences: false)
                .map { String($0).trimmingCharacters(in: .whitespaces) }
            if candidates.count <= 4, candidates.allSatisfy({
                $0.lowercased().hasPrefix("https://") || $0.lowercased().hasPrefix("http://")
            }) {
                for value in candidates {
                    if let row = Self.site(value), !rows.contains(row) { rows.append(row) }
                }
            }
        }
        items = rows
    }

    private static func clean(_ source: String?, maxBytes: Int) -> String? {
        guard let source, source.utf8.count <= maxBytes,
              source.rangeOfCharacter(from: .controlCharacters.union(.newlines)) == nil else { return nil }
        let text = source.trimmingCharacters(in: .whitespaces)
        return text.isEmpty ? nil : text
    }

    private static func number(_ raw: String) -> String? {
        var result = ""
        var digits = 0
        for scalar in raw.unicodeScalars {
            switch scalar.value {
            case 43 where result.isEmpty: result.append("+")
            case 48...57: result.unicodeScalars.append(scalar); digits += 1
            case 0x0660...0x0669, 0x06F0...0x06F9: result += String(scalar.value & 15); digits += 1
            case 32, 40, 41, 45: continue
            default: return nil // No service codes, extensions, pauses or second numbers.
            }
        }
        guard (7...15).contains(digits), !result.hasPrefix("+0"),
              result.contains(where: { $0 != "+" && $0 != "0" }) else { return nil }
        return result
    }

    private static func site(_ raw: String) -> Item? {
        // These releases contain ASCII web URLs without parameters. Do not
        // forward arbitrary deep links, credentials or embedded query strings.
        guard raw.utf8.count <= 512, raw.utf8.allSatisfy({ (33...126).contains($0) }),
              !raw.contains("\\"), !raw.contains("@"),
              let parts = URLComponents(string: raw),
              let scheme = parts.scheme?.lowercased(), scheme == "https" || scheme == "http",
              parts.user == nil, parts.password == nil, parts.port == nil,
              parts.query == nil, parts.fragment == nil, let host = parts.host?.lowercased(),
              let url = parts.url, url.absoluteString == raw,
              raw.lowercased().hasPrefix(scheme + "://" + host + "/") || raw.lowercased() == scheme + "://" + host
        else { return nil }

        let labels = host.split(separator: ".", omittingEmptySubsequences: false)
        guard host.count <= 253, labels.count >= 2, let suffix = labels.last,
              suffix.count >= 2, suffix.allSatisfy({ $0.isLetter }),
              !["local", "localhost", "internal", "lan", "onion", "home", "arpa"].contains(String(suffix)),
              labels.allSatisfy({ name in
                  (1...63).contains(name.count) && name.first != "-" && name.last != "-" &&
                  !name.hasPrefix("xn--") &&
                  name.utf8.allSatisfy { (97...122).contains($0) || (48...57).contains($0) || $0 == 45 }
              }) else { return nil }

        let path = parts.path.lowercased()
        // Some source records put external map links in the website field.
        // Never present those as the venue's site or a navigation action.
        let excluded: Set<Substring> = ["maps", "map", "waze", "2gis", "openstreetmap", "mapquest", "yandex"]
        guard excluded.isDisjoint(with: labels), host != "goo.gl", !host.hasSuffix(".goo.gl"),
              host != "www.google.com", host != "google.com",
              !path.contains("google-maps"), !path.contains("://"),
              !path.split(separator: "/").contains(where: { $0 == "maps" || $0 == "map" }),
              path.rangeOfCharacter(from: .controlCharacters) == nil else { return nil }

        // Preserve the directory URL exactly. Plain HTTP is copy-only.
        return Item(kind: .website, value: raw, label: host, destination: scheme == "https" ? url : nil)
    }

    /// Translate weekday names only. Unknown formats, split shifts, overnight
    /// spans and local exceptions remain as recorded. No live status is inferred.
    static func hoursLabel(_ value: String, locale: Locale, allDay: String, closed: String) -> String {
        if ["24/7", "Круглосуточно"].contains(value) { return allDay }
        let formatter = DateFormatter()
        formatter.locale = locale
        formatter.calendar = Calendar(identifier: .gregorian)
        let symbols: [String]? = formatter.shortWeekdaySymbols
        guard let names = symbols, names.count == 7 else { return value }
        var translations = Dictionary(uniqueKeysWithValues: zip(["Su","Mo","Tu","We","Th","Fr","Sa"], names))
        translations["off"] = closed
        var output = ""
        var token = ""
        for ch in value {
            if ch.isLetter { token.append(ch); continue }
            output += translations[token] ?? token
            token = ""
            output.append(ch)
        }
        output += translations[token] ?? token
        output = output.replacingOccurrences(of: "; ", with: "\n")
        if locale.language.languageCode?.identifier == "ar" {
            // Keep the start and end of each shift in reading order in RTL.
            output = output.replacingOccurrences(of: #"[0-9]{1,2}:[0-9]{2}(-[0-9]{1,2}:[0-9]{2})?"#,
                                                 with: "\u{2066}$0\u{2069}", options: .regularExpression)
        }
        return output
    }
}
