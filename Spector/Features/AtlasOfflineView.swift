import SwiftUI
#if DEBUG
import UniformTypeIdentifiers
#endif

/// The download size, unpacked size and occupied disk space are different
/// values. Keep each tied to the same region throughout a confirmation.
private struct OfflineMapText {
    let locale: Locale
    func callAsFunction(_ key: String) -> String { SpectorCopy.text(key, locale: locale) }

    func bytes(_ value: Int64) -> String {
        let size = value.formatted(.byteCount(style: .file, allowedUnits: .all, spellsOutZero: false).locale(locale))
        return "\u{2068}" + size + "\u{2069}"
    }

    func sizes(_ row: AtlasOfflineRow) -> String? {
        guard let download = row.downloadBytes, let installed = row.installedBytes else { return nil }
        return self("offline.sizes").replacingOccurrences(of: "{download}", with: bytes(download))
            .replacingOccurrences(of: "{installed}", with: bytes(installed))
    }

    func disk(_ value: Int64) -> String {
        self("offline.localSize").replacingOccurrences(of: "{size}", with: bytes(value))
    }

    func received(_ row: AtlasOfflineRow) -> String {
        guard let total = row.downloadBytes, total > 0 else { return bytes(row.partialBytes) }
        return self("offline.partial").replacingOccurrences(of: "{received}", with: bytes(row.partialBytes))
            .replacingOccurrences(of: "{total}", with: bytes(total))
    }

    func coverage(_ region: AtlasCatalog.Region) -> String {
        if region.overview { return self("offline.overview") }
        return self(region.id == "sa-riyadh-ruh" ? "offline.riyadh" : "offline.driving")
    }

    func transfer(_ row: AtlasOfflineRow) -> String {
        switch row.state {
        case .paused: return self(row.canResume ? "offline.resume" : "offline.restart")
        case .damaged: return self("offline.repair")
        default: return self("offline.download")
        }
    }
}

@MainActor
struct AtlasOfflineView: View {
    let model: AtlasOfflineModel
    let selected: String
    @State private var expandedCopies = [PreparedResource: Int64]()
    @Environment(\.dismiss) private var dismiss
    @Environment(\.locale) private var locale
    private var copy: OfflineMapText { OfflineMapText(locale: locale) }

    var body: some View {
        NavigationStack {
            List {
                if model.remote && model.hasStorage { storage }
                if let error = model.errorKey {
                    Section {
                        Label(copy(error), systemImage: "exclamationmark.circle")
                            .font(.subheadline).fixedSize(horizontal: false, vertical: true)
                        Button(copy("common.retry")) { model.refresh() }
                            .disabled(model.busyID != nil || model.refreshing)
                    }
                }
                Section {
                    if model.rows.isEmpty && model.errorKey == nil {
                        HStack { ProgressView(); Text(verbatim: copy("offline.wait")) }
                    }
                    ForEach(model.rows, id: \.id) { row in
                        OfflineRegionView(model: model, row: row, current: row.id == selected)
                    }
                } header: {
                    if !model.remote { Text(verbatim: copy("offline.included")) }
                } footer: {
                    VStack(alignment: .leading, spacing: 6) {
                        if !model.remote {
                            Text(verbatim: copy("offline.bundledInfo"))
                        } else if model.hasStorage {
                            Text(verbatim: copy("offline.importInfo"))
                        }
                        Text(verbatim: copy("offline.network"))
                    }.fixedSize(horizontal: false, vertical: true)
                }
                if !model.remote, !expandedCopies.isEmpty {
                    PreparedCopies(selected: selected, guiding: model.activeRegionID, usage: $expandedCopies)
                }
                Section {
                    NavigationLink {
                        OfflineMapCredits(regions: model.rows.map(\.region))
                    } label: {
                        Label(copy("atlas.sources"), systemImage: "info.circle")
                    }
                    .accessibilityIdentifier("offline.sources")
                }
            }
            .listStyle(.insetGrouped)
            .navigationTitle(copy("offline.title"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                if model.remote {
                    ToolbarItem(placement: .topBarLeading) {
                        Button { model.refresh() } label: {
                            if model.refreshing { ProgressView().controlSize(.small) }
                            else { Image(systemName: "arrow.clockwise") }
                        }
                        .disabled(model.refreshing || model.busyID != nil)
                        .accessibilityLabel(copy("offline.refresh"))
                        .accessibilityIdentifier("offline.refresh")
                    }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button(copy("common.done")) { dismiss() }
                        .accessibilityIdentifier("offline.close")
                }
            }
        }
        .presentationDragIndicator(.visible)
        .task {
            model.refresh()
            if !model.remote { expandedCopies = await PreparedResourceCache.shared.usage() }
        }
    }

    private var storage: some View {
        Section {
            if !model.rows.isEmpty && !model.rows.contains(where: { $0.state == .checking }) {
                LabeledContent(copy("offline.storage"), value: copy.bytes(model.rows.reduce(0) { $0 + $1.diskBytes }))
                    .monospacedDigit()
            }
            if let available = model.freeBytes, model.busyID == nil {
                LabeledContent(copy("offline.free"), value: copy.bytes(available))
                    .font(.subheadline).foregroundStyle(.secondary).monospacedDigit()
            }
        } header: {
            Text(verbatim: copy("map.source.preview"))
        }
    }
}

@MainActor
private struct OfflineRegionView: View {
    let model: AtlasOfflineModel
    let row: AtlasOfflineRow
    let current: Bool
    @Environment(\.locale) private var locale
    @State private var prompt: Prompt?
    @State private var requested = false
    @State private var completed = 0
    #if DEBUG
    @State private var choosingFile = false
    @State private var fileError = false
    #endif

