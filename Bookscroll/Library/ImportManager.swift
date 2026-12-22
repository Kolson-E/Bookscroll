import Foundation
import Observation
import SwiftData
import UIKit
import ZIPFoundation

/// Imports files one after another. Parsing and storing run on a background task;
/// progress and errors are published on the main actor.
@MainActor
@Observable
final class ImportManager {
    struct Job: Identifiable, Equatable {
        enum Status: Equatable {
            case waiting
            case importing
            case failed(String)
        }

        let id = UUID()
        let fileName: String
        var progress: Double = 0
        var status: Status = .waiting

        var isFailed: Bool {
            if case .failed = status { return true }
            return false
        }
    }

    private(set) var jobs: [Job] = []
    @ObservationIgnored var onImported: (() -> Void)?
    /// A file for Replace File is stored: (old book, new book, file name). The new book is
    /// hidden; this puts it in the old one's place. An error becomes the job's error.
    @ObservationIgnored var onReplacementStored: ((UUID, UUID, String) async throws -> Void)?
    /// Called when the queue is empty again.
    @ObservationIgnored var onQueueFinished: (() -> Void)?
    private let container: ModelContainer
    /// Where avatar photos are kept (a replaced file keeps the reader's photo).
    @ObservationIgnored var coverFolder = CoverStore.directory
    /// What a job imports: a file, or text pasted into the app.
    private enum Source: Sendable {
        /// `scope`: the folder whose security scope covers the file (folder import and sync).
        /// `skipsDuplicates`: a book already in the library is not an error (sync).
        /// `stripsOrderNumber`: the file name's leading order number ("01 ") is not part of a
        /// title taken from the file name.
        case file(URL, scope: URL?, skipsDuplicates: Bool, stripsOrderNumber: Bool = false)
        case pasted(text: String, title: String, author: String)
        /// A new file for a book in the library: the new book takes over its place, marks,
        /// details and shelves.
        case replacement(URL, bookID: UUID)
    }

    @ObservationIgnored private var queue: [(id: UUID, source: Source)] = []
    /// Called when a job ends: the book's id (also the library's copy of a duplicate), or nil
    /// when the file could not be imported.
    @ObservationIgnored private var completions: [UUID: (UUID?) -> Void] = [:]
    /// Called before the completion when a job fails (not for a duplicate): why.
    @ObservationIgnored private var failures: [UUID: (String) -> Void] = [:]
    /// Called when a job's import starts.
    @ObservationIgnored private var starts: [UUID: () -> Void] = [:]
    @ObservationIgnored private var isRunning = false
    /// More files wait after the one being imported.
    var hasQueuedWork: Bool { !queue.isEmpty }
    @ObservationIgnored private var backgroundTask: UIBackgroundTaskIdentifier = .invalid

    /// True while files are waiting or importing.
    var isBusy: Bool { jobs.contains { !$0.isFailed } }

    init(container: ModelContainer) {
        self.container = container
    }

    /// `failure` gets the index of a file that could not be imported and the reason, just
    /// before `completion` gets nil for it. `started` gets the index of a file whose import
    /// starts.
    func enqueue(_ urls: [URL], scope: URL? = nil, skipsDuplicates: Bool = false, stripsOrderNumber: Bool = false,
                 started: ((Int) -> Void)? = nil,
                 completion: ((Int, UUID?) -> Void)? = nil, failure: ((Int, String) -> Void)? = nil) {
        guard !urls.isEmpty else { return }
        for (index, url) in urls.enumerated() {
            let job = Job(fileName: url.lastPathComponent)
            jobs.append(job)
            queue.append((job.id, .file(url, scope: scope, skipsDuplicates: skipsDuplicates, stripsOrderNumber: stripsOrderNumber)))
            if let completion { completions[job.id] = { completion(index, $0) } }
            if let failure { failures[job.id] = { failure(index, $0) } }
            if let started { starts[job.id] = { started(index) } }
        }
        start()
    }

    /// Imports pasted text as a book. The job shows the title (or "Pasted text").
    func enqueuePasted(text: String, title: String, author: String) {
        let name = TextUtils.singleLine(title)
        let job = Job(fileName: name.isEmpty ? "Pasted text" : name)
        jobs.append(job)
        queue.append((job.id, .pasted(text: text, title: title, author: author)))
        start()
    }

