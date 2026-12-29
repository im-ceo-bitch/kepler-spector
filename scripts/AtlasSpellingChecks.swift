import Foundation

@main
struct AtlasSpellingChecks {
    enum Failure: Error { case problem(String) }
    static func check(_ good: Bool, _ reason: String) throws {
        if !good { throw Failure.problem(reason) }
    }

    static func main() async throws {
        for path in CommandLine.arguments.dropFirst() {
            try await run(path)
        }
    }

    static func run(_ path: String) async throws {
        let catalog = try AtlasCatalog(root: URL(fileURLWithPath: path, isDirectory: true))
        func directory(_ key: String, _ cross: Bool = true) throws -> AtlasDirectory {
            let region = catalog.regions.first { $0.id == key }!
            return AtlasDirectory(catalog: catalog, region: region, index: try AtlasIndex(catalog: catalog, region: region),
                                  allowRegionChange: cross)
        }
        let sa = try directory("sa-riyadh-ruh"), uz = try directory("uz-tashkent"), ksa = try directory("sa-national")
        let restricted = try directory(sa.region.id, false)
        let started = Date()
        var count = 0
        func expect(_ dir: AtlasDirectory, _ text: String, _ expected: String?, _ id: String? = nil,
                    scope: AtlasScope = .all, number: String = "", streetName: String? = nil, area: AtlasPlace? = nil) async throws {
            var query = AtlasAddressQuery(text: text, scope: scope, number: number, area: area, streetName: streetName)
            let found = try await dir.suggestions(query, near: dir.region.anchor)
            count += 1
            try check(found.count <= 3 && Set(found.map(AtlasTerms.fold)).count == found.count, "bounded distinct proposals")
            guard let expected else {
                try check(found.isEmpty, "unexpected suggestion for \(text) \(found)")
                return
            }
            try check(found.contains(expected), "expected \(expected) for \(text), got \(found)")
            for label in found {
                query.text = label
                let rows = try await dir.results(query, near: dir.region.anchor)
                try check(!rows.isEmpty, "proposal cannot be resolved: \(label)")
                try check(!rows.contains { !dir.allowRegionChange && $0.regionID != dir.region.id }, "region lock")
                if let id, label == expected {
                    try check(rows.contains { $0.place.id == id }, "wrong object after accepting \(label)")
                }
            }
        }
        try await expect(sa, "Pampa Gril", "Pampa Grill", "0073a194-5697-45c9-a8b5-48ca7ce2bfd7")
        for typo in ["Hilotn", "Ihlton", "Hiltton", "Hiltan", "Hilon"] {
            try await expect(sa, typo, "Hilton")
        }
        try await expect(sa, "الرايض", "الرياض", "node:315358390")
        try await expect(sa, "اليرمووك", "اليرموك", "node:3856672158", scope: .areas)
        try await expect(sa, "RUH Termianl 1", "RUH Terminal 1", "way:80575197")
        try await expect(sa, "Termianl ١", "Terminal ١", "way:80575197")
        try await expect(sa, "Termianl 99", nil)
        try await expect(sa, "King Khalid Internatoinal Airport", "King Khalid International Airport", "way:471667957")
        try await expect(sa, "7054 Amr Bin Umaia Azzmari Road", "7054 Amr Bin Umaia Azzamri Road", "way:330086856")
        try await expect(sa, "Amr Bin Umaia Azzmari", "Amr Bin Umaia Azzamri", "way:330086856", scope: .houses, number: "٧٠٥٤")
        try await expect(sa, "Amr Bin Umaaia", "Amr Bin Umaia", scope: .streets)
        try await expect(sa, "Jeddha", "Jeddah", "n1933393717", scope: .cities)
        try await expect(ksa, "Jeddha", "Jeddah", "n1933393717")
        try await expect(restricted, "Jeddha", nil, scope: .cities)
        try await expect(restricted, "Hilotn", "Hilton")
        for value in ["Jeddah", "Riyadh", "Pampa Grill", "ABC", "1234", "ABCD1234", "ABCD ١٢٣٤", "ABCD-1234",
                      "B' OR 1=1 --", "+++", "", String(repeating: "Hilton", count: 60)] {
            try await expect(sa, value, nil)
        }
        try await expect(sa, "ABCD", nil, scope: .houses, number: "1234")
        let home = "relation:13068899"
        for (input, corrected) in [("Fidoiyalr 29","Fidoiylar 29"), ("29 Fidoiyalr","29 Fidoiylar"),
                                   ("Fidoiyalr ٢٩","Fidoiylar ٢٩"), ("Фидойлра 29","Фидойлар 29")] {
            try await expect(uz, input, corrected, home)
        }
        try await expect(uz, "Fidoiyalr", "Fidoiylar", home, scope: .houses, number: "29")
        try await expect(uz, "Fidoiyalr", nil, scope: .houses, number: "29", streetName: "Fidoiylar ko'chasi")
        try await expect(uz, "Fidoiyalr", nil, scope: .houses, number: "29/")
        try await expect(uz, "Ташкнет", "Ташкент", "node:27524773", scope: .cities)
        try await expect(uz, "Зарафашн 24", "Зарафшан 24", "way:44865278")
        try await expect(uz, "Чиланзраский район", "Чиланзарский район", "node:309372675", scope: .areas)
        try await expect(uz, "Qushbgei 5a/1", "Qushbegi 5a/1", "node:11052615606")
        for value in ["Qushbgei 5a-1", "Fidoiyalr 99000", "Fidoiyalr 29/", "Fidoiyalr 29//1", "Fidoiylar 29", "Tashkent"] {
            try await expect(uz, value, nil)
        }
        let district = try await sa.index.lookup(AtlasAddressQuery(text: "اليرموك", scope: .areas), near: sa.region.anchor)
        guard let district = district.first else { throw Failure.problem("missing district") }
        try await expect(uz, "Fidoiyalr 29", nil, area: district)

        // Only supplied names can contribute to a nearby correction.
        let cafe = try await sa.index.search("Paws Cafe")
        let million = try await sa.index.search("Half Million")
        let arabic = try await sa.index.search("ستاربوكس")
        let terminal = try await sa.index.search("Terminal 1")
        let nearby = cafe + million + arabic + terminal
        try check(try AtlasIndex.suggestions("Cafe Pawz", in: nearby) == ["Cafe Paws"], "unordered name tokens")
        try check(try AtlasIndex.suggestions("Half Mllion", in: nearby) == ["Half Million"], "bounded nearby")
        try check(try AtlasIndex.suggestions("ستاربوككس", in: nearby).contains("ستاربوكس"), "Arabic name")
        try check(try AtlasIndex.suggestions("الصالة ١", in: terminal).isEmpty, "already valid alias")
        try check(try AtlasIndex.suggestions("Termianl ١", in: terminal) == ["Terminal ١"], "preserve number")
        for value in ["Termianl 2", "Hilotn", "Half Pawz", "Paws Cafe", "ABCD1234", "H"] {
            try check(try AtlasIndex.suggestions(value, in: nearby).isEmpty, "foreign candidate \(value)")
        }
        let cancelled = Task {
            withUnsafeCurrentTask { $0?.cancel() }
            return try await uz.suggestions(AtlasAddressQuery(text: "Fidoiyalr 29"), near: uz.region.anchor)
        }
        do { _ = try await cancelled.value; throw Failure.problem("cancelled lookup returned a proposal") }
        catch is CancellationError {}
        print("PASS spelling", path, count, "directory cases and nearby, cancellation", Date().timeIntervalSince(started), "s")
    }
}
