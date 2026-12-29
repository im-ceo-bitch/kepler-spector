import Foundation
import SQLite3

/// One explicit proposal at a time. This type cannot supply a place, stop,
/// coordinate or order. A tap must run the ordinary regional search again.
private struct AtlasSpelling {
    struct Edit {
        let token: Substring
        let replacement: String
        let cost: Int

        func applying(to text: String, source: AtlasPlace? = nil) -> String {
            var value = replacement
            if let source {
                // Recover spelling/case from the card when possible, keeping
                // the user's alphabet. Never replace the rest of the query.
                let names = [source.title] + source.aliases + [source.street].compactMap { $0 }
                let words = names.lazy.flatMap { $0.split(whereSeparator: Self.separator) }
                if let match = words.first(where: { $0.lowercased() == replacement }) {
                    value = String(match)
                } else if let first = replacement.unicodeScalars.first, (0x0600...0x06FF).contains(first.value) {
                    // The index folds hamza and diacritics. Restore the actual
                    // Arabic spelling of a matched word when the card has it.
                    let folded = AtlasTerms.fold(replacement)
                    if let official = words.first(where: { $0.allSatisfy(\.isLetter) && AtlasTerms.fold(String($0)) == folded }) {
                        value = String(official)
                    }
                }
            }
            if value == replacement && token.first?.isUppercase == true {
                value = value.prefix(1).uppercased() + value.dropFirst()
            }
            return text.replacingCharacters(in: token.startIndex..<token.endIndex, with: value)
        }

        static func separator(_ letter: Character) -> Bool {
            letter.isWhitespace || ",،.".contains(letter)
        }
    }

    static let latin = "abcdefghijklmnopqrstuvwxyz"
    static let arabic = "ابتثجحخدذرزسشصضطظعغفقكلمنهويءؤئةى"
    static let cyrillic = "абвгдеёжзийклмнопрстуфхцчшщъыьэюяўғқҳ"

    /// The packed terms table is already a B-tree. Probe exact terms and
    /// complete word prefixes rather than loading or scanning its 247k rows.
    static func probes(text: String, plan: AtlasAddressQuery.Plan, individualWords: Bool = false) throws -> [String: Edit] {
        // Up to 64 input characters, three indexed forms (e.g. street
        // stem, full name and local prefix), and one edited letter in total.
        var probes = [String: Edit]()
        let tokens = text.split(whereSeparator: Edit.separator)
        for token in tokens {
            try Task.checkCancellation()
            // Protect house numbers, units, compound identifiers, and initials.
            guard (4...40).contains(token.count), token.allSatisfy(\.isLetter) else { continue }
            let word = token.lowercased()
            guard let scalar = word.unicodeScalars.first else { continue }
            let letters: String
            switch scalar.value {
            case 0x61...0x7A: letters = latin
            case 0x600...0x6FF: letters = arabic
            case 0x400...0x52F: letters = cyrillic
            default: continue
            }
            let folded = AtlasTerms.fold(word)
            guard folded.count >= 3 else { continue }
            var templates = [(prefix: String, suffix: String)]()
            for key in plan.terms {
                var base = key
                // An alias road often has no terms ending in the number.
                // Resolve the house with the unmodified number in lookup().
                if let house = plan.house {
                    let suffix = " " + AtlasTerms.fold(house)
                    if base.hasSuffix(suffix) { base.removeLast(suffix.count) }
                }
                let parts = base.split(separator: " ")
                guard let index = parts.firstIndex(of: Substring(folded)) else { continue }
                let prefix = parts.prefix(index).joined(separator: " ")
                let suffix = parts.dropFirst(index + 1).joined(separator: " ")
                let before = prefix.isEmpty ? "" : prefix + " "
                let after = suffix.isEmpty ? "" : " " + suffix
                if !templates.contains(where: { $0.prefix == before && $0.suffix == after }) {
                    templates.append((before, after))
                }
                if templates.count == 3 { break }
            }
            if individualWords { templates = [("", "")] }
            if templates.isEmpty { continue }
            // Fold each letter once, including multi-letter Cyrillic sounds.
            let chars = Array(word)
            let keys = chars.map { AtlasTerms.fold(String($0)) }
            let alphabet = letters.map { (String($0), AtlasTerms.fold(String($0))) }
            for i in 0...chars.count {
                try Task.checkCancellation()
                let left = String(chars.prefix(i)), right = String(chars.dropFirst(i))
                let a = keys.prefix(i).joined(), b = keys.dropFirst(i).joined()
                let end = String(chars.dropFirst(i + 1)), tail = keys.dropFirst(i + 1).joined()
                func emit(_ name: String, _ corrected: String, _ cost: Int) {
                    guard corrected != folded, corrected.count >= 3 else { return }
                    for (prefix, suffix) in templates {
                        let key = prefix + corrected + suffix
                        if let old = probes[key], old.cost <= cost { continue }
                        probes[key] = Edit(token: token, replacement: name, cost: cost)
                    }
                }
                if i < chars.count {
                    emit(left + end, a + tail, 1)
                    if i + 1 < chars.count {
                        let pair = String(chars[i + 1]) + String(chars[i])
                        let key = keys[i + 1] + keys[i]
                        emit(left + pair + String(chars.dropFirst(i + 2)), a + key + keys.dropFirst(i + 2).joined(), 0)
                    }
                }
                for (letter, key) in alphabet where !key.isEmpty {
                    if i < chars.count { emit(left + letter + end, a + key + tail, 2) }
                    emit(left + letter + right, a + key + b, 2)
                }
            }
        }
        return probes
    }
}

