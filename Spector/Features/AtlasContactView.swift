import SwiftUI
import UIKit
import SafariServices
import UniformTypeIdentifiers

@MainActor
struct AtlasContactView: View {
    private struct Site: Identifiable {
        let url: URL
        var id: URL { url }
    }

    private let contact: AtlasContact
    private let navigator: Bool
    @Environment(\.dynamicTypeSize) private var typeSize
    @Environment(\.locale) private var locale
    @Environment(\.openURL) private var openURL
    @State private var pending: AtlasContact.Item?
    @State private var site: Site?
    private struct Receipt {
        let item: String
        let id = UUID()
    }
    @State private var copied: Receipt?
    @State private var callFailed = false

    init(phone: String?, website: String?, hours: String?, navigator: Bool = false) {
        contact = AtlasContact(phone: phone, website: website, hours: hours)
        self.navigator = navigator
    }

    private func copy(_ key: String) -> String { SpectorCopy.text(key, locale: locale) }

    @ViewBuilder var body: some View {
        if !contact.items.isEmpty {
            contents
            .confirmationDialog(copy(pending?.kind == .phone ? "atlas.contact.dialPrompt" : "atlas.contact.sitePrompt"),
                isPresented: Binding(get: { pending != nil }, set: { if !$0 { pending = nil } }),
                titleVisibility: .visible, presenting: pending) { item in
                    Button(copy(item.kind == .phone ? "atlas.contact.call" : "atlas.contact.open")) {
                        confirm(item)
                    }
                    Button(copy("atlas.contact.cancel"), role: .cancel) {}
                } message: { item in
                    Text(verbatim: "\u{2066}" + item.value + "\u{2069}")
                }
            .sheet(item: $site) { item in
                ContactBrowser(url: item.url).ignoresSafeArea()
            }
            .alert(copy("atlas.contact.callFailed"), isPresented: $callFailed) {
                Button(copy("common.ok"), role: .cancel) {}
            }
            .onChange(of: contact) { _, _ in
                pending = nil
                copied = nil
                site = nil
                callFailed = false
            }
            .task(id: copied?.id) {
                guard let request = copied?.id else { return }
                do { try await Task.sleep(for: .seconds(2)) } catch { return }
                guard !Task.isCancelled, request == copied?.id else { return }
                copied = nil
            }
        }
    }