    private var copy: OfflineMapText { OfflineMapText(locale: locale) }
    private var name: String { copy("atlas." + row.id) }
    private var protected: Bool { model.activeRegionID == row.id }
    private var ready: Bool { row.state == .bundled || row.state == .installed }
    private var canChange: Bool { model.hasStorage && !protected && model.busyID == nil }
    private var canLoad: Bool {
        model.remote && model.hasStorage && (row.state == .available || row.state == .paused ||
                         row.state == .damaged || row.state == .unavailable)
    }
    private var canRemove: Bool {
        row.state == .installed || row.state == .paused || row.state == .damaged
    }

    private struct Prompt {
        let row: AtlasOfflineRow
        let deleting: Bool
    }

    private var actionTitle: String {
        if let prompt {
            let verb = prompt.deleting ? copy(prompt.row.state == .paused ? "offline.discard" : "offline.remove")
                                       : copy.transfer(prompt.row)
            return verb + " · " + name
        }
        return name
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 9) {
            heading
            status
            if let key = row.errorKey {
                Label(copy(key), systemImage: "exclamationmark.circle")
                    .font(.footnote).fixedSize(horizontal: false, vertical: true)
            }
            if protected && model.remote {
                Text(verbatim: copy("offline.protected")).font(.footnote).foregroundStyle(.secondary)
            } else if canLoad {
                actions
            }
        }
        .padding(.vertical, 5)
        .onChange(of: row.state) { _, next in
            // Opening the sheet can also discover an already-installed map.
            guard requested, next != .checking, next != .downloading else { return }
            requested = false
            if next == .installed { completed += 1 }
        }
        .sensoryFeedback(.success, trigger: completed)
        .confirmationDialog(actionTitle, isPresented: Binding(
            get: { prompt != nil }, set: { if !$0 { prompt = nil } }),
            titleVisibility: .visible, presenting: prompt
        ) { request in
            if request.deleting {
                let paused = request.row.state == .paused
                Button(copy(paused ? "offline.discard" : "offline.remove"), role: .destructive) {
                    if valid(request) && canRemove { model.remove(request.row.id) }
                }
                Button(copy(paused ? "offline.keepPartial" : "offline.keep"), role: .cancel) {}
            } else {
                // Cellular permission is for this attempt only, never a saved preference.
                Button(copy("offline.wifi")) { download(request, cellular: false) }
                Button(copy("offline.cellular")) { download(request, cellular: true) }
                Button(copy("atlas.contact.cancel"), role: .cancel) {}
            }
        } message: { request in
            if request.deleting {
                Text(verbatim: copy(request.row.state == .paused ? "offline.discardInfo" : "offline.removeInfo"))
            } else {
                Text(verbatim: [copy.sizes(request.row), copy("offline.stay")].compactMap { $0 }.joined(separator: "\n"))
            }
        }
        #if DEBUG
        .fileImporter(isPresented: $choosingFile, allowedContentTypes: [.zip]) { result in
            switch result {
            case .success(let file):
                guard canChange, canLoad else { return }
                requested = true
                model.importPack(row.id, from: file)
            case .failure(let error):
                if (error as? CocoaError)?.code != .userCancelled { fileError = true }
            }
        }
        .alert(copy("offline.fileError"), isPresented: $fileError) {
            Button(copy("common.ok"), role: .cancel) {}
        }
        #endif
    }

    private func valid(_ request: Prompt) -> Bool {
        guard canChange, let live = model.rows.first(where: { $0.id == request.row.id }) else { return false }
        return live.state == request.row.state &&
               live.downloadBytes == request.row.downloadBytes &&
               live.installedBytes == request.row.installedBytes &&
               live.partialBytes == request.row.partialBytes &&
               live.diskBytes == request.row.diskBytes && live.canResume == request.row.canResume
    }

