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

    func testDeletedBooksGiveTheirSpaceBackAndKeptBooksAreUnchanged() throws {
        let url = folder.appendingPathComponent("Library.store")
        var kept = UUID()
        var keptTexts: [String] = []
        var removedLater = UUID()
        do {
            let container = try LibraryContainer.make(url: url)
            let context = ModelContext(container)
            kept = try Fixtures.writeBook(title: "Kept", paragraphs: 300, seed: 1, into: context)
            let removed = try Fixtures.writeBook(title: "Removed", paragraphs: 3000, seed: 2, into: context)
            removedLater = try Fixtures.writeBook(title: "Removed later", paragraphs: 1500, seed: 3, into: context)
            keptTexts = try texts(of: kept, in: container)
            let before = fileSize(url)
            try BookDeleter.delete(bookID: removed, in: context)
            // The file has not switched to incremental vacuum yet: the next launch does it.
            XCTAssertEqual(LibraryCompactor.releaseFreePages(storeURL: url, defaults: defaults), 0)
            XCTAssertTrue(defaults.bool(forKey: LibraryCompactor.pendingKey))
            XCTAssertGreaterThanOrEqual(fileSize(url), before / 2, "Not smaller yet")
        }

        // Next launch, before the library opens.
        let beforeLaunch = fileSize(url)
        LibraryCompactor.compactBeforeOpening(storeURL: url, defaults: defaults)
        let afterLaunch = fileSize(url)
        print("DEBUG: compaction \(beforeLaunch) -> \(afterLaunch) bytes")
        XCTAssertLessThan(afterLaunch, beforeLaunch * 3 / 4, "The deleted book's space is given back")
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

    func testNothingHappensWithoutADeletion() {
        let url = folder.appendingPathComponent("Missing.store")
        LibraryCompactor.compactBeforeOpening(storeURL: url, defaults: defaults)
        XCTAssertEqual(LibraryCompactor.releaseFreePages(storeURL: url, defaults: defaults), 0)
        XCTAssertFalse(FileManager.default.fileExists(atPath: url.path))
    }
}
