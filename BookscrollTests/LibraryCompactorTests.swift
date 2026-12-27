import SQLite3
import SwiftData
import XCTest
@testable import Bookscroll

/// Space of deleted books goes back to the phone, and the books that stay are unchanged.
final class LibraryCompactorTests: XCTestCase {
    private var folder: URL!
    private var defaults: UserDefaults!

    override func setUpWithError() throws {
        folder = FileManager.default.temporaryDirectory.appendingPathComponent("Compactor-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defaults = UserDefaults(suiteName: "LibraryCompactorTests-\(UUID().uuidString)")
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: folder)
    }

    private func fileSize(_ url: URL) -> Int64 {
        StorageReport.sqliteSize(url)
    }

    private func texts(of bookID: UUID, in container: ModelContainer) throws -> [String] {
        let descriptor = FetchDescriptor<Segment>(predicate: #Predicate { $0.bookID == bookID }, sortBy: [SortDescriptor(\.indexKey)])
        return try ModelContext(container).fetch(descriptor).map(\.resolvedText)
    }

    /// The library file without its write-ahead log: what is left once the log is written back.
    private func checkpointedSize(_ url: URL) -> Int64 {
        var db: OpaquePointer?
        if sqlite3_open_v2(url.path, &db, SQLITE_OPEN_READWRITE, nil) == SQLITE_OK {
            sqlite3_exec(db, "PRAGMA wal_checkpoint(TRUNCATE)", nil, nil, nil)
        }
        sqlite3_close(db)
        return fileSize(url)
    }

    func testDeletedBooksGiveTheirSpaceBackAndKeptBooksAreUnchanged() throws {
        let url = folder.appendingPathComponent("Library.store")
        var kept = UUID()
        var keptTexts: [String] = []
        var removedLater = UUID()
        var before: Int64 = 0
        do {
            let container = try LibraryContainer.make(url: url)
            let context = ModelContext(container)
            kept = try Fixtures.writeBook(title: "Kept", paragraphs: 300, seed: 1, into: context)
            let removed = try Fixtures.writeBook(title: "Removed", paragraphs: 3000, seed: 2, into: context)
            removedLater = try Fixtures.writeBook(title: "Removed later", paragraphs: 1500, seed: 3, into: context)
            keptTexts = try texts(of: kept, in: container)
            before = checkpointedSize(url)
            try BookDeleter.delete(bookID: removed, in: context)
            // Two paths, depending on how the file was created: it already returns free pages
            // at once (incremental vacuum), or it asks for the one-time rewrite at next launch.
            let freed = LibraryCompactor.releaseFreePages(storeURL: url, defaults: defaults)
            print("DEBUG: freed at once \(freed) bytes, pending \(defaults.bool(forKey: LibraryCompactor.pendingKey))")
            XCTAssertTrue(freed > 0 || defaults.bool(forKey: LibraryCompactor.pendingKey), "The space is given back now or at next launch")
        }

        // Next launch, before the library opens.
        LibraryCompactor.compactBeforeOpening(storeURL: url, defaults: defaults)
        let after = checkpointedSize(url)
        print("DEBUG: compaction \(before) -> \(after) bytes")
        XCTAssertLessThan(after, before * 3 / 4, "The deleted book's space is given back")
        XCTAssertFalse(defaults.bool(forKey: LibraryCompactor.pendingKey))

        let container = try LibraryContainer.make(url: url)
        XCTAssertEqual(try texts(of: kept, in: container), keptTexts, "The kept book is byte for byte the same")

        // From now on a deletion gives its space back at once, with the library open.
        try BookDeleter.delete(bookID: removedLater, in: ModelContext(container))
        let freed = LibraryCompactor.releaseFreePages(storeURL: url, defaults: defaults)
        XCTAssertGreaterThan(freed, 0)
        XCTAssertFalse(defaults.bool(forKey: LibraryCompactor.pendingKey))
        XCTAssertEqual(try texts(of: kept, in: container), keptTexts)
    }

    /// A library file that cannot be rewritten is tried once, not at every launch.
    func testAFailedCompactionIsNotRepeated() throws {
        let url = folder.appendingPathComponent("Damaged.store")
        let bytes = Data(repeating: 0x5A, count: 20_000)
        try bytes.write(to: url)
        defaults.set(true, forKey: LibraryCompactor.pendingKey)
        LibraryCompactor.compactBeforeOpening(storeURL: url, defaults: defaults)
        XCTAssertFalse(defaults.bool(forKey: LibraryCompactor.pendingKey))
        XCTAssertEqual(try Data(contentsOf: url), bytes, "The file is as it was")
    }

    func testNothingHappensWithoutADeletion() {
        let url = folder.appendingPathComponent("Missing.store")
        LibraryCompactor.compactBeforeOpening(storeURL: url, defaults: defaults)
        XCTAssertEqual(LibraryCompactor.releaseFreePages(storeURL: url, defaults: defaults), 0)
        XCTAssertFalse(FileManager.default.fileExists(atPath: url.path))
    }
}
