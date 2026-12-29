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
    @Environment(\.locale) private var locale
    @Environment(\.openURL) private var openURL
    @State private var pending: AtlasContact.Item?
    @State private var site: Site?
    @State private var copied: String?
    @State private var callFailed = false

    init(phone: String?, website: String?, hours: String?) {
        contact = AtlasContact(phone: phone, website: website, hours: hours)
    }

    private func copy(_ key: String) -> String { SpectorCopy.text(key, locale: locale) }

    @ViewBuilder var body: some View {
        if !contact.items.isEmpty {
            VStack(alignment: .leading, spacing: 0) {
                ForEach(Array(contact.items.enumerated()), id: \.element.id) { index, item in
                    if index > 0 { Divider() }
                    row(item)
                }
            }
            .padding(.horizontal, 12)
            .background(.quaternary, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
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
            .task(id: copied) {
                guard copied != nil else { return }
                do { try await Task.sleep(for: .seconds(2)) } catch { return }
                copied = nil
            }
        }
    }

    private func row(_ item: AtlasContact.Item) -> some View {
        let index = contact.items.filter { $0.kind == item.kind }.firstIndex(of: item) ?? 0
        let identifier = item.kind.rawValue + "." + String(index)
        let label = copy("atlas.contact." + item.kind.rawValue)
        let didCopy = copied == item.id
        return HStack(spacing: 8) {
            if item.destination != nil {
                Button { pending = item } label: {
                    content(item, label: label)
                }.buttonStyle(.plain)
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
                copied = item.id
                UIAccessibility.post(notification: .announcement, argument: copy("atlas.contact.copied"))
            } label: {
                Image(systemName: didCopy ? "checkmark" : "doc.on.doc")
                    .frame(width: 44, height: 44).contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(copy(didCopy ? "atlas.contact.copied" : "atlas.contact.copy") + " · " + label)
            .accessibilityIdentifier("atlas.contact.copy." + identifier)
        }
    }

    private func content(_ item: AtlasContact.Item, label: String) -> some View {
        let hours = item.kind == .hours
        let symbol = hours ? "clock" : (item.kind == .phone ? "phone" : "globe")
        let value = hours
            ? AtlasContact.hoursLabel(item.value, locale: locale, allDay: copy("atlas.contact.allDay"),
                                      closed: copy("atlas.contact.closed"))
            : "\u{2066}" + item.label + "\u{2069}"
        return HStack(alignment: .firstTextBaseline, spacing: 9) {
            Image(systemName: symbol).frame(width: 20).accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                Text(verbatim: label).font(.caption).foregroundStyle(.secondary)
                Text(verbatim: value).font(.subheadline).monospacedDigit()
                    .foregroundStyle(item.destination == nil ? Color.primary : Color.accentColor)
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
