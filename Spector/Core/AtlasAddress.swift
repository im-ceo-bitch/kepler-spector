import Foundation

/// The overview is searchable from Riyadh. Results never cross releases by
/// coordinates alone. In particular a label from the overview is not a taxi stop.
enum AtlasScope: String, CaseIterable, Sendable {
    case all, cities, areas, streets, houses
}

struct AtlasAddressQuery: Equatable, Sendable {
    var text = ""
    var scope = AtlasScope.all
    var number = ""
    var area: AtlasPlace?
    var street: AtlasPlace?
    var streetName: String?
    var lockedStreet: String? { street?.title ?? streetName }
    var limit = 24
    var language = "en"

    var ready: Bool {
        let count = AtlasTerms.fold(text).count
        if scope == .houses && (!number.isEmpty || lockedStreet != nil) { return true }
        if scope == .all { return count >= 2 }
        return count == 0 || count >= 2 || (scope == .houses && text.first?.isNumber == true)
    }

    // Point labels identify places, not administrative polygons.
    static let radius = 3000.0
    static let riyadh = "node:315358390"
    static let tashkent = "node:27524773"
    static let diriyah = "node:1236703790"
    static let nationalRiyadh = "n315358390"

    static func cityNames(_ region: String) -> [String] {
        region == "uz-tashkent" ? ["tashkent", "toshkent", "طشقند"] :
            ["riyadh", "الرياض", "er riyad", "er riyadh", "riyad"]
    }

    /// User vocabulary only. Each value is still resolved against a bundled term.
    private static let alternative = [
        "er riyad": "riyadh", "riyad": "riyadh", "er riyadh": "riyadh",
        "djedda": "jeddah", "jedda": "jeddah", "djidda": "jeddah", "jidda": "jeddah",
        "mekka": "mecca", "makkah": "mecca", "madinah": "medina",
        "diriyah": "ad diriyah", "diriyah city": "ad diriyah", "diriya": "ad diriyah",
        "ed diriya": "ad diriyah", "ed-diriya": "ad diriyah",
        "al olaya": "العليا", "olaya": "العليا",
        "ruh": "king khalid international airport"
    ]

    static func streetStem(_ name: String) -> String {
        var words = AtlasTerms.fold(name).split(separator: " ").map(String.init)
        let forms: Set<String> = ["ul", "ulitsa", "street", "st", "road", "rd", "kochasi", "kocha", "شارع", "طريق"]
        if words.count > 1, let first = words.first, forms.contains(first) { words.removeFirst() }
        if words.count > 1, let last = words.last, forms.contains(last) { words.removeLast() }
        return words.joined(separator: " ")
    }

    // Unlike dropping all punctuation, this keeps 12/1, 12-1, 12 and 121 distinct.
    // A pasted unit or a malformed number must never silently broaden the filter.
    static func houseKey(_ input: String) -> String? {
        let raw = input.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !raw.isEmpty, raw.count <= 24, raw.first?.isNumber == true else { return nil }
        var key = ""
        var part = ""
        for c in raw {
            if c.isLetter || c.isNumber { part.append(c); continue }
            guard c == "/" || c == "-" || c == " ", !part.isEmpty else { return nil }
            let value = AtlasTerms.fold(part)
            guard !value.isEmpty else { return nil }
            key += value + String(c)
            part = ""
        }
        let last = AtlasTerms.fold(part)
        guard !last.isEmpty else { return nil }
        return key + last
    }

    struct Plan {
        let literal: String
        let terms: [String]
        let house: String?
        let invalid: Bool
        let exactStreet: Bool
    }

