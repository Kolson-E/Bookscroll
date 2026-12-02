import SwiftUI
import UIKit
import UniformTypeIdentifiers

/// One file in the converter: waiting, being converted, converted or failed.
struct ConversionItem: Identifiable {
    enum Status {
        case converting
        case done(URL)
        case failed(String)
    }

    let id = UUID()
    let name: String
    var status: Status = .converting

    var output: URL? {
        if case .done(let url) = status { return url }
        return nil
    }
}

/// Converts files chosen in Files to EPUB. The EPUBs can be saved to Files, shared, or
/// added to the library. The chosen files do not change.
@MainActor
struct ConvertView: View {
    @Environment(AppModel.self) private var app
    @Environment(\.dismiss) private var dismiss
    @State private var items: [ConversionItem] = []
    @State private var isChoosing = false
    @State private var exporting: ExportRequest?
    @State private var sharing: ExportRequest?

    struct ExportRequest: Identifiable {
        let id = UUID()
        let urls: [URL]
    }

    /// Where converted EPUBs wait until they are saved, shared or added.
    static let folder = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
        .appendingPathComponent("Converted EPUBs", isDirectory: true)

    private var outputs: [URL] { items.compactMap(\.output) }
    private var isWorking: Bool {
        items.contains { if case .converting = $0.status { return true } else { return false } }
    }

    var body: some View {
        NavigationStack {
            List {
                Section {
                    Button {
                        isChoosing = true
                    } label: {
                        Label("Choose Files to Convert", systemImage: "doc.badge.plus")
                    }
                    .accessibilityIdentifier("convert.choose")
                } footer: {
                    Text("Converts Kindle (MOBI, AZW, AZW3, PRC, PDB), Word (DOCX), OpenDocument (ODT), FictionBook (FB2, FBZ), RTFD, RTF, HTML, Markdown, text and PDF files to EPUB. Your files stay as they are. Kindle books with DRM, older Word files (.doc) and Pages files cannot be converted.")
                        .foregroundStyle(Theme.secondaryText)
                }
                .listRowBackground(Theme.secondaryBackground)

                if !items.isEmpty {
                    Section {
                        ForEach(items) { item in
                            ConversionRow(item: item) { url in
                                exporting = ExportRequest(urls: [url])
                            } share: { url in
                                sharing = ExportRequest(urls: [url])
                            } add: { url in
                                addToLibrary([url])
                            }
                        }
                    } header: {
                        SectionHeader("Files")
                    }
                    .listRowBackground(Theme.secondaryBackground)
                }

                if outputs.count > 1 {
                    Section {
                        Button {
                            exporting = ExportRequest(urls: outputs)
                        } label: {
                            Label("Save All to Files", systemImage: "folder")
                        }
                        Button {
                            sharing = ExportRequest(urls: outputs)
                        } label: {
                            Label("Share All", systemImage: "square.and.arrow.up")
                        }
                        Button {
                            addToLibrary(outputs)
                        } label: {
                            Label("Add All to Library", systemImage: "books.vertical")
                        }
                        .accessibilityIdentifier("convert.addAll")
                    }
                    .listRowBackground(Theme.secondaryBackground)
                }
            }
            .scrollContentBackground(.hidden)
            .background(Theme.background)
            .navigationTitle("Convert to EPUB")
            .navigationBarTitleDisplayMode(.inline)
            .themedNavigationBar()
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }
                        .accessibilityIdentifier("convert.done")
                }
            }
            .fileImporter(isPresented: $isChoosing, allowedContentTypes: EPUBConverter.convertibleTypes, allowsMultipleSelection: true) { result in
                if case .success(let urls) = result { convert(urls) }
            }
            .sheet(item: $exporting) { request in
                ExportPicker(urls: request.urls).ignoresSafeArea()
            }
            .sheet(item: $sharing) { request in
                ActivityView(items: request.urls)
                    .presentationDetents([.medium, .large])
            }
            .interactiveDismissDisabled(isWorking)
        }
        .task { Self.removeOldOutputs() }
    }

    /// Copies each file (it may be in iCloud or another app), then converts the copies.
    private func convert(_ urls: [URL]) {
        for url in urls {
            var item = ConversionItem(name: url.lastPathComponent)
            let id = item.id
            let work = FileManager.default.temporaryDirectory.appendingPathComponent("Convert-\(id.uuidString)", isDirectory: true)
            let accessing = url.startAccessingSecurityScopedResource()
            let copy = work.appendingPathComponent(url.lastPathComponent)
            do {
                try FileManager.default.createDirectory(at: work, withIntermediateDirectories: true)
                try FileManager.default.copyItem(at: url, to: copy)
            } catch {
                item.status = .failed(String(localized: "The file could not be opened."))
            }
            if accessing { url.stopAccessingSecurityScopedResource() }
            items.append(item)
            guard case .converting = item.status else {
                try? FileManager.default.removeItem(at: work)
                continue
            }
            let folder = Self.folder
            Task {
                let result: Result<URL, Error> = await Task.detached(priority: .userInitiated) {
                    defer { try? FileManager.default.removeItem(at: work) }
                    return Result { try EPUBConverter.convert(copy, into: folder) }
                }.value
                guard let index = items.firstIndex(where: { $0.id == id }) else { return }
                switch result {
                case .success(let epub): items[index].status = .done(epub)
                case .failure(let error): items[index].status = .failed(Self.describe(error))
                }
            }
        }
    }

    private func addToLibrary(_ urls: [URL]) {
        guard !urls.isEmpty else { return }
        dismiss()
        app.importFiles(urls)
    }

    static func describe(_ error: Error) -> String {
        (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
    }

    /// Converted EPUBs older than a day were saved, shared or added already, or left.
    static func removeOldOutputs() {
        let manager = FileManager.default
        guard let files = try? manager.contentsOfDirectory(at: folder, includingPropertiesForKeys: [.creationDateKey]) else { return }
        let cutoff = Date().addingTimeInterval(-86_400)
        for file in files {
            let created = (try? file.resourceValues(forKeys: [.creationDateKey]))?.creationDate ?? .distantPast
            if created < cutoff { try? manager.removeItem(at: file) }
        }
    }
}

