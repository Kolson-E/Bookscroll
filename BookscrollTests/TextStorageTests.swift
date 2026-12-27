import SwiftData
import XCTest
@testable import Bookscroll

/// Each book's text stored once, compressed, with posts as places in it; older books
/// converted only when every post is rebuilt byte for byte.
final class TextStorageTests: XCTestCase {
    private var folder: URL!
    private var savedDirectory: URL!
    private var defaults: UserDefaults!

    override func setUpWithError() throws {
        folder = try Fixtures.temporaryDirectory()
        savedDirectory = BookTextStore.directory
        BookTextStore.directory = folder.appendingPathComponent("BookText", isDirectory: true)
        defaults = UserDefaults(suiteName: "TextStorageTests-\(UUID().uuidString)")
    }

    override func tearDownWithError() throws {
        BookTextStore.directory = savedDirectory
        try? FileManager.default.removeItem(at: folder)
    }

    private func parsed(_ title: String, paragraphs: Int, seed: Int = 1) -> ParsedBook {
        ParsedBook(title: title, author: "Tester", format: .epub,
                   paragraphs: Fixtures.paragraphs(count: paragraphs, chapterEvery: 12, seed: seed),
                   passagesOnly: false, note: nil)
    }

    private func rows(_ bookID: UUID, in container: ModelContainer) throws -> [Segment] {
        try ModelContext(container).fetch(FetchDescriptor<Segment>(predicate: #Predicate { $0.bookID == bookID }, sortBy: [SortDescriptor(\.indexKey)]))
    }

    /// Every post as the feed and the reader see it.
    private func records(_ bookID: UUID, in container: ModelContainer) throws -> [SegmentRecord] {
        try rows(bookID, in: container).map(SegmentRecord.init)
    }

    private func expected(_ segmented: SegmentedBook) -> [String] {
        (segmented.paragraphs + segmented.passages).map(\.text)
    }

    // MARK: Import

    func testAnImportStoresTheTextOnceAndEveryPostReadsTheSame() throws {
        let container = try Fixtures.makeContainer()
        let book = parsed("Once", paragraphs: 900)
        let segmented = Segmenter.segment(book.paragraphs)
        let id = try BookWriter.write(parsed: book, segmented: segmented, into: ModelContext(container))

        XCTAssertTrue(try rows(id, in: container).allSatisfy { $0.text.isEmpty }, "The rows keep only their places")
        let texts = try records(id, in: container).map(\.text)
        XCTAssertEqual(texts.count, expected(segmented).count)
        XCTAssertTrue(zip(texts, expected(segmented)).allSatisfy { $0.utf8.elementsEqual($1.utf8) }, "Byte for byte")

        let stored = BookTextStore.totalSize()
        let copies = expected(segmented).reduce(0) { $0 + $1.utf8.count }
        print("DEBUG: text \(copies) bytes in rows before, \(stored) bytes stored once")
        XCTAssertLessThan(stored, copies / 4, "Once instead of twice, and compressed")

        let fullText = try ReadingStateIO.fullText(of: XCTUnwrap(ModelContext(container).fetch(FetchDescriptor<Book>()).first), in: ModelContext(container))
        XCTAssertEqual(fullText as String, segmented.normalizedText)
    }

    /// The text file of a book is gone: a backup keeps the places, nothing takes the empty text
    /// for the book's, and the same file brings the text back with the place and the marks.
    @MainActor
    func testMissingTextIsNamedAndTheSameFileBringsItBack() async throws {
        let container = try Fixtures.makeContainer()
        let book = parsed("Lost", paragraphs: 60)
        let segmented = Segmenter.segment(book.paragraphs)
        let id = try BookWriter.write(parsed: book, segmented: segmented, into: ModelContext(container))
        let app = AppModel(container: container)
        let start = segmented.paragraphs[20].charStart
        app.store.setPosition(bookID: id, offset: start)
        app.store.addMark(kind: .bookmark, bookID: id, charStart: start, charEnd: segmented.paragraphs[20].charEnd)
        app.store.save()

        BookTextStore.remove(bookID: id)
        XCTAssertThrowsError(try ReadingStateIO.fullText(bookID: id, container: container)) {
            XCTAssertEqual($0 as? BookImportError, .textMissing("Lost"))
        }
        let data = try await app.makeBackup()
        let backup = try LibraryBackup.decode(data)
        XCTAssertEqual(backup.books.first?.position, TextAnchor(offset: start, total: segmented.totalCharacters, text: ""))
        XCTAssertEqual(backup.books.first?.marks.first?.start.offset, start)
        app.feed.configure(style: .paragraph, mode: .single(id))
        XCTAssertEqual(app.feed.posts.first?.segment.text, "")

        let again = try BookWriter.write(parsed: book, segmented: segmented, into: ModelContext(container))
        XCTAssertEqual(again, id, "The same book, not a second one")
        app.libraryDidChange()
        XCTAssertEqual(app.store.allBooks().map(\.id), [id])
        XCTAssertEqual(app.store.book(id: id)?.positionOffset, start)
        XCTAssertEqual(app.store.allMarks().count, 1)
        XCTAssertEqual(app.feed.posts.first { $0.segment.charStart == start }?.segment.text, segmented.paragraphs[20].text)
        XCTAssertThrowsError(try BookWriter.write(parsed: book, segmented: segmented, into: ModelContext(container)), "Now it is a duplicate")
    }

    func testPartsEndAtParagraphStartsAndRangesCrossThem() throws {
        let book = parsed("Parts", paragraphs: 1200, seed: 4)
        let segmented = Segmenter.segment(book.paragraphs)
        let id = UUID()
        let starts = segmented.paragraphs.map(\.charStart)
        let manifest = try BookTextStore.write(text: segmented.normalizedText, paragraphStarts: starts, bookID: id)
        XCTAssertGreaterThan(manifest.chunks.count, 3)
        XCTAssertTrue(manifest.chunks.dropFirst().allSatisfy { Set(starts).contains($0.start) }, "Cut only where a paragraph starts")
        XCTAssertEqual(manifest.chunks.last?.end, (segmented.normalizedText as NSString).length)

        let full = segmented.normalizedText as NSString
        let boundary = manifest.chunks[1].start
        let store = BookTextStore()
        XCTAssertEqual(store.range(bookID: id, start: boundary - 50, end: boundary + 50),
                       full.substring(with: NSRange(location: boundary - 50, length: 100)), "Across two parts")
        XCTAssertEqual(store.fullText(bookID: id), segmented.normalizedText)
        XCTAssertNil(store.range(bookID: UUID(), start: 0, end: 10), "A book without stored text")
    }

    func testAPostWhoseTextCannotBeRebuiltKeepsItsText() throws {
        let book = parsed("Odd", paragraphs: 30)
        let segmented = Segmenter.segment(book.paragraphs)
        var posts: [TextStorage.Post] = segmented.paragraphs.map { ($0.style, $0.charStart, $0.charEnd, $0.text) }
        posts[3].text += " (edited)"
        let id = UUID()
        XCTAssertFalse(TextStorage.storeOnce(text: segmented.normalizedText, paragraphStarts: posts.map { $0.start }, posts: posts, bookID: id))
        XCTAssertFalse(FileManager.default.fileExists(atPath: BookTextStore.folder(bookID: id).path), "Nothing left behind")
    }

    // MARK: Converting older books

    func testOlderBooksAreConvertedByteForByte() throws {
        let container = try Fixtures.makeContainer()
        let book = parsed("Older", paragraphs: 700, seed: 2)
        let segmented = Segmenter.segment(book.paragraphs)
        let id = try BookWriter.write(parsed: book, segmented: segmented, into: ModelContext(container), storesTextOnce: false)
        let before = try records(id, in: container)
        XCTAssertTrue(try rows(id, in: container).allSatisfy { !$0.text.isEmpty }, "Stored the old way")

        let result = TextStorage.migrate(container: container, defaults: defaults)
        XCTAssertEqual(result, TextStorage.MigrationResult(converted: 1, kept: 0, failed: 0))
        XCTAssertTrue(try rows(id, in: container).allSatisfy { $0.text.isEmpty })
        let after = try records(id, in: container)
        XCTAssertEqual(after, before)
        XCTAssertTrue(zip(after, before).allSatisfy { $0.text.utf8.elementsEqual($1.text.utf8) })
        XCTAssertTrue(defaults.bool(forKey: TextStorage.migratedKey))

        // A converted book is not converted again.
        XCTAssertEqual(TextStorage.migrateBook(id: id, ordinal: 1, total: segmented.totalCharacters, container: container), .notNeeded)
    }

    func testAnOlderBookThatDoesNotMatchKeepsItsText() throws {
        let container = try Fixtures.makeContainer()
        let book = parsed("Mismatch", paragraphs: 40, seed: 3)
        let segmented = Segmenter.segment(book.paragraphs)
        let id = try BookWriter.write(parsed: book, segmented: segmented, into: ModelContext(container), storesTextOnce: false)
        // A passage whose text is not its range of the book's text (an older importer, say).
        let context = ModelContext(container)
        let passage = try XCTUnwrap(try context.fetch(FetchDescriptor<Segment>(predicate: #Predicate { $0.bookID == id && $0.styleRaw == 1 })).first)
        passage.text += " Extra words."
        try context.save()
        let before = try records(id, in: container)

        let result = TextStorage.migrate(container: container, defaults: defaults)
        XCTAssertEqual(result, TextStorage.MigrationResult(converted: 0, kept: 1, failed: 0))
        XCTAssertEqual(try records(id, in: container), before, "Unchanged")
        XCTAssertTrue(try rows(id, in: container).allSatisfy { !$0.text.isEmpty }, "Its rows keep their text")
        XCTAssertFalse(FileManager.default.fileExists(atPath: BookTextStore.folder(bookID: id).path))
        XCTAssertEqual(defaults.stringArray(forKey: TextStorage.keptBooksKey), [id.uuidString], "Not tried again")
    }

    func testAConversionCutShortGoesOnAtTheNextRun() throws {
        let container = try Fixtures.makeContainer()
        let book = parsed("Partial", paragraphs: 700, seed: 5)
        let segmented = Segmenter.segment(book.paragraphs)
        let id = try BookWriter.write(parsed: book, segmented: segmented, into: ModelContext(container), storesTextOnce: false)
        let before = try records(id, in: container)
        // The text was stored and the first rows cleared, then the app stopped.
        let posts: [TextStorage.Post] = (segmented.paragraphs + segmented.passages).map { ($0.style, $0.charStart, $0.charEnd, $0.text) }
        XCTAssertTrue(TextStorage.storeOnce(text: segmented.normalizedText, paragraphStarts: segmented.paragraphs.map(\.charStart), posts: posts, bookID: id))
        let context = ModelContext(container)
        let first = try context.fetch(FetchDescriptor<Segment>(predicate: #Predicate { $0.bookID == id }, sortBy: [SortDescriptor(\.indexKey)]))
        for row in first.prefix(40) { row.text = "" }
        try context.save()
        XCTAssertEqual(try records(id, in: container), before, "Half converted, every post still reads the same")

        let ordinal = try XCTUnwrap(ModelContext(container).fetch(FetchDescriptor<Book>()).first).ordinal
        XCTAssertEqual(TextStorage.migrateBook(id: id, ordinal: ordinal, total: segmented.totalCharacters, container: container), .converted)
        XCTAssertTrue(try rows(id, in: container).allSatisfy { $0.text.isEmpty })
        XCTAssertEqual(try records(id, in: container), before)
        XCTAssertGreaterThan(before.count, TextStorage.saveBatch, "More rows than one save")
    }

    // MARK: Clean-up

    func testFoldersOfGoneBooksAreRemovedOnlyWhenOld() throws {
        let container = try Fixtures.makeContainer()
        let kept = try Fixtures.writeBook(title: "Kept", paragraphs: 10, into: ModelContext(container))
        let goneOld = UUID()
        let goneNew = UUID()
        for id in [goneOld, goneNew] {
            try BookTextStore.write(text: "One.\n\nTwo.", paragraphStarts: [0, 6], bookID: id)
        }
        let old = Date(timeIntervalSinceNow: -3 * 24 * 60 * 60)
        try FileManager.default.setAttributes([.modificationDate: old], ofItemAtPath: BookTextStore.folder(bookID: goneOld).path)
        try FileManager.default.setAttributes([.modificationDate: old], ofItemAtPath: BookTextStore.folder(bookID: kept).path)

        TextStorage.removeOrphans(container: container)
        let exists = { (id: UUID) in FileManager.default.fileExists(atPath: BookTextStore.folder(bookID: id).path) }
        XCTAssertFalse(exists(goneOld))
        XCTAssertTrue(exists(goneNew), "May be an import in progress")
        XCTAssertTrue(exists(kept))
    }

    func testAnEmptyOrRestartedLibraryKeepsTheTextOfItsOldBooks() throws {
        let container = try Fixtures.makeContainer()
        let old = Date(timeIntervalSinceNow: -3 * 24 * 60 * 60)
        let lost = [UUID(), UUID(), UUID()]
        for id in lost {
            try BookTextStore.write(text: "One.\n\nTwo.", paragraphStarts: [0, 6], bookID: id)
            try FileManager.default.setAttributes([.modificationDate: old], ofItemAtPath: BookTextStore.folder(bookID: id).path)
        }
        let staging = BookTextStore.directory.appendingPathComponent(".staging-test", isDirectory: true)
        try FileManager.default.createDirectory(at: staging, withIntermediateDirectories: true)
        try FileManager.default.setAttributes([.modificationDate: old], ofItemAtPath: staging.path)
        let exists = { (id: UUID) in FileManager.default.fileExists(atPath: BookTextStore.folder(bookID: id).path) }

        TextStorage.removeOrphans(container: container)
        XCTAssertTrue(lost.allSatisfy(exists), "The library is empty: the folders are the only copy")
        XCTAssertFalse(FileManager.default.fileExists(atPath: staging.path), "A write that was cut short is never a book")

        try Fixtures.writeBook(title: "New start", paragraphs: 10, into: ModelContext(container))
        TextStorage.removeOrphans(container: container)
        XCTAssertTrue(lost.allSatisfy(exists), "One new book does not make the others leftovers")
    }

    @MainActor
    func testDeletingABookRemovesItsText() async throws {
        let container = try Fixtures.makeContainer()
        let id = try Fixtures.writeBook(title: "Gone", paragraphs: 20, into: ModelContext(container))
        XCTAssertTrue(BookTextStore.shared.hasText(bookID: id))
        let app = AppModel(container: container)
        await app.deleteBook(id: id)?.value
        XCTAssertFalse(FileManager.default.fileExists(atPath: BookTextStore.folder(bookID: id).path))
        XCTAssertFalse(BookTextStore.shared.hasText(bookID: id))
    }
}