    private func download(_ request: Prompt, cellular: Bool) {
        guard valid(request), canLoad, !model.refreshing, !request.deleting, copy.sizes(request.row) != nil else { return }
        requested = true
        model.download(request.row.id, cellular: cellular)
    }

    private var heading: some View {
        HStack(spacing: 8) {
            VStack(alignment: .leading, spacing: 4) {
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: 8) { title }.fixedSize(horizontal: true, vertical: false)
                    VStack(alignment: .leading, spacing: 2) { title }
                }
                Text(verbatim: copy.coverage(row.region)).font(.subheadline).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .accessibilityElement(children: .combine)
            if row.state == .installed && !protected {
                remove
            } else if row.state == .downloading {
                Button { if model.busyID == row.id { model.pause() } } label: {
                    Image(systemName: "pause.circle").font(.title2)
                        .frame(width: 44, height: 44).contentShape(Rectangle())
                }.buttonStyle(.borderless)
                    .accessibilityLabel(copy("offline.pause") + " · " + name)
                    .accessibilityIdentifier("offline.pause." + row.id)
            }
        }
    }

    @ViewBuilder private var title: some View {
        Text(verbatim: name).font(.headline)
        if current {
            Text(verbatim: copy("offline.current")).font(.caption.weight(.medium)).foregroundStyle(.secondary)
        }
    }

    @ViewBuilder private var status: some View {
        VStack(alignment: .leading, spacing: 4) {
            if ready {
                let label = copy(row.state == .bundled ? "offline.builtIn" : "offline.saved")
                let amount = row.state == .installed ? row.diskBytes : row.installedBytes
                Label([label, amount.flatMap { $0 > 0 ? copy.bytes($0) : nil }].compactMap { $0 }.joined(separator: " · "),
                      systemImage: "checkmark.circle.fill")
                    .foregroundStyle(Color.spectorGreen)
            } else if row.state == .checking || row.state == .removing {
                HStack {
                    ProgressView().controlSize(.small)
                    Text(verbatim: copy(row.state == .checking ? "offline.checking" : "offline.removing"))
                }
            } else if row.state == .downloading || row.state == .paused {
                transferStatus
            } else if row.state == .damaged {
                if row.errorKey == nil { Text(verbatim: copy("offline.damaged")) }
                if row.diskBytes > 0 { Text(verbatim: copy.disk(row.diskBytes)) }
            } else if row.state == .unavailable && canLoad && row.errorKey == nil && !model.refreshing {
                Text(verbatim: copy("offline.noDownload"))
            }
            if canLoad {
                if let sizes = copy.sizes(row) { Text(verbatim: sizes) }
                else if let unpacked = row.installedBytes, unpacked > 0 {
                    Text(verbatim: copy("offline.afterImport").replacingOccurrences(of: "{size}", with: copy.bytes(unpacked)))
                }
            }
        }
        .font(.footnote).monospacedDigit().foregroundStyle(.secondary)
        .fixedSize(horizontal: false, vertical: true)
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("offline.status." + row.id)
    }

    @ViewBuilder private var transferStatus: some View {
        let paused = row.state == .paused
        if let total = row.downloadBytes, total > 0 {
            let ratio = min(1, max(0, Double(row.partialBytes) / Double(total)))
            ProgressView(value: ratio).progressViewStyle(.linear)
                .tint(paused ? Color.secondary : Color.accentColor)
                .accessibilityHidden(true)
            let percent = ((ratio * 100).rounded(.down) / 100).formatted(.percent.precision(.fractionLength(0)).locale(locale))
            Text(verbatim: (paused ? copy("offline.paused") + " · " : "") + percent + " · " + copy.received(row))
        } else {
            Text(verbatim: (paused ? copy("offline.paused") + " · " : "") + copy.received(row))
        }
        if paused && !row.canResume && row.downloadBytes != nil {
            Text(verbatim: copy("offline.restartInfo"))
        }
    }

    private var actions: some View {
        HStack(spacing: 10) {
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 12) { transferButtons }.fixedSize(horizontal: true, vertical: false)
                VStack(alignment: .leading, spacing: 6) { transferButtons }
            }
            Spacer(minLength: 0)
            if canRemove { remove }
        }
        .font(.subheadline.weight(.semibold))
        .disabled(!canChange)
    }

    @ViewBuilder private var transferButtons: some View {
        if copy.sizes(row) != nil && row.state != .unavailable {
            Button { prompt = Prompt(row: row, deleting: false) } label: {
                Label(copy.transfer(row), systemImage: row.state == .paused && row.canResume ? "play.fill" : "arrow.down")
                    .fixedSize(horizontal: false, vertical: true).frame(minHeight: 30)
            }
            .buttonStyle(.bordered).buttonBorderShape(.capsule)
            .disabled(model.refreshing)
            .accessibilityLabel(copy.transfer(row) + " · " + name)
            .accessibilityIdentifier("offline.download." + row.id)
        }
        #if DEBUG
        Button { choosingFile = true } label: {
            Label(copy("offline.import"), systemImage: "folder").frame(minHeight: 44)
        }
        .buttonStyle(.borderless)
        .accessibilityLabel(copy("offline.importLabel") + " · " + name)
        .accessibilityIdentifier("offline.import." + row.id)
        #endif
    }

    private var remove: some View {
        Button(role: .destructive) { prompt = Prompt(row: row, deleting: true) } label: {
            Image(systemName: "trash").font(.body)
                .frame(width: 44, height: 44).contentShape(Rectangle())
        }
        .buttonStyle(.borderless).disabled(!canChange)
        .accessibilityLabel(copy(row.state == .paused ? "offline.discard" : "offline.remove") + " · " + name)
        .accessibilityIdentifier("offline.remove." + row.id)
    }
}

