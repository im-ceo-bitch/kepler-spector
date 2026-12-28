import SwiftUI
import UniformTypeIdentifiers

/// Only the explicit Files action prepares an in-memory JSON document.
struct AtlasObservationSheet: View {
    let region: String
    let zoom: Double
    let dark: Bool
    let id: String?
    let name: String
    let lon: Double
    let lat: Double
    let mapSHA256: String

    @Environment(\.dismiss) private var dismiss
    @Environment(\.locale) private var locale
    @State private var category: AtlasObservation.Category = .other
    @State private var note = ""
    @State private var document: AtlasObservationDocument?
    @State private var exporting = false
    @State private var failed = false

    private func copy(_ key: String) -> String {
        SpectorCopy.text(key, locale: locale)
    }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    VStack(alignment: .leading, spacing: 6) {
                        Text(verbatim: name).font(.headline)
                        Text(verbatim: String(format: "%.7f, %.7f", locale: Locale(identifier: "en_US_POSIX"), lat, lon))
                            .font(.subheadline.monospacedDigit()).foregroundStyle(.secondary)
                            .environment(\.layoutDirection, .leftToRight)
                    }
                } header: {
                    Text(verbatim: copy("atlas.observation.point"))
                }
                Section {
                    Picker(copy("atlas.observation.category"), selection: $category) {
                        ForEach(AtlasObservation.Category.allCases, id: \.self) { kind in
                            Text(verbatim: copy("atlas.observation." + kind.rawValue)).tag(kind)
                        }
                    }
                    TextField(copy("atlas.observation.note"), text: $note, axis: .vertical)
                        .lineLimit(2...5)
                        .accessibilityIdentifier("atlas.observation.comment")
                    if !AtlasObservation.validNote(note) {
                        Text(verbatim: copy("atlas.observation.invalid"))
                            .font(.footnote).foregroundStyle(.red)
                    }
                } footer: {
                    Text(verbatim: copy("atlas.observation.privacy"))
                }
            }
            .safeAreaInset(edge: .bottom) {
                SpectorPrimaryButton(title: "atlas.observation.save",
                                     enabled: AtlasObservation.validNote(note) && !exporting,
                                     action: save)
                    .accessibilityIdentifier("atlas.observation.save")
                    .padding().background(Color.spectorSurface)
            }
            .navigationTitle(copy("atlas.observation.title"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(copy("common.close")) { dismiss() }
                }
            }
            .fileExporter(isPresented: $exporting, document: document, contentType: .json,
                          defaultFilename: "Spector-Map-Observation") { result in
                document = nil
                switch result {
                case .success: dismiss()
                case .failure(let error):
                    if (error as? CocoaError)?.code != .userCancelled { failed = true }
                }
            }
            .alert(copy("atlas.observation.failed"), isPresented: $failed) {
                Button(copy("common.ok"), role: .cancel) {}
            }
        }
    }

    private func save() {
        let observation = AtlasObservation(region: region, zoom: zoom, dark: dark, id: id, name: name,
                                           lon: lon, lat: lat, mapSHA256: mapSHA256,
                                           category: category, note: note)
        do {
            document = try AtlasObservationDocument(bytes: observation.data())
            exporting = true
        } catch {
            failed = true
        }
    }
}

private struct AtlasObservationDocument: FileDocument {
    static var readableContentTypes: [UTType] { [.json] }
    let bytes: Data

    init(bytes: Data) { self.bytes = bytes }
    init(configuration: ReadConfiguration) throws { throw CocoaError(.fileReadUnsupportedScheme) }

    func fileWrapper(configuration: WriteConfiguration) throws -> FileWrapper {
        FileWrapper(regularFileWithContents: bytes)
    }
}
