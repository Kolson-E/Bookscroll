import SwiftData
import XCTest
@testable import Bookscroll

/// Folder import and the synced folder.
@MainActor
final class FolderSyncTests: XCTestCase {
    private var folder: URL!
    private var defaults: UserDefaults!
    private var suiteName: String!

    override func setUpWithError() throws {
        folder = try Fixtures.temporaryDirectory()
        suiteName = "FolderSyncTests-\(UUID().uuidString)"
        defaults = UserDefaults(suiteName: suiteName)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: folder)
        defaults.removePersistentDomain(forName: suiteName)
    }

    @discardableResult
    private func file(_ path: String, _ text: String = "Some text.\n\nMore text.\n\nThe end.") throws -> URL {
        let url = folder.appendingPathComponent(path)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(text.utf8).write(to: url)
        return url
    }

    private func names(_ urls: [URL]) -> [String] {
        urls.map { FolderScan.relativePath(of: $0, in: folder) }
    }

    // MARK: Scan

    func testABackgroundSyncQueuesOnlyNewFiles() async throws {
        try file("one.txt")
        let sync = FolderSync(defaults: defaults)
        var queued: [String] = []
        sync.enqueue = { urls, _ in queued += self.names(urls) }
        let chosen = expectation(description: "first sync")
        sync.choose(folder) { _ in chosen.fulfill() }
        await fulfillment(of: [chosen], timeout: 30)
        try file("two.txt")
        let again = expectation(description: "second sync")
        var count = -1
        sync.syncInBackground { count = $0; again.fulfill() }
        await fulfillment(of: [again], timeout: 30)
        XCTAssertEqual(count, 1)
        XCTAssertEqual(queued, ["one.txt", "two.txt"])
    }

    func testScanFindsBookFilesInSubfoldersAndSkipsTheRest() throws {
        try file("a.epub")
        try file("Novels/b.txt")
        try file("Novels/Deep/c.MD")
        try file("notes.docx")
        try file("photo.jpg")
        try file(".hidden.txt")
        try file(".git/config.txt")
        try file(".Remote Book.epub.icloud")
        XCTAssertEqual(names(FolderScan.bookFiles(in: folder)), ["a.epub", "Novels/b.txt", "Novels/Deep/c.MD"])
        let contents = FolderScan.contents(of: folder, includingNotDownloaded: false)
        XCTAssertEqual(names(contents.others), ["photo.jpg"], "Files in other formats are listed, hidden files are not")
        XCTAssertEqual(names(contents.convertible.map(\.url)), ["notes.docx"], "A Word file can be converted to EPUB")
        XCTAssertEqual(names(FolderScan.bookFiles(in: folder, includingConvertible: true)),
                       ["a.epub", "notes.docx", "Novels/b.txt", "Novels/Deep/c.MD"])
    }

    func testICloudPlaceholderNames() {
        XCTAssertEqual(FolderScan.iCloudPlaceholderTarget(".Book.epub.icloud"), "Book.epub")
        XCTAssertNil(FolderScan.iCloudPlaceholderTarget("Book.epub"))
        XCTAssertNil(FolderScan.iCloudPlaceholderTarget(".icloud"))
        XCTAssertNil(FolderScan.iCloudPlaceholderTarget("..icloud"))
    }

    // MARK: Sync

    func testSyncQueuesEachNewFileOnceAndRemembersTheFolder() async throws {
        try file("one.txt")
        try file("Sub/two.txt")
        let sync = FolderSync(defaults: defaults)
        XCTAssertFalse(sync.isOn)
        var queued: [[String]] = []
        sync.enqueue = { urls, scope in
            XCTAssertEqual(scope.standardizedFileURL.resolvingSymlinksInPath(), self.folder.standardizedFileURL.resolvingSymlinksInPath())
            queued.append(self.names(urls))
            for url in urls { sync.importEnded(url, isInLibrary: true) }
        }

        let chosen = expectation(description: "first sync")
        sync.choose(folder) { _ in chosen.fulfill() }
        XCTAssertTrue(sync.isOn)
        await fulfillment(of: [chosen], timeout: 30)
        XCTAssertEqual(sync.folderName, folder.lastPathComponent)
        XCTAssertEqual(queued, [["one.txt", "Sub/two.txt"]])
        XCTAssertEqual(sync.lastSyncCount, 2)
        XCTAssertNotNil(sync.lastSync)

        XCTAssertEqual(sync.sync(), 0, "Nothing new")
        try file("three.txt")
        XCTAssertEqual(sync.sync(), 1)
        XCTAssertEqual(queued.last, ["three.txt"])

        // A new FolderSync (the next launch) reads the folder and the files it has seen.
        let next = FolderSync(defaults: defaults)
        var nextQueued: [URL] = []
        next.enqueue = { urls, _ in
            nextQueued += urls
            for url in urls { next.importEnded(url, isInLibrary: true) }
        }
        XCTAssertTrue(next.isOn)
        XCTAssertEqual(next.folderName, folder.lastPathComponent)
        XCTAssertEqual(next.sync(), 0)
        try file("four.txt")
        XCTAssertEqual(next.sync(), 1)
        XCTAssertEqual(names(nextQueued), ["four.txt"])

        next.stop()
        XCTAssertFalse(next.isOn)
        XCTAssertNil(next.folderName)
        XCTAssertEqual(next.sync(), 0)
        for key in FolderSync.Key.all {
            XCTAssertNil(defaults.object(forKey: key), key)
        }
    }

    /// The app stops after the first of three files: the next launch imports the other two. A
    /// file that failed or was declined waits for Sync Now.
    func testASyncCutShortGoesOnAtTheNextLaunch() async throws {
        try file("one.txt")
        try file("three.txt")
        try file("two.txt")
        let sync = FolderSync(defaults: defaults)
        sync.enqueue = { urls, _ in
            sync.importStarted(urls[0])
            sync.importEnded(urls[0], isInLibrary: true)
            sync.importStarted(urls[1])
        }
        let chosen = expectation(description: "first sync")
        sync.choose(folder) { _ in chosen.fulfill() }
        await fulfillment(of: [chosen], timeout: 30)
        XCTAssertEqual(sync.sync(), 0, "The files in the queue are not queued again")

        let next = FolderSync(defaults: defaults)
        var queued: [String] = []
        next.enqueue = { urls, _ in
            queued += self.names(urls)
            for url in urls {
                next.importStarted(url)
                next.importEnded(url, isInLibrary: url.lastPathComponent == "two.txt")
            }
        }
        XCTAssertEqual(next.sync(), 2)
        XCTAssertEqual(queued, ["three.txt", "two.txt"])
        XCTAssertEqual(next.waitingCount, 1)
        XCTAssertEqual(next.sync(), 0)

        let later = FolderSync(defaults: defaults)
        later.enqueue = { urls, _ in queued += self.names(urls) }
        XCTAssertEqual(later.sync(), 0, "The app does not try the failed file again by itself")
        let again = expectation(description: "Sync Now")
        later.syncNow { count in
            XCTAssertEqual(count, 1)
            again.fulfill()
        }
        await fulfillment(of: [again], timeout: 30)
        XCTAssertEqual(queued.last, "three.txt")
    }

    /// A file that stops the app each time is left out after two tries.
    func testAFileThatStopsTheAppIsNotTriedForEver() async throws {
        try file("bad.txt")
        let first = FolderSync(defaults: defaults)
        first.enqueue = { urls, _ in first.importStarted(urls[0]) }
        let chosen = expectation(description: "first sync")
        first.choose(folder) { _ in chosen.fulfill() }
        await fulfillment(of: [chosen], timeout: 30)
        let second = FolderSync(defaults: defaults)
        second.enqueue = { urls, _ in second.importStarted(urls[0]) }
        XCTAssertEqual(second.sync(), 1)
        let third = FolderSync(defaults: defaults)
        XCTAssertEqual(third.sync(), 0)
        XCTAssertEqual(third.waitingCount, 1)
    }

    func testAMissingFolderShowsAnError() async throws {
        let gone = folder.appendingPathComponent("Gone", isDirectory: true)
        try FileManager.default.createDirectory(at: gone, withIntermediateDirectories: true)
        let sync = FolderSync(defaults: defaults)
        let chosen = expectation(description: "first sync")
        sync.choose(gone) { _ in chosen.fulfill() }
        await fulfillment(of: [chosen], timeout: 30)
        XCTAssertNil(sync.errorMessage)
        try FileManager.default.removeItem(at: gone)
        XCTAssertEqual(sync.sync(), 0)
        XCTAssertNotNil(sync.errorMessage)
    }

    // MARK: App

    func testSyncedBooksImportAndDuplicatesAreSkippedQuietly() async throws {
        try EPUBFixture.write(to: folder.appendingPathComponent("harbour.epub"))
        try EPUBFixture.write(to: folder.appendingPathComponent("harbour copy.epub"))
        try file("notes.txt")
        let container = try Fixtures.makeContainer()
        let app = AppModel(container: container, folderSync: FolderSync(defaults: defaults))
        app.selectedTab = .settings
        let finished = expectation(description: "queue finished")
        app.importer.onQueueFinished = { finished.fulfill() }

        let chosen = expectation(description: "first sync")
        var queuedJobs = 0
        app.folderSync.choose(folder) { _ in
            queuedJobs = app.importer.jobs.count
            chosen.fulfill()
        }
        await fulfillment(of: [chosen], timeout: 30)
        XCTAssertEqual(queuedJobs, 3)
        XCTAssertEqual(app.selectedTab, .settings, "A sync does not change the tab")
        await fulfillment(of: [finished], timeout: 60)

        XCTAssertTrue(app.importer.jobs.isEmpty, "The duplicate leaves no error")
        let titles = try ModelContext(container).fetch(FetchDescriptor<Book>()).map(\.title).sorted()
        XCTAssertEqual(titles, ["The Harbour Tales", "notes"])
    }

    func testImportingAFolderImportsTheBooksInIt() async throws {
        try FileManager.default.createDirectory(at: folder.appendingPathComponent("Shelf"), withIntermediateDirectories: true)
        try EPUBFixture.write(to: folder.appendingPathComponent("Shelf/harbour.epub"))
        try file("Shelf/Sub/notes.txt")
        let container = try Fixtures.makeContainer()
        let app = AppModel(container: container, folderSync: FolderSync(defaults: defaults))
        let finished = expectation(description: "queue finished")
        app.importer.onQueueFinished = { finished.fulfill() }

        app.importFiles([folder.appendingPathComponent("Shelf", isDirectory: true)])
        XCTAssertEqual(app.selectedTab, .library)
        XCTAssertEqual(app.importer.jobs.map(\.fileName), ["harbour.epub", "notes.txt"])
        await fulfillment(of: [finished], timeout: 60)
        XCTAssertEqual(try ModelContext(container).fetchCount(FetchDescriptor<Book>()), 2)

        let empty = folder.appendingPathComponent("Empty", isDirectory: true)
        try FileManager.default.createDirectory(at: empty, withIntermediateDirectories: true)
        app.importFiles([empty])
        XCTAssertEqual(app.errorMessage, "The folder \u{201C}Empty\u{201D} has no EPUB, PDF, text, Markdown, HTML, RTF, Kindle or Word files.")
    }
}
