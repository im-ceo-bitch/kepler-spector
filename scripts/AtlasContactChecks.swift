import Foundation

@main
struct AtlasContactChecks {
    static func main() throws {
        func phone(_ input: String?) -> AtlasContact.Item? {
            AtlasContact(phone: input, website: nil, hours: nil).items.first
        }
        func site(_ input: String?) -> AtlasContact.Item? {
            AtlasContact(phone: nil, website: input, hours: nil).items.first
        }

        precondition(phone(nil) == nil && site(nil) == nil)
        precondition(phone("+٩٦٦ ۱۱ ۲۸۸ ۱۲۳۴")?.destination?.absoluteString == "tel:+966112881234")
        precondition(phone("011 222-3333")?.destination?.absoluteString == "tel:0112223333")
        for invalid in ["123", "+", " *123# ", "123456789#1", "+0000000", "tel:+966112881234",
                        "+1234567,8910", "+1234567;89", "+123\u{202E}4567", "+123\n4567",
                        "+123+4567", "+1234567890123456"] {
            precondition(phone(invalid) == nil, "Unsafe phone format")
        }

        for invalid in ["", "file:///tmp", "tel:0112223333", "javascript:alert(1)", "geo:41,69",
                        "https://@example.com", "https://a@example.com", "https://a:b@example.com",
                        "https://localhost/", "https://127.0.0.1/", "https://[::1]/",
                        "https://spector.local/", "https://public.example:8443/",
                        "https://hotel.example?lat=25", "https://hotel.example/#token",
                        "https://hotel.example/%0A", "https://hotel.example/\\path",
                        "https://hotel.example/\u{2068}other", "https://hotel.example:443/",
                        "https://www.google.com/search", "https://hotel.example/start;open", "https://xn--test.example/",
                        "https://maps.app.goo.gl/abc", "http://goo.gl/maps/abc",
                        "https://www.google.com/maps/place", "https://maps.google.com/",
                        "https://maps.apple.com/", "https://yandex.uz/maps/org/place",
                        "https://www.google.com/%6Daps/example", "https://waze.com/live-map"] {
            precondition(site(invalid) == nil, "Unexpected external destination")
        }
        let insecure = site("http://hotel.example/test")
        precondition(insecure?.value == "http://hotel.example/test" && insecure?.destination == nil)
        let url = "https://hotel.example/test"
        precondition(site(url)?.label == "hotel.example" && site(url)?.destination?.absoluteString == url)
        let multiple = AtlasContact(phone: nil, website: url + "; " + url + ";https://shop.example/", hours: nil)
        precondition(multiple.items.count == 2)

        let source = "Sa-Th 09:00-21:00; Fr off"
        let ar = AtlasContact.hoursLabel(source, locale: Locale(identifier: "ar"), allDay: "24/7", closed: "مغلق")
        precondition(ar.contains("\u{2066}09:00-21:00\u{2069}") && ar.contains("مغلق") && !ar.contains("Sa"))
        let ru = AtlasContact.hoursLabel("24/7", locale: Locale(identifier: "ru"), allDay: "Круглосуточно", closed: "выходной")
        precondition(ru == "Круглосуточно")
        let original = "sunrise-sunset"
        precondition(AtlasContact.hoursLabel(original, locale: Locale(identifier: "en"), allDay: "24/7", closed: "closed") == original)
        precondition(AtlasContact(phone: nil, website: nil, hours: "\u{202E}9-5").items.isEmpty)
        let data = try Data(contentsOf: URL(fileURLWithPath: CommandLine.arguments[1]))
        let samples = try JSONDecoder().decode([String: [[String?]]].self, from: data)
        for region in samples.keys.sorted() {
            let rows = samples[region]!
            precondition(rows.count == (region == "sa-riyadh-ruh" ? 6145 : 2000))
            var phones = 0, sites = 0, copyOnly = 0, schedules = 0, filtered = 0
            for row in rows {
                let contact = AtlasContact(phone: row[0], website: row[1], hours: row[2])
                precondition(Set(contact.items.map(\.id)).count == contact.items.count)
                if let raw = row[0] {
                    let number = contact.items.first { $0.kind == .phone }
                    precondition(number?.value == raw && number?.destination?.absoluteString == "tel:" + raw)
                    phones += 1
                }
                if let raw = row[1] {
                    let websites = contact.items.filter { $0.kind == .website }
                    if websites.isEmpty {
                        let excluded = ["goo.gl/", "google-maps", "yandex.uz/maps", "www.google.com/", "xn--"]
                        precondition(excluded.contains(where: { raw.contains($0) }), "Unexpected site rejection")
                        filtered += 1
                    }
                    for web in websites {
                        precondition(raw.contains(web.value))
                        if let target = web.destination {
                            precondition(target.scheme == "https" && target.absoluteString == web.value)
                            precondition(!web.value.contains("goo.gl/") && !web.value.contains("yandex.uz/maps"))
                            sites += 1
                        } else {
                            precondition(web.value.hasPrefix("http://"))
                            copyOnly += 1
                        }
                    }
                }
                if let hours = row[2] {
                    precondition(contact.items.first { $0.kind == .hours }?.value == hours)
                    schedules += 1
                }
            }
            print(region, "PASS", rows.count, "listings,", phones, "numbers,", sites, "HTTPS,",
                  copyOnly, "HTTP copy-only,", schedules, "schedules,", filtered, "filtered links")
        }
    }
}
