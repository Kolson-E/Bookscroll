import Foundation

/// Progress of Import Books in Order.
struct ReadingListImportProgress: Equatable {
    var total: Int
    var done = 0
    /// File names that could not be imported.
    var failed: [String] = []
}

extension AppModel {
    /// Imports picked books and folders into the library and puts them in the reading list in
    /// order (`ReadingListImport`). A book already in the library is used as it is. Each book
    /// joins its set as soon as it is imported, so the list fills in order.
    func importReadingList(_ picked: [URL], name: String = "") {
        guard !picked.isEmpty else { return }
        var accessing: [URL] = []
        for url in picked where url.startAccessingSecurityScopedResource() { accessing.append(url) }
        let steps = ReadingListImport.named(ReadingListImport.steps(picked: picked) { url in
            guard (try? url.resourceValues(forKeys: [.isDirectoryKey]))?.isDirectory == true else { return nil }
            return FolderScan.bookFiles(in: url, includingNotDownloaded: true).map(\.url)
        }, name)
        for url in accessing { url.stopAccessingSecurityScopedResource() }

        let count = steps.reduce(0) { $0 + $1.files.count }
        guard count > 0 else {
            readingListImportNote = String(localized: "No EPUB, PDF, text, Markdown, HTML or RTF files were found there.")
            return
        }
        readingListImportNote = nil
        var progress = readingListImport ?? ReadingListImportProgress(total: 0)
        progress.total += count
        readingListImport = progress
        for step in steps {
            let target = ReadingSetTarget(name: step.name)
            let files = step.files
            importer.enqueue(files, scope: step.scope, skipsDuplicates: true, stripsOrderNumber: true) { [weak self] index, bookID in
                self?.readingListBookArrived(bookID, fileName: files[index].lastPathComponent, target: target)
            }
        }
    }

    private func readingListBookArrived(_ bookID: UUID?, fileName: String, target: ReadingSetTarget) {
        if let bookID {
            target.setID = readingList.append(bookID, toSet: target.setID, name: target.name)
        }
        guard var progress = readingListImport else { return }
        progress.done += 1
        if bookID == nil { progress.failed.append(fileName) }
        if progress.done < progress.total {
            readingListImport = progress
            return
        }
        readingListImport = nil
        if !progress.failed.isEmpty {
            let names = progress.failed.prefix(5).joined(separator: ", ")
            let more = progress.failed.count > 5 ? String(localized: " and \(progress.failed.count - 5) more") : ""
            readingListImportNote = String(localized: "Not added (the Library tab says why): \(names)\(more).")
        }
    }
}

/// The set one step of an import fills; created by its first book.
@MainActor
final class ReadingSetTarget {
    let name: String
    var setID: UUID?

    init(name: String) {
        self.name = name
    }
}