    @ViewBuilder private var contents: some View {
        if navigator {
            VStack(alignment: .leading, spacing: 10) {
                quickActions
                rows.buttonStyle(SpectorPressStyle())
            }
        } else {
            rows.buttonStyle(.plain)
                .padding(.horizontal, 12)
                .background(.quaternary, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
        }
    }

    private var rows: some View {
        // AtlasContact orders the listed hours before the validated numbers and sites.
        VStack(alignment: .leading, spacing: 0) {
            ForEach(AtlasIndexedRows(contact.items)) { ranked in
                if ranked.offset > 0 {
                    Divider().padding(.leading, navigator && !typeSize.isAccessibilitySize ? 32 : 0)
                }
                row(ranked.item, offset: ranked.offset)
            }
        }
    }

    @ViewBuilder private var quickActions: some View {
        // Display-only values (including HTTP) are never action candidates.
        let phones = contact.items.filter { $0.kind == .phone && $0.destination != nil }
        let sites = contact.items.filter { $0.kind == .website && $0.destination != nil }
        if !phones.isEmpty || !sites.isEmpty {
            let stacked = VStack(spacing: 8) {
                action(phones, inline: false)
                action(sites, inline: false)
            }
            Group {
                if !typeSize.isAccessibilitySize && !phones.isEmpty && !sites.isEmpty {
                    ViewThatFits(in: .horizontal) {
                        HStack(spacing: 10) {
                            action(phones, inline: true)
                            action(sites, inline: true)
                        }
                        stacked
                    }
                } else {
                    stacked
                }
            }
            .buttonStyle(SpectorPressStyle())
        }
    }

    @ViewBuilder private func action(_ items: [AtlasContact.Item], inline: Bool) -> some View {
        if let first = items.first {
            let phone = first.kind == .phone
            let identifier = "atlas.contact.quick." + first.kind.rawValue
            let label = HStack(spacing: 8) {
                Image(systemName: phone ? "phone.fill" : "globe")
                    .dynamicTypeSize(...DynamicTypeSize.xxxLarge).accessibilityHidden(true)
                Text(verbatim: copy(phone ? "atlas.contact.call" : "atlas.contact.website"))
                if items.count > 1 {
                    Image(systemName: "chevron.down").font(.caption.weight(.semibold))
                        .dynamicTypeSize(...DynamicTypeSize.xxxLarge).accessibilityHidden(true)
                }
            }
            .font(.subheadline.weight(.semibold))
            .foregroundStyle(Color.primary)
            .multilineTextAlignment(.center)
            .fixedSize(horizontal: inline, vertical: true)
            .padding(.horizontal, 16).padding(.vertical, 10)
            .frame(maxWidth: .infinity, minHeight: 50)
            .background(Color.spectorField, in: Capsule())
            .contentShape(Capsule())

            if items.count == 1 {
                Button { pending = first } label: { label }
                    .accessibilityIdentifier(identifier)
            } else {
                Menu {
                    ForEach(items) { item in
                        Button { pending = item } label: {
                            Text(verbatim: "\u{2066}" + item.value + "\u{2069}")
                        }
                    }
                } label: { label }
                .accessibilityIdentifier(identifier)
            }
        }
    }

    private func row(_ item: AtlasContact.Item, offset: Int) -> some View {
        let index = contact.items[..<offset].lazy.filter { $0.kind == item.kind }.count
        let identifier = item.kind.rawValue + "." + String(index)
        let label = copy("atlas.contact." + item.kind.rawValue)
        // The hours row already reads the localized schedule. Reading its
        // raw source syntax a second time would obscure the copy action.
        let copyValue = item.kind == .hours ? "" : "\u{2066}" + item.value + "\u{2069}"
        let didCopy = copied?.item == item.id
        // Preserve the full line width for numbers and opening hours at
        // accessibility sizes. The copy target remains separate from dial/open.
        let stacked = typeSize.isAccessibilitySize
        let layout = stacked
            ? AnyLayout(VStackLayout(alignment: .trailing, spacing: 0))
            : AnyLayout(HStackLayout(spacing: 8))
        return layout {
            if item.destination != nil {
                Button { pending = item } label: {
                    content(item, label: label)
                }
                .accessibilityHint(copy(item.kind == .phone ? "atlas.contact.call" : "atlas.contact.open"))
                .accessibilityIdentifier("atlas.contact." + identifier)
            } else {
                content(item, label: label)
                    .accessibilityElement(children: .combine)
                    .accessibilityIdentifier("atlas.contact." + identifier)
            }
            Button {
                UIPasteboard.general.setItems([[UTType.utf8PlainText.identifier: item.value]],
                                             options: [.localOnly: true])
                copied = Receipt(item: item.id)
                UIAccessibility.post(notification: .announcement, argument: copy("atlas.contact.copied"))
            } label: {
                HStack(spacing: 6) {
                    Image(systemName: didCopy ? "checkmark" : "doc.on.doc")
                        .dynamicTypeSize(...DynamicTypeSize.xLarge)
                        .foregroundStyle(navigator ? Color.secondary : Color.primary)
                    if stacked {
                        Text(verbatim: copy("atlas.contact.copy")).font(.footnote.weight(.medium))
                            .multilineTextAlignment(.trailing).fixedSize(horizontal: false, vertical: true)
                    }
                }
                .frame(minWidth: 44, minHeight: 44).contentShape(Rectangle())
            }
            .accessibilityLabel(copy(didCopy ? "atlas.contact.copied" : "atlas.contact.copy") + " · " + label)
            .accessibilityValue(Text(verbatim: copyValue))
            .accessibilityIdentifier("atlas.contact.copy." + identifier)
        }
    }

    // Formatting a schedule builds weekday symbols with DateFormatter.
    // Changing the copy receipt or showing a confirmation needs no new symbols.
    private struct Hours: View, Equatable {
        let value: String
        let locale: Locale
        let allDay: String
        let closed: String

        var body: some View {
            Text(verbatim: AtlasContact.hoursLabel(value, locale: locale, allDay: allDay, closed: closed))
        }
    }

    private func content(_ item: AtlasContact.Item, label: String) -> some View {
        let hours = item.kind == .hours
        let symbol = hours ? "clock" : (item.kind == .phone ? "phone" : "globe")
        // A host alone can be ambiguous when two listings differ only by path.
        let showPath = navigator && item.kind == .website && contact.items.contains {
            $0.kind == .website && $0.label == item.label && $0.id != item.id
        }
        return HStack(alignment: .firstTextBaseline, spacing: navigator ? 10 : 9) {
            if !typeSize.isAccessibilitySize {
                Image(systemName: symbol)
                    .foregroundStyle(navigator ? Color.secondary : Color.primary)
                    .frame(width: navigator ? 22 : 20).accessibilityHidden(true)
            }
            VStack(alignment: .leading, spacing: 2) {
                Text(verbatim: label).font(.caption).foregroundStyle(.secondary)
                Group {
                    if hours {
                        Hours(value: item.value, locale: locale, allDay: copy("atlas.contact.allDay"),
                              closed: copy("atlas.contact.closed")).equatable()
                    } else {
                        Text(verbatim: "\u{2066}" + (showPath ? item.value : item.label) + "\u{2069}")
                    }
                }
                    .font(navigator ? .body.weight(.medium) : .subheadline).monospacedDigit()
                    .foregroundStyle(navigator || item.destination == nil ? Color.primary : Color.accentColor)
                if item.kind == .website && item.destination == nil {
                    Text(verbatim: copy("atlas.contact.copyOnly")).font(.caption).foregroundStyle(.secondary)
                }
            }
        }
        .multilineTextAlignment(.leading)
        .fixedSize(horizontal: false, vertical: true)
        .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
        .padding(.vertical, 6).contentShape(Rectangle())
    }

    private func confirm(_ item: AtlasContact.Item) {
        guard contact.items.contains(item), let url = item.destination else { return }
        switch item.kind {
        case .phone:
            openURL(url) { accepted in
                if !accepted { Task { @MainActor in callFailed = true } }
            }
        case .website: site = Site(url: url)
        case .hours: break
        }
    }
}

/// Present the confirmed website inside Safari, without routing its URL through
/// UIApplication, the map renderer, or the authenticated passenger client.
private struct ContactBrowser: UIViewControllerRepresentable {
    let url: URL
    @Environment(\.dismiss) private var dismiss

    func makeCoordinator() -> Coordinator { Coordinator(dismiss: dismiss) }
    func makeUIViewController(context: Context) -> SFSafariViewController {
        let browser = SFSafariViewController(url: url)
        browser.delegate = context.coordinator
        return browser
    }
    func updateUIViewController(_ browser: SFSafariViewController, context: Context) {}

    @MainActor
    final class Coordinator: NSObject, SFSafariViewControllerDelegate {
        let dismiss: DismissAction
        init(dismiss: DismissAction) { self.dismiss = dismiss }
        func safariViewControllerDidFinish(_ controller: SFSafariViewController) { dismiss() }
    }
}