extension AtlasIndex {
    /// The caller supplies only places inside its active category and radius.
    /// Preserve distance order for ties. Compare one name or alias at a time so
    /// two unrelated labels cannot combine into a synthetic place name.
    nonisolated static func suggestions(_ text: String, in places: [AtlasPlace]) throws -> [String] {
        try Task.checkCancellation()
        guard !places.isEmpty, text.utf8.count <= 256, text.count <= 64 else { return [] }
        let query = AtlasAddressQuery(text: text)
        let plan = query.plan(for: "")
        guard !plan.invalid, !query.resemblesSaudiCode, plan.literal.count >= 4 else { return [] }
        let terms = plan.literal.split(separator: " ")
        let edits = try AtlasSpelling.probes(text: text, plan: plan, individualWords: true)
        guard !edits.isEmpty else { return [] }
        var seen = Set<String>()
        var choices = [(label: String, cost: Int, rank: Int)]()
        for (rank, place) in places.prefix(240).enumerated() {
            try Task.checkCancellation()
            for name in [place.title] + place.aliases.prefix(16) {
                let words = AtlasTerms.fold(name).split(separator: " ")
                let unmatched = terms.filter { term in
                    !words.contains { term.first?.isNumber == true ? term == $0 : $0.hasPrefix(term) }
                }
                if unmatched.isEmpty { return [] }
                guard unmatched.count == 1 else { continue }
                for word in words {
                    guard let edit = edits[String(word)], AtlasTerms.fold(String(edit.token)) == unmatched[0] else { continue }
                    let label = edit.applying(to: text, source: place)
                    let corrected = AtlasAddressQuery(text: label)
                    guard !corrected.resemblesSaudiCode, seen.insert(AtlasTerms.fold(label)).inserted else { continue }
                    choices.append((label, edit.cost, rank))
                }
            }
        }
        return choices.sorted {
            if $0.cost != $1.cost { return $0.cost < $1.cost }
            if $0.rank != $1.rank { return $0.rank < $1.rank }
            return $0.label < $1.label
        }.prefix(3).map(\.label)
    }