    /// Reserved Saudi short address syntax. These require official resolution.
    var resemblesSaudiCode: Bool {
        let candidate = AtlasTerms.fold(text + (number.isEmpty ? "" : " " + number))
        return candidate.range(of: #"^[a-z]{4} ?[0-9]{4}$"#, options: .regularExpression) != nil
    }

    func plan(for region: String) -> Plan {
        let literal = AtlasTerms.fold(text)
        // Folding punctuation must not turn a truncated "29/" into the separate house "29".
        let brokenNumber = (scope == .all || scope == .houses) &&
            text.range(of: #"[0-9٠-٩۰-۹][/-](?:$|[\s,،/-])"#, options: .regularExpression) != nil
        if !ready || text.count > 180 || (region.hasPrefix("sa-") && resemblesSaudiCode) || brokenNumber || (scope == .houses && !number.isEmpty && Self.houseKey(number) == nil) {
            return Plan(literal: literal, terms: [], house: nil, invalid: true, exactStreet: false)
        }
        var phrase = literal
        if region != "sa-national" && scope != .cities {
            for city in Self.cityNames(region) {
                if phrase.hasPrefix(city + " ") { phrase.removeFirst(city.count + 1); break }
                if phrase.hasSuffix(" " + city) { phrase.removeLast(city.count + 1); break }
            }
        }
        if region == "sa-riyadh-ruh" && phrase.hasPrefix("ruh ") { phrase.removeFirst(4) }
        var terms: [String] = []
        func add(_ term: String) {
            if !term.isEmpty, !terms.contains(term) { terms.append(term) }
        }
        if scope != .houses {
            add(literal)
            add(phrase)
            if let replacement = Self.alternative[phrase], region != "uz-tashkent" { add(replacement) }
            if phrase.hasPrefix("حي ") { add(String(phrase.dropFirst(3))) }
            if region == "sa-riyadh-ruh", scope == .areas || scope == .all {
                if let first = phrase.unicodeScalars.first, (0x0600...0x06FF).contains(first.value) { add("حي " + phrase) }
                else if !phrase.hasPrefix("al ") && phrase.count >= 3 { add("al " + phrase) }
            }
            if phrase.hasPrefix("rayon ") { add(String(phrase.dropFirst(6))) }
            if phrase.hasSuffix(" district") { add(String(phrase.dropLast(9))) }
            if phrase.hasSuffix(" rayon") { add(String(phrase.dropLast(6))) }
        }
        var house = scope == .houses ? Self.houseKey(number) : nil
        // A mapped street may itself include the city name. Keep both forms.
        if house != nil && street == nil { add(literal) }
        if scope == .houses || scope == .all || scope == .streets {
            var words = phrase.split(separator: " ").map(String.init)
            if scope != .streets && street == nil && house == nil {
                // Old search terms flatten “5a/1” to “5a 1”. Preserve the
                // separator for comparison against the original house record.
                let tail = text.split(whereSeparator: { $0.isWhitespace }).last.map(String.init) ?? ""
                if let key = Self.houseKey(tail), key != AtlasTerms.fold(tail),
                   phrase.hasSuffix(" " + AtlasTerms.fold(tail)) {
                    house = key
                    words.removeLast(AtlasTerms.fold(tail).split(separator: " ").count)
                } else if words.count > 1, let last = words.last, last.count == 1, last.first?.isLetter == true,
                          let key = Self.houseKey(words[words.count - 2] + " " + last) {
                    house = key
                    words.removeLast(2)
                } else if let last = words.last, let key = Self.houseKey(last) {
                    house = key
                    words.removeLast()
                    if let marker = words.last, ["dom", "d", "house", "no", "منزل", "رقم"].contains(marker) { words.removeLast() }
                } else if let first = words.first, let key = Self.houseKey(first) {
                    house = key
                    words.removeFirst()
                }
            }
            let full = words.joined(separator: " ")
            let stem = Self.streetStem(full)
            if let streetName {
                add(AtlasTerms.fold(streetName))
                add(Self.streetStem(streetName))
            } else if let street {
                for name in [street.title] + street.aliases { add(AtlasTerms.fold(name)); add(Self.streetStem(name)) }
            } else {
                for name in [full, stem] where !name.isEmpty {
                    if scope == .all, let house { add(name + " " + AtlasTerms.fold(house)) }
                    else { add(name) }
                }
            }
        }
        // Only truly empty fields can browse a category. Malformed text cannot
        // turn into a request for every record on the device.
        let invalid = (!text.isEmpty && literal.isEmpty) || (terms.isEmpty && !literal.isEmpty && house == nil)
        return Plan(literal: literal, terms: terms, house: house, invalid: invalid, exactStreet: lockedStreet != nil)
    }
}

extension AtlasPlace {
    var isCity: Bool {
        ["city", "town"].contains(kind) || id == AtlasAddressQuery.riyadh ||
            id == AtlasAddressQuery.diriyah || id == AtlasAddressQuery.tashkent
    }
    var isArea: Bool { kind == "settlement" && !isCity }
    var hasStreetNumber: Bool { street?.isEmpty == false && number?.isEmpty == false }
    var categoryKey: String {
        if isCity { return "atlas.city" }
        if isArea { return "addressBook.area" }
        switch kind {
        case "hotel", "restaurant", "hospital", "airport", "cafe", "shopping", "building", "address",
             "taxi_stand", "road", "pin", "estimate", "village", "hamlet":
            return "atlas." + kind
        case "automotive_service", "bank_or_credit_union", "casual_eatery",
             "coffee_shop", "convenience_store", "dental_clinic",
             "electronics_store", "fashion_and_apparel_store", "fast_food_restaurant",
             "fire_station", "gas_station", "gym",
             "hardware_home_and_garden_store", "library", "museum",
             "muslim_place_of_worship", "outpatient_care_facility", "park",
             "personal_or_beauty_service", "pharmacy_and_drug_store", "place_of_learning",
             "police_station", "shipping_or_delivery_service", "shopping_mall",
             "transport", "worship":
            return "card.kind." + kind
        default: return "atlas.place"
        }
    }

    /// The native pack stores untagged aliases. Prefer an existing name in the
    /// requested script and retain the original when there is no such alias.
    func localized(_ code: String) -> AtlasPlace {
        guard kind != "address", !aliases.isEmpty else { return self }
        func matches(_ value: String) -> Bool {
            let letters = value.unicodeScalars.filter { CharacterSet.letters.contains($0) }
            guard let first = letters.first else { return false }
            switch code {
            case "ar": return (0x0600...0x06FF).contains(first.value)
            case "ru", "uz-Cyrl": return (0x0400...0x052F).contains(first.value)
            default: return (0x0041...0x024F).contains(first.value)
            }
        }
        guard !matches(title), let name = aliases.first(where: matches) else { return self }
        var result = self
        result.aliases = [title] + aliases.filter { $0 != name }
        result.title = name
        return result
    }

    func metres(from origin: GeoPoint) -> Int {
        let lat = (point.latitude - origin.latitude) * .pi / 180
        let lon = (point.longitude - origin.longitude) * .pi / 180
        let a = pow(sin(lat / 2), 2) + cos(point.latitude * .pi / 180) * cos(origin.latitude * .pi / 180) * pow(sin(lon / 2), 2)
        return Int((12_742_000 * asin(sqrt(min(1, max(0, a))))).rounded())
    }
}

struct AtlasAddressResult: Sendable, Identifiable {
    let regionID: String
    let place: AtlasPlace
    var id: String { regionID + "/" + place.id }
}

/// Keep navigation between map releases explicit. A passenger picker or a
/// partially built route can restrict this directory to the current release.
struct AtlasDirectory: Sendable {
    let catalog: AtlasCatalog
    let region: AtlasCatalog.Region
    let index: AtlasIndex
    let allowRegionChange: Bool
    // A personal Saudi journey can look up towns without giving favorites
    // or a passenger picker permission to change countries.
    var includeSaudiTowns = false

    func results(_ query: AtlasAddressQuery, near origin: GeoPoint) async throws -> [AtlasAddressResult] {
        guard query.ready else { return [] }
        let local = try await index.lookup(query, near: origin)
        var results = local.map { AtlasAddressResult(regionID: region.id, place: $0) }
        // A street can exist only in address fields. Offer its mapped
        // buildings, never an invented road position or an implicit stop.
        if query.scope == .streets && !region.overview && query.text.count >= 2 {
            var known = Set(local.flatMap { [$0.title] + $0.aliases }.map(AtlasAddressQuery.streetStem))
            let byAddress = AtlasAddressQuery(text: query.text, scope: .houses, area: query.area,
                                              limit: query.limit, language: query.language)
            let hits = try await index.lookup(byAddress, near: origin)
            for house in hits {
                guard let name = house.street, known.insert(AtlasAddressQuery.streetStem(name)).inserted else { continue }
                results.append(AtlasAddressResult(regionID: region.id, place: house))
            }
            return Array(results.prefix(query.limit))
        }
        guard allowRegionChange || includeSaudiTowns, region.id.hasPrefix("sa-"), query.area == nil,
              query.scope == .all || query.scope == .cities else { return results }

        // A fresh search for the capital opens the detailed map. A country route remains in view.
        let sa = "sa-riyadh-ruh"
        let overview = "sa-national"
        if region.overview {
            guard allowRegionChange, let row = results.firstIndex(where: { $0.place.id == AtlasAddressQuery.nationalRiyadh }),
                  let city = catalog.regions.first(where: { $0.id == sa }) else { return results }
            let detail = try AtlasIndex(catalog: catalog, region: city)
            let home = try await detail.lookup(AtlasAddressQuery(scope: .cities, language: query.language), near: city.anchor)
            if let capital = home.first(where: { $0.id == AtlasAddressQuery.riyadh && $0.point.represents(results[row].place.point) }) {
                results[row] = AtlasAddressResult(regionID: sa, place: capital)
            }
            return results
        }
        guard let country = catalog.regions.first(where: { $0.id == overview }),
              query.scope == .cities || query.text.count >= 2 else {
            return results
        }
        try Task.checkCancellation()
        let other = try AtlasIndex(catalog: catalog, region: country)
        let towns = try await other.lookup(query, near: origin)
        let seen = Set(local.compactMap { place -> String? in
            guard place.kind == "settlement", place.id.hasPrefix("node:") else { return nil }
            return "n" + place.id.dropFirst(5)
        })
        let external = towns.filter { $0.id != AtlasAddressQuery.nationalRiyadh && !seen.contains($0.id) }
            .map { AtlasAddressResult(regionID: overview, place: $0) }
        let names = Set(query.plan(for: overview).terms)
        func exact(_ place: AtlasPlace) -> Bool {
            ([place.title] + place.aliases).contains { names.contains(AtlasTerms.fold($0)) }
        }
        // Diriyah town and a distant village have identical Arabic and
        // Latin names. Keep the town and the village as separate choices.
        if let closest = results.firstIndex(where: { $0.place.isCity && exact($0.place) }) {
            let match = results.remove(at: closest)
            results.insert(match, at: 0)
            results.insert(contentsOf: external.filter { exact($0.place) }, at: 1)
            if query.scope == .cities { results.append(contentsOf: external.filter { !exact($0.place) }) }
        } else if query.scope == .cities || external.first.map({ exact($0.place) }) == true {
            if results.isEmpty { return external }
            results.insert(contentsOf: external, at: query.scope == .cities ? results.count : 0)
        } else if results.isEmpty { results = external }
        return Array(results.prefix(query.limit))
    }
}