/// A file in the converter, with its status and, once converted, what to do with the EPUB.
@MainActor
private struct ConversionRow: View {
    let item: ConversionItem
    let save: (URL) -> Void
    let share: (URL) -> Void
    let add: (URL) -> Void

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 12) {
            VStack(alignment: .leading, spacing: 4) {
                Text(item.name)
                    .foregroundStyle(Theme.primaryText)
                    .lineLimit(2)
                switch item.status {
                case .converting:
                    HStack(spacing: 6) {
                        ProgressView().controlSize(.small)
                        Text("Converting\u{2026}")
                    }
                    .font(.footnote)
                    .foregroundStyle(Theme.secondaryText)
                case .done(let url):
                    Text("Converted: \(url.lastPathComponent)")
                        .font(.footnote)
                        .foregroundStyle(Theme.secondaryText)
                case .failed(let reason):
                    Text(reason)
                        .font(.footnote)
                        .foregroundStyle(.red)
                }
            }
            Spacer(minLength: 8)
            if let url = item.output {
                Menu {
                    Button { save(url) } label: { Label("Save to Files", systemImage: "folder") }
                    Button { share(url) } label: { Label("Share", systemImage: "square.and.arrow.up") }
                    Button { add(url) } label: { Label("Add to Library", systemImage: "books.vertical") }
                } label: {
                    Image(systemName: "ellipsis.circle")
                        .font(.title3)
                        .frame(minWidth: 44, minHeight: 44)
                }
                .accessibilityLabel("Actions for \(url.lastPathComponent)")
                .accessibilityIdentifier("convert.actions")
            }
        }
        .padding(.vertical, 2)
        .accessibilityElement(children: .contain)
    }
}

/// The Files picker, to save copies of files where the reader chooses.
private struct ExportPicker: UIViewControllerRepresentable {
    let urls: [URL]

    func makeUIViewController(context: Context) -> UIDocumentPickerViewController {
        UIDocumentPickerViewController(forExporting: urls, asCopy: true)
    }

    func updateUIViewController(_ controller: UIDocumentPickerViewController, context: Context) {}
}

/// Presents the EPUB converter with the app model.
private struct ConvertSheetModifier: ViewModifier {
    @Environment(AppModel.self) private var app
    @Binding var isPresented: Bool

    func body(content: Content) -> some View {
        content.sheet(isPresented: $isPresented) {
            ConvertView().environment(app)
        }
    }
}

extension View {
    /// Presents the EPUB converter.
    func convertToEPUBSheet(isPresented: Binding<Bool>) -> some View {
        modifier(ConvertSheetModifier(isPresented: isPresented))
    }
}