    func suggestions(_ query: AtlasAddressQuery, near origin: GeoPoint) throws -> [String] {
        try Task.checkCancellation()
        guard query.lockedStreet == nil, query.text.utf8.count <= 256, query.text.count <= 64,
              query.number.utf8.count <= 48, query.number.isEmpty || query.scope == .houses,
              origin.isValid, (1...240).contains(query.limit),
              !region.overview || query.scope == .all || query.scope == .cities else { return [] }
        let plan = query.plan(for: region.id)
        guard !plan.invalid, plan.literal.count >= 4 else { return [] }
        return try withDatabase { db in
            // A literal indexed spelling takes precedence, including aliases.
            let exact = try rows(db, """
                SELECT 1 WHERE EXISTS(SELECT 1 FROM terms WHERE term=?1)
                    OR EXISTS(SELECT 1 FROM terms WHERE term>=?1||' ' AND term<?1||'!')
                """, [plan.literal]) { _ in true }
            guard exact.isEmpty else { return [] }
            let probes = try AtlasSpelling.probes(text: query.text, plan: plan)
            let all = Array(probes.keys)
            var matches = [(key: String, edit: AtlasSpelling.Edit)]()
            for i in stride(from: 0, to: all.count, by: 128) {
                try Task.checkCancellation()
                let batch = Array(all[i...].prefix(128))
                let slots = Array(repeating: "(?)", count: batch.count).joined(separator: ",")
                let sql = """
                    WITH candidates(word) AS (VALUES \(slots))
                    SELECT word FROM candidates
                    WHERE EXISTS(SELECT 1 FROM terms WHERE term=word)
                       OR EXISTS(SELECT 1 FROM terms WHERE term>=word||' ' AND term<word||'!')
                    """
                for key in try rows(db, sql, batch, { try text($0, 0) }) {
                    if let edit = probes[key] { matches.append((key, edit)) }
                }
            }
            matches.sort { $0.edit.cost != $1.edit.cost ? $0.edit.cost < $1.edit.cost : $0.key < $1.key }
            var seen = Set<String>()
            var options = [(text: String, cost: Int, distance: Int)]()
            for (_, edit) in matches.prefix(24) {
                try Task.checkCancellation()
                var input = query
                input.text = edit.applying(to: query.text)
                let check = input.plan(for: region.id)
                guard !check.invalid, check.house == plan.house, check.literal != plan.literal,
                      seen.insert(check.literal).inserted else { continue }
                input.limit = min(query.limit, 8)
                var found = try lookup(input, near: origin, in: db)
                if found.isEmpty, input.scope == .streets, !region.overview {
                    // Match AtlasDirectory's address-only street groups.
                    input.scope = .houses
                    found = try lookup(input, near: origin, in: db)
                }
                let named = found.first { item in
                    ([item.title] + item.aliases).contains { AtlasTerms.fold($0) == check.literal }
                }
                guard let place = named ?? found.first else { continue }
                let label = edit.applying(to: query.text, source: place)
                guard AtlasTerms.fold(label) == check.literal else { continue }
                let cost = edit.cost + (named == nil ? 3 : 0)
                options.append((label, cost, place.metres(from: query.area?.point ?? origin)))
            }
            let ranked = options.sorted {
                if $0.cost != $1.cost { return $0.cost < $1.cost }
                if $0.distance != $1.distance { return $0.distance < $1.distance }
                return $0.text < $1.text
            }
            try Task.checkCancellation()
            return ranked.prefix(3).map(\.text)
        }
    }
}

extension AtlasDirectory {
    func suggestions(_ query: AtlasAddressQuery, near origin: GeoPoint) async throws -> [String] {
        let local = try await index.suggestions(query, near: origin)
        guard allowRegionChange || includeSaudiTowns, region.id == "sa-riyadh-ruh", query.area == nil,
              query.scope == .all || query.scope == .cities, local.count < 3,
              let country = catalog.regions.first(where: { $0.overview }) else { return local }
        try Task.checkCancellation()
        let national = try AtlasIndex(catalog: catalog, region: country)
        let more = try await national.suggestions(query, near: origin)
        var seen = Set<String>()
        return Array((local + more).filter { seen.insert(AtlasTerms.fold($0)).inserted }.prefix(3))
    }
}
