import Foundation
import Observation

/// Finds the book files inside a folder.
enum FolderScan {
    /// Supported book files in `folder` and its subfolders, in path order. Hidden files and
    /// package contents are skipped. An iCloud file that is not downloaded yet is asked to
    /// download and is left for the next scan.
    static func bookFiles(in folder: URL, includingConvertible: Bool = false) -> [URL] {
        bookFiles(in: folder, includingNotDownloaded: false, includingConvertible: includingConvertible).map(\.url)
    }

    /// Supported book files in `folder` and its subfolders, in path order. With
    /// `includingNotDownloaded`, a file still in iCloud is listed too (at the path it will
    /// have), with `isDownloaded` false; a coordinated read downloads it. Either way it is
    /// asked to start downloading.
    /// `includingConvertible`: also files Bookscroll reads after converting them to EPUB
    /// (Kindle, Word and others), in path order with the books.
    static func bookFiles(in folder: URL, includingNotDownloaded: Bool, includingConvertible: Bool = false) -> [(url: URL, isDownloaded: Bool)] {
        let contents = contents(of: folder, includingNotDownloaded: includingNotDownloaded)
        guard includingConvertible, !contents.convertible.isEmpty else { return contents.books }
        return (contents.books + contents.convertible).sorted { $0.url.path.localizedStandardCompare($1.url.path) == .orderedAscending }
    }

    /// What a folder scan finds.
    struct Contents {
        /// Book files, in path order. An EPUB kept as a folder ("Book.epub" that is a
        /// directory, as macOS and Apple Books save some) is one book file.
        var books: [(url: URL, isDownloaded: Bool)]
        /// The other files the reader can see in the folder (not hidden): files in formats
        /// Bookscroll does not read, in path order.
        var others: [URL]
        /// Files Bookscroll reads after converting them to EPUB (Kindle, Word, ODT, FB2,
        /// RTFD), in path order.
        var convertible: [(url: URL, isDownloaded: Bool)] = []
        /// Folders the scan could not open, with the error: their files were not looked at.
        var unreadable: [(url: URL, error: String)] = []
    }

    private final class ErrorLog {
        var errors: [(url: URL, error: String)] = []
    }

    /// The book files and the other visible files in `folder` and its subfolders.
    static func contents(of folder: URL, includingNotDownloaded: Bool) -> Contents {
        let keys: [URLResourceKey] = [.isRegularFileKey, .isDirectoryKey, .isPackageKey, .isHiddenKey]
        let log = ErrorLog()
        guard let enumerator = FileManager.default.enumerator(
            at: folder,
            includingPropertiesForKeys: keys,
            options: [.skipsPackageDescendants],
            errorHandler: { url, error in
                // Noted, and the scan goes on with the rest of the folder.
                log.errors.append((url, error.localizedDescription))
                return true
            }
        ) else { return Contents(books: [], others: []) }
        var books: [(url: URL, isDownloaded: Bool)] = []
        var others: [URL] = []
        var convertible: [(url: URL, isDownloaded: Bool)] = []
        for case let url as URL in enumerator {
            let name = url.lastPathComponent
            if let placeholder = iCloudPlaceholderTarget(name) {
                // ".Book.epub.icloud" stands for "Book.epub", which is still in iCloud.
                let target = url.deletingLastPathComponent().appendingPathComponent(placeholder)
                if BookFormat.fromExtension((placeholder as NSString).pathExtension) != nil {
                    try? FileManager.default.startDownloadingUbiquitousItem(at: target)
                    if includingNotDownloaded { books.append((target, false)) }
                } else if EPUBConverter.needsConversion(target) {
                    try? FileManager.default.startDownloadingUbiquitousItem(at: target)
                    if includingNotDownloaded { convertible.append((target, false)) }
                } else if !placeholder.hasPrefix(".") {
                    others.append(target)
                }
                continue
            }
            let values = try? url.resourceValues(forKeys: Set(keys))
            if name.hasPrefix(".") || values?.isHidden == true {
                if values?.isRegularFile != true { enumerator.skipDescendants() }
                continue
            }
            if values?.isDirectory == true {
                if url.pathExtension.lowercased() == "epub" {
                    // An EPUB saved as a folder: its pages are not books of their own.
                    enumerator.skipDescendants()
                    books.append((url, true))
                } else if url.pathExtension.lowercased() == "rtfd" {
                    // Rich text with pictures, saved as a folder: converted to EPUB.
                    enumerator.skipDescendants()
                    convertible.append((url, true))
                } else if values?.isPackage == true {
                    // A document saved as a folder ("Essay.pages").
                    others.append(url)
                }
                continue
            }
            guard values?.isRegularFile == true else { continue }
            if BookFormat.fromExtension(url.pathExtension) != nil {
                books.append((url, true))
            } else if EPUBConverter.needsConversion(url) {
                convertible.append((url, true))
            } else {
                others.append(url)
            }
        }
        let inPathOrder = { (a: URL, b: URL) in a.path.localizedStandardCompare(b.path) == .orderedAscending }
        return Contents(
            books: books.sorted { inPathOrder($0.url, $1.url) },
            others: others.sorted(by: inPathOrder),
            convertible: convertible.sorted { inPathOrder($0.url, $1.url) },
            unreadable: log.errors
        )
    }