private struct OfflineMapCredits: View {
    let regions: [AtlasCatalog.Region]
    @Environment(\.locale) private var locale
    private var copy: OfflineMapText { OfflineMapText(locale: locale) }

    var body: some View {
        List {
            ForEach(regions, id: \.id) { region in
                Section {
                    Text(verbatim: region.attribution).font(.footnote).textSelection(.enabled)
                } header: {
                    Text(verbatim: copy("atlas." + region.id))
                }
            }
            Section {
                license("Noto Core", file: "NOTO-CORE-LICENSE.txt")
                license("Noto CJK", file: "NOTO-CJK-LICENSE.txt")
            } header: {
                Text(verbatim: copy("offline.fonts"))
            }
        }.navigationTitle(copy("atlas.sources")).navigationBarTitleDisplayMode(.inline)
    }

    private func license(_ name: String, file: String) -> some View {
        NavigationLink {
            ScrollView {
                Text(verbatim: text(file)).font(.footnote).textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding()
            }.navigationTitle(name)
        } label: { Text(verbatim: name) }
    }

    private func text(_ file: String) -> String {
        guard let folder = AtlasCatalog.resourceDirectory,
              let content = try? String(contentsOf: folder.appendingPathComponent(file), encoding: .utf8)
        else { return copy("offline.licenseError") }
        return content
    }
}

@MainActor
private struct PreparedCopies: View {
    let selected: String
    let guiding: String?
    @Environment(\.locale) private var locale
    @Binding var usage: [PreparedResource: Int64]
    @State private var confirm: PreparedResource?
    @State private var working = false
    @State private var failed = false
    private var copy: OfflineMapText { OfflineMapText(locale: locale) }

    var body: some View {
        Section {
            ForEach(PreparedResource.allCases) { item in
                if let bytes = usage[item] {
                    let locked = item == .tashkent && (selected == "uz-tashkent" || guiding == "uz-tashkent")
                    HStack {
                        VStack(alignment: .leading, spacing: 3) {
                            Text(verbatim: copy(item.nameKey))
                            Text(verbatim: copy.disk(bytes)).font(.footnote).foregroundStyle(.secondary)
                            if locked {
                                Text(verbatim: copy("storage.locked")).font(.footnote).foregroundStyle(.secondary)
                            }
                        }
                        Spacer()
                        Button { confirm = item } label: {
                            Image(systemName: "trash").frame(width: 44, height: 44)
                        }
                        .accessibilityLabel(copy("storage.remove") + " " + copy(item.nameKey))
                        .buttonStyle(.borderless).disabled(locked || working)
                    }
                }
            }
        } header: {
            if !usage.isEmpty { Text(verbatim: copy("storage.title")) }
        } footer: {
            if !usage.isEmpty { Text(verbatim: copy("storage.detail")) }
        }
        .alert(copy("storage.remove"), isPresented: Binding(
            get: { confirm != nil }, set: { if !$0 { confirm = nil } }
        ), presenting: confirm) { item in
            Button(copy("common.clear"), role: .destructive) {
                working = true
                Task {
                    defer { working = false }
                    do {
                        try await PreparedResourceCache.shared.clear(item, selected: selected, guiding: guiding)
                    } catch { failed = true }
                    usage = await PreparedResourceCache.shared.usage()
                }
            }
            Button(copy("common.back"), role: .cancel) {}
        } message: { item in
            Text(verbatim: copy(item.nameKey) + " · " + copy.bytes(usage[item] ?? 0) + "\n" + copy("storage.detail"))
        }
        .alert(copy("offline.error.storage"), isPresented: $failed) { Button(copy("common.ok")) {} }
    }
}
