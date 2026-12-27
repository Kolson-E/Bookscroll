import SwiftData
import XCTest
@testable import Bookscroll

/// Text anchors, Replace File and backups.
@MainActor
final class ReadingStateTests: XCTestCase {
    private var folder: URL!

    /// "First paragraph here." 0–21, "The second paragraph…" from 23, "special phrase" 50–64.
    private let versionOne = "First paragraph here.\n\nThe second paragraph has a special phrase in it.\n\nThird paragraph is the end."
    /// A new paragraph in front moves everything by 26: the second paragraph starts at 49.
    private let versionTwo = "A new opening paragraph.\n\nFirst paragraph here.\n\nThe second paragraph has a special phrase in it.\n\nThird paragraph is the end."

    override func setUpWithError() throws {
        folder = try Fixtures.temporaryDirectory()
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: folder)
    }

    private func write(_ text: String, name: String) throws -> URL {
        let url = folder.appendingPathComponent(name)
        try Data(text.utf8).write(to: url)
        return url
    }

    // MARK: Anchors

    func testAnchorsFindTheSameWordsInChangedText() {
        let one = versionOne as NSString
        let two = versionTwo as NSString
        let place = TextAnchoring.anchor(at: 23, in: one)
        XCTAssertEqual(place.text, "The second paragraph has a special phrase in it.")
        XCTAssertEqual(TextAnchoring.locate(place, in: one), 23, "Same text: same offset")
        XCTAssertEqual(TextAnchoring.locate(place, in: two), 49)
        XCTAssertEqual(TextAnchoring.locate(TextAnchoring.anchor(at: 50, in: one), in: two), 76)

        // Text that is gone: the same fraction of the book.
        let lost = TextAnchor(offset: 50, total: 100, text: "words that are nowhere in the new text at all")
        XCTAssertEqual(TextAnchoring.locate(lost, in: two), two.length / 2)
        XCTAssertEqual(TextAnchoring.locate(lost, in: ""), 0)

        // Several matches: the one nearest the same fraction.
        let repeated = (Array(repeating: "Same words again here.", count: 10).joined(separator: "\n\n")) as NSString
        let late = TextAnchor(offset: 200, total: repeated.length, text: "Same words again here.")
        let found = TextAnchoring.locate(late, in: ("X" + (repeated as String)) as NSString)
        XCTAssertEqual(found, 1 + 192, "The match at 192 is nearest to 200")
    }

    func testAnchorAtTheEndAndInsideEmoji() {
        let text = "Ends with \u{1F600}" as NSString
        let anchor = TextAnchoring.anchor(at: text.length - 1, in: text)
        XCTAssertEqual(anchor.text, "\u{1F600}", "A composed character is never cut")
        XCTAssertEqual(TextAnchoring.anchor(at: 999, in: text).offset, text.length)
    }

    // MARK: Replace File

    func testReplacingAFileKeepsPlaceMarksDetailsAndShelves() async throws {
        let container = try Fixtures.makeContainer()
        let oldID = try BookImporter.importBook(at: try write(versionOne, name: "Short.txt"), into: container)
        let app = AppModel(container: container)
        app.store.setPosition(bookID: oldID, offset: 23)
        app.store.addMark(kind: .highlight, bookID: oldID, charStart: 50, charEnd: 64)
        app.setFinished(true, bookID: oldID)
        app.editDetails(bookID: oldID, title: "My Short Book", author: "Ada Example")
        let shelfID = try XCTUnwrap(app.shelves.create(name: "Favourites", bookIDs: [oldID]))
        app.store.save()

        let finished = expectation(description: "replaced")
        app.importer.onQueueFinished = { finished.fulfill() }
        app.replaceFile(of: oldID, with: try write(versionTwo, name: "Short v2.txt"))
        XCTAssertEqual(app.selectedTab, .library)
        await fulfillment(of: [finished], timeout: 60)
        XCTAssertTrue(app.importer.jobs.isEmpty, "\(app.importer.jobs)")

        let books = app.store.allBooks()
        XCTAssertEqual(books.count, 1, "The old version is gone")
        let book = try XCTUnwrap(books.first)
        XCTAssertNotEqual(book.id, oldID)
        XCTAssertEqual(book.title, "My Short Book")
        XCTAssertEqual(book.author, "Ada Example")
        XCTAssertEqual(book.sourceFileName, "Short v2.txt")
        XCTAssertEqual(book.positionOffset, 49)
        XCTAssertNotNil(book.finishedAt)
        let marks = app.store.allMarks().filter { $0.bookID == book.id }
        XCTAssertEqual(marks.map { [$0.charStart, $0.charEnd] }, [[76, 90]])
        XCTAssertEqual(app.shelves.shelf(id: shelfID)?.bookIDs, [book.id])
    }

    /// Ends when the queue is empty and the book's file has been replaced or refused.
    private func replace(_ id: UUID, with url: URL, in app: AppModel, meanwhile: () -> Void = {}) async {
        let finished = expectation(description: "queue finished")
        app.importer.onQueueFinished = { finished.fulfill() }
        app.replaceFile(of: id, with: url)
        meanwhile()
        await fulfillment(of: [finished], timeout: 60)
    }

    func testWhatTheReaderDoesDuringTheImportIsKept() async throws {
        let container = try Fixtures.makeContainer()
        let oldID = try BookImporter.importBook(at: try write(versionOne, name: "Short.txt"), into: container)
        let app = AppModel(container: container)
        let early = try XCTUnwrap(app.store.addMark(kind: .bookmark, bookID: oldID, charStart: 0, charEnd: 21))

        // The import has read the file and stored the new book, and has not swapped them yet.
        let swap = try XCTUnwrap(app.importer.onReplacementStored)
        app.importer.onReplacementStored = { old, new, name in
            XCTAssertEqual(app.store.allBooks().map(\.id), [oldID], "The new book is hidden until it replaces the old one")
            app.store.addMark(kind: .highlight, bookID: oldID, charStart: 50, charEnd: 64)
            app.store.deleteMarks(ids: [early.id])
            app.store.setPosition(bookID: oldID, offset: 23)
            try await swap(old, new, name)
        }
        await replace(oldID, with: try write(versionTwo, name: "Short v2.txt"), in: app)

        let book = try XCTUnwrap(app.store.allBooks().first)
        XCTAssertEqual(app.store.allBooks().count, 1)
        XCTAssertNotEqual(book.id, oldID)
        XCTAssertEqual(book.positionOffset, 49, "The place reached during the import")
        XCTAssertEqual(app.store.allMarks().map { [$0.charStart, $0.charEnd] }, [[76, 90]],
                       "The new highlight is there and the deleted bookmark is not")
        XCTAssertTrue(app.replacementPrompts.isEmpty, "The same book is not asked about")
    }

    /// The library is read again while the old book's rows go in the background.
    func testABookBeingDeletedNeverComesBackWhileTheLibraryReloads() async throws {
        let container = try Fixtures.makeContainer()
        let app = AppModel(container: container)
        let kept = try Fixtures.writeBook(title: "Kept", paragraphs: 20, into: ModelContext(container))
        for round in 0 ..< 20 {
            let gone = try Fixtures.writeBook(title: "Gone \(round)", paragraphs: 60, seed: round + 2, into: ModelContext(container))
            app.libraryDidChange()
            app.store.addMark(kind: .highlight, bookID: gone, charStart: 0, charEnd: 20)
            app.store.setPosition(bookID: gone, offset: 40)
            let deletion = try XCTUnwrap(app.deleteBook(id: gone))
            var done = false
            Task { await deletion.value; done = true }
            while !done {
                app.store.invalidateBooks()
                XCTAssertEqual(app.store.allBooks().map(\.id), [kept])
                XCTAssertTrue(app.store.allMarks().isEmpty)
                await Task.yield()
            }
            XCTAssertEqual(try ModelContext(container).fetchCount(FetchDescriptor<Book>()), 1)
        }
    }

    private let otherBook = "Whales sleep upright in the deep.\n\nTheir songs cross whole oceans at night.\n\nSailors once took them for islands."

    func testADifferentBookIsAskedAboutAndCancelKeepsTheOldOne() async throws {
        let container = try Fixtures.makeContainer()
        let oldID = try BookImporter.importBook(at: try write(versionOne, name: "Short.txt"), into: container)
        let app = AppModel(container: container)
        app.store.setPosition(bookID: oldID, offset: 23)
        app.store.addMark(kind: .highlight, bookID: oldID, charStart: 50, charEnd: 64)
        await replace(oldID, with: try write(otherBook, name: "Whales.txt"), in: app)

        let prompt = try XCTUnwrap(app.replacementPrompts.first)
        XCTAssertEqual(prompt.oldID, oldID)
        XCTAssertEqual(prompt.bookTitle, "Short")
        XCTAssertTrue(app.importer.jobs.isEmpty)
        XCTAssertEqual(app.store.allBooks().map(\.id), [oldID])

        await app.answerReplacement(prompt, replace: false)?.value
        XCTAssertTrue(app.replacementPrompts.isEmpty)
        let books = try ModelContext(container).fetch(FetchDescriptor<Book>())
        XCTAssertEqual(books.map(\.id), [oldID], "The new copy is gone")
        XCTAssertEqual(books.first?.positionOffset, 23)
        XCTAssertEqual(app.store.allMarks().map { [$0.charStart, $0.charEnd] }, [[50, 64]])
        XCTAssertNil(app.errorMessage)
        XCTAssertNil(app.answerReplacement(prompt, replace: true), "One answer counts")
    }

    func testADifferentBookReplacesTheOldOneWhenConfirmed() async throws {
        let container = try Fixtures.makeContainer()
        let oldID = try BookImporter.importBook(at: try write(versionOne, name: "Short.txt"), into: container)
        let app = AppModel(container: container)
        let shelfID = try XCTUnwrap(app.shelves.create(name: "Favourites", bookIDs: [oldID]))
        await replace(oldID, with: try write(otherBook, name: "Whales.txt"), in: app)
        let prompt = try XCTUnwrap(app.replacementPrompts.first)
        // Highlighted while the question waits.
        app.store.addMark(kind: .highlight, bookID: oldID, charStart: 50, charEnd: 64)

        await app.answerReplacement(prompt, replace: true)?.value
        XCTAssertNil(app.errorMessage)
        XCTAssertEqual(app.store.allBooks().map(\.id), [prompt.newID])
        XCTAssertEqual(try ModelContext(container).fetch(FetchDescriptor<Book>()).map(\.id), [prompt.newID], "The old rows are gone")
        XCTAssertEqual(app.store.book(id: prompt.newID)?.title, "Short", "The details stay")
        XCTAssertEqual(app.store.allMarks().map(\.bookID), [prompt.newID])
        XCTAssertEqual(app.shelves.shelf(id: shelfID)?.bookIDs, [prompt.newID])
    }

    /// One book mode shows the book that is replaced: it goes on with the new one.
    func testOneBookModeStaysOnAReplacedBook() async throws {
        let container = try Fixtures.makeContainer()
        let oldID = try BookImporter.importBook(at: try write(versionOne, name: "Short.txt"), into: container)
        let app = AppModel(container: container)
        app.feed.configure(style: .paragraph, mode: .single(oldID))
        await replace(oldID, with: try write(otherBook, name: "Whales.txt"), in: app)
        let prompt = try XCTUnwrap(app.replacementPrompts.first)
        await app.answerReplacement(prompt, replace: true)?.value
        XCTAssertEqual(app.feed.mode, .single(prompt.newID))
        XCTAssertEqual(Set(app.feed.posts.map(\.bookID)), [prompt.newID])
    }

    func testClosingTheAppBeforeTheAnswerKeepsTheOldBook() async throws {
        let container = try Fixtures.makeContainer()
        let oldID = try BookImporter.importBook(at: try write(versionOne, name: "Short.txt"), into: container)
        let app = AppModel(container: container)
        await replace(oldID, with: try write(otherBook, name: "Whales.txt"), in: app)
        XCTAssertEqual(app.replacementPrompts.count, 1)

        let relaunched = AppModel(container: container)
        for deletion in relaunched.resumedDeletions { await deletion.value }
        XCTAssertEqual(try ModelContext(container).fetch(FetchDescriptor<Book>()).map(\.id), [oldID])
    }

    func testABookDeletedDuringTheImportIsNotBroughtBack() async throws {
        let container = try Fixtures.makeContainer()
        let oldID = try BookImporter.importBook(at: try write(versionOne, name: "Short.txt"), into: container)
        let app = AppModel(container: container)
        let swap = try XCTUnwrap(app.importer.onReplacementStored)
        app.importer.onReplacementStored = { old, new, name in
            await app.deleteBook(id: oldID)?.value
            try await swap(old, new, name)
        }
        await replace(oldID, with: try write(versionTwo, name: "Short v2.txt"), in: app)
        XCTAssertEqual(app.importer.jobs.map(\.isFailed), [true], "The Library says why")
        XCTAssertTrue(app.store.allBooks().isEmpty)
    }

    func testComparingTheTextOfTwoFiles() {
        func text(_ seed: Int) -> String {
            (0 ..< 400).map { "Line \($0 * seed) of book \(seed) has its own words." }.joined(separator: "\n\n")
        }
        let book = text(3)
        XCTAssertEqual(BookComparison.sharedText(old: book, new: book), 1)
        XCTAssertTrue(BookComparison.looksLikeTheSameBook(old: book, new: "A new foreword.\n\n" + book), "Moved text")
        XCTAssertTrue(BookComparison.looksLikeTheSameBook(old: book, new: String(book.prefix(book.count / 2))), "Half the book")
        XCTAssertFalse(BookComparison.looksLikeTheSameBook(old: versionOne, new: otherBook))
        XCTAssertFalse(BookComparison.looksLikeTheSameBook(old: book, new: otherBook))
        XCTAssertFalse(BookComparison.looksLikeTheSameBook(old: "", new: book), "An unreadable old text cannot be compared")
    }

    func testAReplacementIsNotADuplicateOfTheBookItReplaces() throws {
        let container = try Fixtures.makeContainer()
        let url = try write(versionOne, name: "Short.txt")
        let oldID = try BookImporter.importBook(at: url, into: container)
        XCTAssertThrowsError(try BookImporter.importBook(at: url, into: container))
        XCTAssertNoThrow(try BookImporter.importBook(at: url, into: container, replacing: oldID))
    }

    // MARK: Backup

    func testBackupAndRestore() async throws {
        let container = try Fixtures.makeContainer()
        let id = try BookImporter.importBook(at: try write(versionOne, name: "Short.txt"), into: container)
        let app = AppModel(container: container)
        app.store.setPosition(bookID: id, offset: 23)
        app.store.addMark(kind: .bookmark, bookID: id, charStart: 23, charEnd: 73, color: .blue)
        app.setFinished(true, bookID: id)
        app.setHiddenFromMix(true, bookID: id)
        app.shelves.create(name: "Favourites", bookIDs: [id])
        app.store.save()

        let data = try await app.makeBackup(now: Date(timeIntervalSince1970: 1_800_000_000))
        let backup = try LibraryBackup.decode(data)
        XCTAssertEqual(backup.version, 1)
        XCTAssertEqual(backup.books.map(\.title), ["Short"])
        XCTAssertEqual(backup.books.first?.marks.count, 1)
        XCTAssertEqual(backup.shelves, [LibraryBackup.ShelfBackup(name: "Favourites", books: [0])])

        XCTAssertEqual(backup.stats, app.stats.days)

        // Lose the state, then restore it.
        app.store.setPosition(bookID: id, offset: 0)
        app.setFinished(false, bookID: id)
        app.setHiddenFromMix(false, bookID: id)
        app.store.deleteMarks(ids: app.store.allMarks().map(\.id))
        for shelf in app.shelves.shelves { app.shelves.delete(shelf.id) }

        var withMissing = backup
        var gone = backup.books[0]
        gone.title = "Gone Book"
        gone.totalCharacters = 5
        withMissing.books.append(gone)
        let summary = try await app.restore(withMissing)
        XCTAssertEqual(summary, RestoreSummary(restored: 1, missing: ["Gone Book"], shelves: 1))
        XCTAssertEqual(summary.message, "1 book restored. 1 shelf restored. Not in your library: \u{201C}Gone Book\u{201D}. Import them, then restore again.")

        let book = try XCTUnwrap(app.store.book(id: id))
        XCTAssertEqual(book.positionOffset, 23)
        XCTAssertNotNil(book.finishedAt)
        XCTAssertTrue(book.hiddenFromMix)
        XCTAssertEqual(app.store.allMarks().map { [$0.charStart, $0.charEnd] }, [[23, 73]])
        XCTAssertEqual(app.store.allMarks().map(\.color), [.blue], "The bookmark colour is in the backup")
        XCTAssertEqual(app.shelves.shelves.map(\.name), ["Favourites"])
        XCTAssertEqual(app.shelves.shelves.first?.bookIDs, [id])

        // A second restore adds no copies.
        _ = try await app.restore(backup)
        XCTAssertEqual(app.store.allMarks().count, 1)
        XCTAssertEqual(app.shelves.shelves.count, 1)
        XCTAssertEqual(app.shelves.shelves.first?.bookIDs, [id])
    }

    /// The app says "Import them, then restore again": the second restore keeps what was read in
    /// between.
    func testASecondRestoreKeepsAPlaceReadAfterTheBackup() async throws {
        let container = try Fixtures.makeContainer()
        let id = try BookImporter.importBook(at: try write(versionOne, name: "Short.txt"), into: container)
        let app = AppModel(container: container)
        app.store.setPosition(bookID: id, offset: 23)
        let book = try XCTUnwrap(app.store.book(id: id))
        book.lastReadAt = Date(timeIntervalSinceNow: -3600)
        app.store.save()
        let data = try await app.makeBackup()
        let backup = try LibraryBackup.decode(data)

        // Not read since: the backup's place.
        _ = try await app.restore(backup)
        XCTAssertEqual(book.positionOffset, 23)
        // Read on, then restored again.
        app.store.setPosition(bookID: id, offset: 60)
        app.setFinished(true, bookID: id)
        _ = try await app.restore(backup)
        XCTAssertEqual(book.positionOffset, 60)
        XCTAssertNotNil(book.finishedAt)
    }

    /// Another book of the same format and length does not get the state of a book that is gone.
    func testABackupIsNotPutOnAnotherBookOfTheSameLength() async throws {
        let container = try Fixtures.makeContainer()
        let id = try BookImporter.importBook(at: try write(versionOne, name: "Short.txt"), into: container)
        let app = AppModel(container: container)
        app.store.setPosition(bookID: id, offset: 23)
        app.store.save()
        let data = try await app.makeBackup()
        var backup = try LibraryBackup.decode(data)
        app.store.setPosition(bookID: id, offset: 0)

        backup.books[0].title = "Another Book"
        backup.books[0].position.text = "These words are in another book."
        var summary = try await app.restore(backup)
        XCTAssertEqual(summary.missing, ["Another Book"])
        XCTAssertEqual(app.store.book(id: id)?.positionOffset, 0)

        // The same words under another title: the reader edited the title.
        backup = try LibraryBackup.decode(data)
        backup.books[0].title = "Edited"
        summary = try await app.restore(backup)
        XCTAssertEqual(summary.restored, 1)
        XCTAssertEqual(app.store.book(id: id)?.positionOffset, 23)
    }

    /// Any number in a damaged backup file gives a place inside the book.
    func testDamagedNumbersInABackupAreSafe() {
        let text = String(repeating: "Some words here. ", count: 20) as NSString
        for offset in [-1, .min, .max, 5] {
            for total in [-1, 0, 1, .max] {
                let place = TextAnchoring.locate(TextAnchor(offset: offset, total: total, text: "Not in the book"), in: text)
                XCTAssertTrue((0...text.length).contains(place), "\(offset) of \(total)")
                let known = TextAnchoring.locate(TextAnchor(offset: offset, total: total, text: "words"), in: text)
                XCTAssertTrue((0...text.length).contains(known))
            }
        }
        let mark = MarkState(kind: "highlight", start: TextAnchor(offset: .max, total: 1, text: ""), length: .max, createdAt: .now)
        let state = BookState(
            title: "", author: "", format: "text", totalCharacters: 0, position: mark.start, finishedAt: nil, lastReadAt: nil,
            addedAt: .now, hiddenFromMix: false, snoozedUntil: nil, feedWeight: 1, showsCover: true, photo: nil, marks: [mark]
        )
        let resolved = ReadingStateIO.resolve(state, in: text)
        XCTAssertEqual(resolved.position, text.length - 1)
        XCTAssertEqual(resolved.marks.map { [$0.start, $0.end] }, [[text.length - 1, text.length]])
    }

    func testBackupMatchingRules() {
        func state(_ title: String, _ author: String, _ format: String, _ total: Int) -> BookState {
            BookState(
                title: title, author: author, format: format, totalCharacters: total,
                position: TextAnchor(offset: 0, total: total, text: ""), finishedAt: nil, lastReadAt: nil,
                addedAt: .now, hiddenFromMix: false, snoozedUntil: nil, feedWeight: 1, showsCover: true,
                photo: nil, marks: []
            )
        }
        let a = UUID(), b = UUID(), c = UUID()
        let library = [
            LibraryBackup.LibraryBook(id: a, title: "Harbour", author: "Ada", format: "epub", totalCharacters: 100),
            LibraryBackup.LibraryBook(id: b, title: "Harbour", author: "Ada", format: "epub", totalCharacters: 120),
            LibraryBackup.LibraryBook(id: c, title: "Original Name", author: "Ben", format: "pdf", totalCharacters: 500),
        ]
        let matches = LibraryBackup.match([
            state("Harbour", "Ada", "epub", 120),     // exact: b
            state("Harbour", "Ada", "epub", 999),     // title and author: a (b is taken)
            state("Renamed", "Someone", "pdf", 500),  // format and length: c
            state("Missing", "Nobody", "epub", 1),
        ], to: library)
        XCTAssertEqual(matches, [b, a, c, nil])
    }

    func testBackupFileErrors() {
        XCTAssertThrowsError(try LibraryBackup.decode(Data("not json".utf8))) {
            XCTAssertEqual($0 as? BackupError, .notABackup)
        }
        let newer = Data(#"{"version": 99, "createdAt": "2026-01-01T00:00:00Z", "books": [], "shelves": []}"#.utf8)
        XCTAssertThrowsError(try LibraryBackup.decode(newer)) {
            XCTAssertEqual($0 as? BackupError, .newerVersion)
        }
        XCTAssertEqual(LibraryBackup.fileName(for: Date(timeIntervalSince1970: 1_800_000_000)), "Bookscroll Backup 2027-01-15.json")
        XCTAssertEqual(RestoreSummary(restored: 2, missing: [], shelves: 0).message, "2 books restored.")
    }
}