    /// "Book.epub" for ".Book.epub.icloud", else nil.
    static func iCloudPlaceholderTarget(_ name: String) -> String? {
        guard name.hasPrefix("."), name.hasSuffix(".icloud"), name.count > ".icloud".count + 1 else { return nil }
        let target = String(name.dropFirst().dropLast(".icloud".count))
        return target.isEmpty ? nil : target
    }

    /// The path of `file` inside `folder`, such as "Novels/Book.epub".
    static func relativePath(of file: URL, in folder: URL) -> String {
        let base = folder.standardizedFileURL.resolvingSymlinksInPath().path
        // The parent is resolved, not the file: a file still in iCloud does not exist yet.
        let path = file.deletingLastPathComponent().standardizedFileURL.resolvingSymlinksInPath()
            .appendingPathComponent(file.lastPathComponent).path
        let prefix = base.hasSuffix("/") ? base : base + "/"
        return path.hasPrefix(prefix) ? String(path.dropFirst(prefix.count)) : file.lastPathComponent
    }
}

/// Synced folder: Bookscroll imports each new book file that appears in one folder the reader
/// picks (in iCloud Drive, On My iPhone or a file provider). It looks when the app opens or
/// comes back to the front, and on Sync Now.
///
/// - A file is imported once, by its path in the folder. Editing or renaming a file does not
///   import it again under the old path; a new path is a new file.
/// - Deleting a book in Bookscroll does not bring it back; removing a file from the folder
///   does not delete the book.
/// - A file that is already in the library is skipped without an error.
/// - A file counts as imported only when its import ended well. If the app stops during a large
///   first sync, the next sync goes on with the files that are left.
/// - A file that failed, or that the reader did not want to convert, is tried again only on
///   Sync Now, so the app does not ask or fail again at each launch. The same goes for a file
///   whose import was cut short `maximumStarts` times: it may be the file that stops the app.
@MainActor
@Observable
final class FolderSync {
    enum Key {
        static let bookmark = "folderSyncBookmark"
        static let name = "folderSyncName"
        static let seen = "folderSyncSeen"
        static let lastSync = "folderSyncLast"
        static let starts = "folderSyncStarts"
        static let all = [bookmark, name, seen, lastSync, starts]
    }

    private(set) var folderName: String?
    private(set) var lastSync: Date?
    /// Files queued by the last sync.
    private(set) var lastSyncCount = 0
    var errorMessage: String?
    /// Imports started and not ended well, by path in the folder. At `maximumStarts` only Sync
    /// Now tries the file again.
    private var starts: [String: Int] = [:]
    static let maximumStarts = 2

    /// Files that only Sync Now tries again.
    var waitingCount: Int {
        let inQueue = Set(queued.values)
        return starts.filter { $0.value >= Self.maximumStarts && !inQueue.contains($0.key) }.count
    }

    var isOn: Bool { bookmark != nil }