    /// Imports `url` as a new version of the book `bookID`.
    func enqueueReplacement(_ url: URL, for bookID: UUID) {
        let job = Job(fileName: url.lastPathComponent)
        jobs.append(job)
        queue.append((job.id, .replacement(url, bookID: bookID)))
        start()
    }

    private func start() {
        guard !isRunning else { return }
        isRunning = true
        beginBackgroundWork()
        Task { await runQueue() }
    }

    func dismiss(_ id: UUID) {
        jobs.removeAll { $0.id == id && $0.status != .importing }
    }

    private func runQueue() async {
        while !queue.isEmpty {
            let next = queue.removeFirst()
            update(next.id) { $0.status = .importing }
            starts.removeValue(forKey: next.id)?()
            let container = self.container
            let jobID = next.id
            let source = next.source
            var skipsDuplicates = false
            if case let .file(_, _, skips, _) = source { skipsDuplicates = skips }
            var result: Result<UUID, Error> = await Task.detached(priority: .userInitiated) {
                // A PDF reports each page: only whole percents reach the main thread, so a
                // large import does not flood it with updates.
                let throttle = ProgressThrottle()
                let progress: (Double) -> Void = { value in
                    guard throttle.shouldSend(value) else { return }
                    Task { @MainActor [weak self] in
                        self?.update(jobID) { $0.progress = value }
                    }
                }
                switch source {
                case let .file(url, scope, _, stripsNumber):
                    // A file handed over by another app is a copy in Documents/Inbox. It is
                    // removed whatever the outcome; the user's original stays where it was.
                    defer { FileStaging.removeIfInboxCopy(url) }
                    do {
                        let name = stripsNumber ? ReadingListImport.withoutOrderNumber(url.lastPathComponent) : nil
                        let staged = try FileStaging.stage(url, scope: scope, as: name)
                        defer { FileStaging.cleanUp(staged) }
                        let book = try FileStaging.convertedIfNeeded(staged)
                        return .success(try BookImporter.importBook(at: book, into: container, sourceName: url.lastPathComponent, progress: progress))
                    } catch {
                        return .failure(error)
                    }
                case let .pasted(text, title, author):
                    return Result {
                        try BookImporter.importPasted(text: text, title: title, author: author, into: container, progress: progress)
                    }
                case let .replacement(url, oldID):
                    defer { FileStaging.removeIfInboxCopy(url) }
                    return Result {
                        let descriptor = FetchDescriptor<Book>(predicate: #Predicate { $0.id == oldID && $0.deletionPending == false })
                        guard try ModelContext(container).fetchCount(descriptor) > 0 else { throw BookImportError.replacedBookGone }
                        let staged = try FileStaging.stage(url)
                        defer { FileStaging.cleanUp(staged) }
                        let book = try FileStaging.convertedIfNeeded(staged)
                        return try BookImporter.importBook(at: book, into: container, replacing: oldID, hidden: true, sourceName: url.lastPathComponent) { progress($0 * 0.95) }
                    }
                }
            }.value
            // The place, marks and details are read now, not before the import: the reader can
            // go on reading and highlighting while the file imports.
            if case let .replacement(url, oldID) = source, case let .success(newID) = result {
                do {
                    try await onReplacementStored?(oldID, newID, url.lastPathComponent)
                } catch {
                    result = .failure(error)
                }
            }

            let completion = completions.removeValue(forKey: jobID)
            let failure = failures.removeValue(forKey: jobID)
            switch result {
            case let .success(newID):
                completion?(newID)
                jobs.removeAll { $0.id == jobID }
                onImported?()
            case let .failure(error):
                if case let .duplicate(_, existingID) = error as? BookImportError {
                    completion?(existingID)
                    if skipsDuplicates {
                        jobs.removeAll { $0.id == jobID }
                        continue
                    }
                    let message = (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
                    update(jobID) { $0.status = .failed(message) }
                } else {
                    let message = (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
                    update(jobID) { $0.status = .failed(message) }
                    failure?(message)
                    completion?(nil)
                }
            }
        }
        isRunning = false
        endBackgroundWork()
        onQueueFinished?()
    }

    /// Asks iOS for time to finish when the app goes to the background during an import.
    private func beginBackgroundWork() {
        guard backgroundTask == .invalid else { return }
        backgroundTask = UIApplication.shared.beginBackgroundTask(withName: "Book import") { [weak self] in
            MainActor.assumeIsolated { self?.endBackgroundWork() }
        }
    }

    private func endBackgroundWork() {
        guard backgroundTask != .invalid else { return }
        UIApplication.shared.endBackgroundTask(backgroundTask)
        backgroundTask = .invalid
    }

    private func update(_ id: UUID, _ change: (inout Job) -> Void) {
        guard let index = jobs.firstIndex(where: { $0.id == id }) else { return }
        change(&jobs[index])
    }
}

/// Copies a picked file into the app's temporary folder, inside its security scope.
enum FileStaging {
    /// `scope` is the folder the file was found in, when the file's access comes from it.
    /// `name` renames the copy (the title of a book without one comes from the file name).
    static func stage(_ url: URL, scope: URL? = nil, as name: String? = nil) throws -> URL {
        let scoped = scope ?? url
        let accessing = scoped.startAccessingSecurityScopedResource()
        defer { if accessing { scoped.stopAccessingSecurityScopedResource() } }
        try waitForICloudDownload(url)
        let folder = FileManager.default.temporaryDirectory
            .appendingPathComponent(stagingPrefix + UUID().uuidString, isDirectory: true)
        do {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            let destination = folder.appendingPathComponent(name ?? url.lastPathComponent)
            var coordinationError: NSError?
            var copyError: Error?
            NSFileCoordinator().coordinate(readingItemAt: url, options: [.withoutChanges], error: &coordinationError) { readableURL in
                do {
                    let isFolder = (try? readableURL.resourceValues(forKeys: [.isDirectoryKey]))?.isDirectory == true
                    if isFolder, readableURL.pathExtension.lowercased() != "rtfd" {
                        // An EPUB saved as a folder becomes the one file an EPUB is.
                        try Self.zipEPUBFolder(readableURL, to: destination)
                    } else {
                        try FileManager.default.copyItem(at: readableURL, to: destination)
                    }
                } catch {
                    copyError = error
                }
            }
            if let error = coordinationError ?? copyError { throw error }
            return destination
        } catch {
            throw BookImportError.unreadable("The file could not be opened (\(error.localizedDescription)).")
        }
    }

    static let stagingPrefix = "Import-"

    /// A staged Kindle, Word, ODT, FB2 or RTFD file converted to EPUB (next to it, in its
    /// staging folder); any other file as it is.
    static func convertedIfNeeded(_ staged: URL) throws -> URL {
        guard EPUBConverter.needsConversion(staged) else { return staged }
        do {
            return try EPUBConverter.convert(staged, into: staged.deletingLastPathComponent().appendingPathComponent("EPUB", isDirectory: true))
        } catch let error as BookImportError {
            if case let .unreadable(detail) = error {
                throw BookImportError.unreadable("It could not be converted to EPUB: \(detail)")
            }
            throw BookImportError.unreadable("It could not be converted to EPUB: \(error.errorDescription ?? error.localizedDescription)")
        }
    }

    /// How long a file still in iCloud may take to download before its import gives up, so
    /// one file that does not arrive does not hold up the files after it.
    static let iCloudDownloadLimit: TimeInterval = 300

    /// Waits until a file kept in iCloud is on the device. Returns at once for other files.
    static func waitForICloudDownload(_ url: URL, now: () -> Date = Date.init) throws {
        let manager = FileManager.default
        guard manager.isUbiquitousItem(at: url) else { return }
        let deadline = now().addingTimeInterval(iCloudDownloadLimit)
        var askedToDownload = false
        while true {
            var fresh = url
            fresh.removeAllCachedResourceValues()
            let values = try? fresh.resourceValues(forKeys: [.ubiquitousItemDownloadingStatusKey, .ubiquitousItemDownloadingErrorKey])
            let status = values?.ubiquitousItemDownloadingStatus
            if status == .current || status == .downloaded { return }
            // No download status to read, but the file is here: let the read go ahead.
            if status == nil && manager.fileExists(atPath: url.path) { return }
            if let error = values?.ubiquitousItemDownloadingError {
                throw BookImportError.unreadable("iCloud could not download it (\(error.localizedDescription)).")
            }
            if !askedToDownload {
                try? manager.startDownloadingUbiquitousItem(at: url)
                askedToDownload = true
            }
            if now() >= deadline {
                throw BookImportError.unreadable("It is still downloading from iCloud. Download it in the Files app (tap it once), then add it again.")
            }
            Thread.sleep(forTimeInterval: 0.5)
        }
    }

    /// Zips an EPUB saved as a folder into an EPUB file: "mimetype" first and stored, as the
    /// EPUB format asks, then every other visible file.
    static func zipEPUBFolder(_ folder: URL, to destination: URL) throws {
        let archive = try Archive(url: destination, accessMode: .create, pathEncoding: nil)
        let mimetype = folder.appendingPathComponent("mimetype")
        if FileManager.default.fileExists(atPath: mimetype.path) {
            try archive.addEntry(with: "mimetype", relativeTo: folder, compressionMethod: .none)
        }
        let base = folder.standardizedFileURL.resolvingSymlinksInPath().pathComponents
        guard let enumerator = FileManager.default.enumerator(
            at: folder,
            includingPropertiesForKeys: [.isRegularFileKey],
            options: [.skipsHiddenFiles]
        ) else { return }
        var paths: [String] = []
        for case let url as URL in enumerator {
            guard (try? url.resourceValues(forKeys: [.isRegularFileKey]))?.isRegularFile == true else { continue }
            let parts = url.standardizedFileURL.resolvingSymlinksInPath().pathComponents
            guard parts.count > base.count, Array(parts.prefix(base.count)) == base else { continue }
            let path = parts.dropFirst(base.count).joined(separator: "/")
            if path != "mimetype" { paths.append(path) }
        }
        for path in paths.sorted() {
            try archive.addEntry(with: path, relativeTo: folder, compressionMethod: .deflate)
        }
    }

    static func cleanUp(_ stagedFile: URL) {
        try? FileManager.default.removeItem(at: stagedFile.deletingLastPathComponent())
    }

    /// Where iOS puts copies of files that other apps send with "Open in".
    static var inboxDirectory: URL {
        URL.documentsDirectory.appendingPathComponent("Inbox", isDirectory: true)
    }

    static func isInboxCopy(_ url: URL) -> Bool {
        guard url.isFileURL else { return false }
        let inbox = inboxDirectory.resolvingSymlinksInPath().standardizedFileURL.path + "/"
        return url.resolvingSymlinksInPath().standardizedFileURL.path.hasPrefix(inbox)
    }

    static func removeIfInboxCopy(_ url: URL) {
        guard isInboxCopy(url) else { return }
        try? FileManager.default.removeItem(at: url)
    }

    /// Removes staging folders left by an import that was cut short, and Inbox copies older
    /// than `inboxAge`. Recent Inbox files are kept: one may be the file the app was just
    /// launched to open.
    static func removeLeftovers(inboxAge: TimeInterval = 24 * 60 * 60, now: Date = .now) {
        let manager = FileManager.default
        let temporary = manager.temporaryDirectory
        if let items = try? manager.contentsOfDirectory(at: temporary, includingPropertiesForKeys: nil) {
            for item in items where item.lastPathComponent.hasPrefix(stagingPrefix) {
                try? manager.removeItem(at: item)
            }
        }
        let keys: [URLResourceKey] = [.contentModificationDateKey]
        if let items = try? manager.contentsOfDirectory(at: inboxDirectory, includingPropertiesForKeys: keys) {
            for item in items {
                let modified = (try? item.resourceValues(forKeys: Set(keys)))?.contentModificationDate ?? .distantPast
                if now.timeIntervalSince(modified) > inboxAge {
                    try? manager.removeItem(at: item)
                }
            }
        }
    }
}

/// Lets a progress value through when it moved by at least a percent (or reached the end).
final class ProgressThrottle: @unchecked Sendable {
    private let lock = NSLock()
    private var last = -1.0

    func shouldSend(_ value: Double) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        guard value >= 1 || value - last >= 0.01 || value < last else { return false }
        last = value
        return true
    }
}