    @ObservationIgnored private let defaults: UserDefaults
    @ObservationIgnored private var bookmark: Data?
    /// Files that were imported, or were in the library already, by path in the folder.
    @ObservationIgnored private var seen: Set<String>
    /// Files queued in this run whose import has not ended, with their path in the folder.
    @ObservationIgnored private var queued: [URL: String] = [:]
    /// Queues files for import. `scope` is the folder whose security scope covers them. The
    /// importer reports each file with `importStarted` and `importEnded`.
    @ObservationIgnored var enqueue: ([URL], URL) -> Void = { _, _ in }

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        bookmark = defaults.data(forKey: Key.bookmark)
        folderName = defaults.string(forKey: Key.name)
        seen = Set(defaults.stringArray(forKey: Key.seen) ?? [])
        lastSync = defaults.object(forKey: Key.lastSync) as? Date
        starts = defaults.dictionary(forKey: Key.starts) as? [String: Int] ?? [:]
    }

    /// Starts syncing `folder` (from the Files picker) and imports what is in it now. The
    /// folder is read off the main thread; `completion` gets the number of files queued.
    func choose(_ folder: URL, completion: ((Int) -> Void)? = nil) {
        let accessing = folder.startAccessingSecurityScopedResource()
        defer { if accessing { folder.stopAccessingSecurityScopedResource() } }
        do {
            let data = try folder.bookmarkData(options: [], includingResourceValuesForKeys: nil, relativeTo: nil)
            bookmark = data
            folderName = FileManager.default.displayName(atPath: folder.path)
            seen = []
            starts = [:]
            queued = [:]
            errorMessage = nil
            save()
        } catch {
            errorMessage = "The folder could not be synced: \(error.localizedDescription)"
            completion?(0)
            return
        }
        syncInBackground(completion: completion)
    }

    /// Stops syncing. Books already imported stay.
    func stop() {
        bookmark = nil
        folderName = nil
        seen = []
        starts = [:]
        queued = [:]
        lastSync = nil
        lastSyncCount = 0
        errorMessage = nil
        for key in Key.all { defaults.removeObject(forKey: key) }
    }

    // MARK: Results

    /// The import of `file` begins. Written down first: if the app stops during it, the next
    /// launch knows.
    func importStarted(_ file: URL) {
        guard let key = queued[file] else { return }
        starts[key, default: 0] += 1
        save()
    }

    /// The import of `file` ended. `isInLibrary`: the book is in the library now (also when it
    /// was there before); false when the import failed or the reader did not want the file.
    func importEnded(_ file: URL, isInLibrary: Bool) {
        guard let key = queued.removeValue(forKey: file) else { return }
        if isInLibrary {
            seen.insert(key)
            starts[key] = nil
        } else {
            starts[key] = Self.maximumStarts
        }
        save()
    }

    /// Sync Now: also tries the files again that automatic syncs leave out.
    func syncNow(completion: ((Int) -> Void)? = nil) {
        starts = [:]
        save()
        syncInBackground(completion: completion)
    }

    /// The files of a scan to import now, by path in the folder. They count as queued.
    private func takeNew(_ files: [String: URL]) -> [URL] {
        let waiting = Set(queued.values)
        let keys = files.keys.filter { !seen.contains($0) && !waiting.contains($0) && starts[$0, default: 0] < Self.maximumStarts }
        return keys.sorted { $0.localizedStandardCompare($1) == .orderedAscending }.compactMap { key in
            guard let file = files[key] else { return nil }
            queued[file] = key
            return file
        }
    }

    // MARK: Sync

    /// Queues the files that have not been imported before. Returns how many.
    @discardableResult
    func sync(now: Date = .now) -> Int {
        guard let folder = resolveFolder() else { return 0 }
        let accessing = folder.startAccessingSecurityScopedResource()
        defer { if accessing { folder.stopAccessingSecurityScopedResource() } }
        guard (try? folder.checkResourceIsReachable()) == true else {
            errorMessage = "The folder \u{201C}\(folderName ?? folder.lastPathComponent)\u{201D} cannot be found. Choose it again, or stop syncing."
            return 0
        }
        errorMessage = nil
        var files: [String: URL] = [:]
        for file in FolderScan.bookFiles(in: folder, includingConvertible: true) {
            files[FolderScan.relativePath(of: file, in: folder)] = file
        }
        let new = takeNew(files)
        lastSync = now
        lastSyncCount = new.count
        save()
        if !new.isEmpty { enqueue(new, folder) }
        return new.count
    }

    /// `sync`, with the folder read off the main thread (it can be a large iCloud folder).
    /// Runs when the app comes to the front; runs never overlap. `completion` gets the
    /// number of new files.
    func syncInBackground(now: Date = .now, completion: ((Int) -> Void)? = nil) {
        guard !isScanning, let folder = resolveFolder() else {
            completion?(0)
            return
        }
        isScanning = true
        let name = folderName ?? folder.lastPathComponent
        Task {
            let files: [String: URL]? = await Task.detached(priority: .utility) {
                let accessing = folder.startAccessingSecurityScopedResource()
                defer { if accessing { folder.stopAccessingSecurityScopedResource() } }
                guard (try? folder.checkResourceIsReachable()) == true else { return nil }
                var files: [String: URL] = [:]
                for file in FolderScan.bookFiles(in: folder, includingConvertible: true) {
                    files[FolderScan.relativePath(of: file, in: folder)] = file
                }
                return files
            }.value
            isScanning = false
            guard let files else {
                errorMessage = "The folder \u{201C}\(name)\u{201D} cannot be found. Choose it again, or stop syncing."
                completion?(0)
                return
            }
            errorMessage = nil
            let new = takeNew(files)
            lastSync = now
            lastSyncCount = new.count
            save()
            if !new.isEmpty { enqueue(new, folder) }
            completion?(new.count)
        }
    }

    @ObservationIgnored private var isScanning = false

    private func resolveFolder() -> URL? {
        guard let bookmark else { return nil }
        var isStale = false
        guard let url = try? URL(resolvingBookmarkData: bookmark, options: [], relativeTo: nil, bookmarkDataIsStale: &isStale) else {
            errorMessage = "The folder cannot be opened any more. Choose it again, or stop syncing."
            return nil
        }
        if isStale {
            let accessing = url.startAccessingSecurityScopedResource()
            defer { if accessing { url.stopAccessingSecurityScopedResource() } }
            if let fresh = try? url.bookmarkData(options: [], includingResourceValuesForKeys: nil, relativeTo: nil) {
                self.bookmark = fresh
                save()
            }
        }
        return url
    }

    private func save() {
        defaults.set(bookmark, forKey: Key.bookmark)
        defaults.set(folderName, forKey: Key.name)
        defaults.set(seen.sorted(), forKey: Key.seen)
        defaults.set(lastSync, forKey: Key.lastSync)
        defaults.set(starts, forKey: Key.starts)
    }
}
