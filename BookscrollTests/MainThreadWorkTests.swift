import SwiftData
import XCTest
@testable import Bookscroll

/// Guards against lag: the parts of the app that scroll or open often must not read the
/// library on the main thread. `SegmentQuery.mainThreadReads` counts every segment read made
/// on the main thread; a change that moves a read back there fails here.
@MainActor
final class MainThreadWorkTests: XCTestCase {
    private var folder: URL!
    private var savedDirectory: URL!

    override func setUpWithError() throws {
        folder = try Fixtures.temporaryDirectory()
        savedDirectory = BookTextStore.directory
        BookTextStore.directory = folder.appendingPathComponent("BookText", isDirectory: true)
    }

    override func tearDownWithError() throws {
        BookTextStore.directory = savedDirectory
        try? FileManager.default.removeItem(at: folder)
    }

    private func waitUntil(_ timeout: TimeInterval = 10, _ condition: () -> Bool) async throws {
        let deadline = Date().addingTimeInterval(timeout)
        while !condition() && Date() < deadline {
            try await Task.sleep(for: .milliseconds(20))
        }
    }

    private func writeBooks(_ count: Int, paragraphs: Int, into container: ModelContainer) throws -> [UUID] {
        let context = ModelContext(container)
        return try (0..<count).map { n in
            try Fixtures.writeBook(title: "Book \(n)", paragraphs: paragraphs, seed: n + 1, into: context)
        }
    }

    // MARK: Feed

    func testMixScrollsFromMemoryWithManyBooks() async throws {
        let container = try Fixtures.makeContainer()
        _ = try writeBooks(60, paragraphs: 40, into: container)
        let store = LibraryStore(context: container.mainContext)
        let books = store.feedBooks()
        XCTAssertEqual(books.count, 60)
        let prefetcher = SegmentPrefetcher(store: store)
        prefetcher.configure(mode: .mix, books: books, style: .paragraph)
        try await waitUntil { !prefetcher.isLoading }
        XCTAssertFalse(prefetcher.isLoading, "The first posts of every book were read in the background")

        SegmentQuery.mainThreadReads = 0
        let engine = FeedEngine(source: prefetcher, books: books, style: .paragraph, mode: .mix, seed: 7)
        for _ in 0..<8 {
            engine.loadMore()
            try await waitUntil { !prefetcher.isLoading }
        }
        XCTAssertGreaterThanOrEqual(engine.posts.count, FeedEngine.pageSize * 8)
        print("DEBUG: mix hits \(prefetcher.hits) misses \(prefetcher.misses) main reads \(SegmentQuery.mainThreadReads)")
        // A book picked more than `mixDepth` times inside one page, before its next posts come
        // from the background, still reads 4 posts at once; with 60 books that is rare.
        XCTAssertLessThanOrEqual(prefetcher.misses, 2, "Almost every post came from memory")
        XCTAssertLessThanOrEqual(SegmentQuery.mainThreadReads, prefetcher.misses, "No other library read on the main thread while scrolling")

        let plain = FeedEngine(source: store, books: books, style: .paragraph, mode: .mix, seed: 7)
        plain.loadMore(engine.posts.count)
        XCTAssertEqual(engine.posts.map(\.id), plain.posts.map(\.id), "The same feed as without reading ahead")
    }

    func testARebuiltMixKeepsWhatIsInMemory() async throws {
        let container = try Fixtures.makeContainer()
        _ = try writeBooks(30, paragraphs: 40, into: container)
        let store = LibraryStore(context: container.mainContext)
        let books = store.feedBooks()
        let prefetcher = SegmentPrefetcher(store: store)
        prefetcher.configure(mode: .mix, books: books, style: .paragraph)
        try await waitUntil { !prefetcher.isLoading }
        let kept = prefetcher.keptCount
        XCTAssertGreaterThan(kept, 0)

        // Pull to refresh: the same feed again.
        prefetcher.configure(mode: .mix, books: books, style: .paragraph)
        XCTAssertFalse(prefetcher.isLoading, "Nothing is read again")
        XCTAssertEqual(prefetcher.keptCount, kept)

        SegmentQuery.mainThreadReads = 0
        let engine = FeedEngine(source: prefetcher, books: books, style: .paragraph, mode: .mix, seed: 5)
        engine.loadMore()
        XCTAssertLessThanOrEqual(SegmentQuery.mainThreadReads, 2, "The first page comes from memory")

        // Another style reads everything again.
        prefetcher.configure(mode: .mix, books: books, style: .passage)
        XCTAssertTrue(prefetcher.isLoading)
        try await waitUntil { !prefetcher.isLoading }
    }

    func testShelfScrollsFromMemory() async throws {
        let container = try Fixtures.makeContainer()
        let ids = try writeBooks(12, paragraphs: 60, into: container)
        let store = LibraryStore(context: container.mainContext)
        let books = store.feedBooks()
        let shelf = ShelfSelection(id: UUID(), name: "Some", bookIDs: Array(ids.prefix(6)))
        let prefetcher = SegmentPrefetcher(store: store)
        prefetcher.configure(mode: .shelf(shelf), books: books, style: .paragraph)
        try await waitUntil { !prefetcher.isLoading }

        SegmentQuery.mainThreadReads = 0
        let engine = FeedEngine(source: prefetcher, books: books, style: .paragraph, mode: .shelf(shelf), seed: 3)
        for _ in 0..<6 {
            engine.loadMore()
            try await waitUntil { !prefetcher.isLoading }
        }
        XCTAssertFalse(engine.posts.isEmpty)
        XCTAssertTrue(engine.posts.allSatisfy { shelf.bookIDs.contains($0.bookID) })
        print("DEBUG: shelf hits \(prefetcher.hits) misses \(prefetcher.misses) main reads \(SegmentQuery.mainThreadReads)")
        XCTAssertEqual(SegmentQuery.mainThreadReads, 0, "No library read on the main thread while scrolling a shelf of \(shelf.bookIDs.count) books")
    }

    func testOneBookScrollsFromMemory() async throws {
        let container = try Fixtures.makeContainer()
        let ids = try writeBooks(1, paragraphs: 800, into: container)
        let store = LibraryStore(context: container.mainContext)
        let books = store.feedBooks()
        let prefetcher = SegmentPrefetcher(store: store)
        prefetcher.configure(mode: .single(ids[0]), books: books, style: .paragraph)
        let engine = FeedEngine(source: prefetcher, books: books, style: .paragraph, mode: .single(ids[0]), seed: 1)
        engine.loadMore()
        try await waitUntil { !prefetcher.isLoading }

        SegmentQuery.mainThreadReads = 0
        for _ in 0..<15 {
            engine.loadMore()
            try await waitUntil { !prefetcher.isLoading }
        }
        XCTAssertEqual(SegmentQuery.mainThreadReads, 0, "After the first page, every post came from memory")
    }

    // MARK: Lists

    func testSavedSearchAndHighlightsReadOffTheMainThread() async throws {
        let container = try Fixtures.makeContainer()
        _ = try writeBooks(3, paragraphs: 80, into: container)
        let index = try SearchIndex.inMemory()
        let app = AppModel(container: container, searchIndex: index)
        app.feed.configure(style: .paragraph, mode: .mix)
        await app.syncSearchIndex()?.value
        let posts = Array(app.feed.posts.prefix(6))
        XCTAssertEqual(posts.count, 6)
        for post in posts.prefix(3) { app.marks.toggle(.bookmark, post) }
        for post in posts.suffix(3) { app.marks.toggleHighlight(post) }
        let word = try XCTUnwrap(posts[0].segment.text.split(separator: " ").map(String.init).first { $0.count > 4 && $0.allSatisfy(\.isLetter) })

        SegmentQuery.mainThreadReads = 0
        let saved = await app.loadSavedPosts(filter: .bookmarked, style: .paragraph)
        let highlights = await app.loadHighlights()
        let search = await app.loadSearch(word)
        XCTAssertEqual(SegmentQuery.mainThreadReads, 0, "The Saved tab and search read the library in the background")

        XCTAssertEqual(saved.map(\.id), app.savedPosts(filter: .bookmarked, style: .paragraph).map(\.id), "The same posts as on the main thread")
        XCTAssertEqual(highlights.map(\.text), app.highlights().map(\.text))
        XCTAssertEqual(highlights.count, 3)
        XCTAssertFalse(search.paragraphs.isEmpty)
        XCTAssertEqual(search.paragraphs.map(\.id), app.searchText(word).map(\.id))
    }

    // MARK: Reader

    func testReaderLoadsAndPagesOffTheMainThread() async throws {
        let container = try Fixtures.makeContainer()
        let ids = try writeBooks(1, paragraphs: 400, into: container)
        let store = LibraryStore(context: container.mainContext)
        let book = try XCTUnwrap(store.feedBook(id: ids[0]))
        let target = try XCTUnwrap(store.segments(book: book, style: .paragraph, from: 200, limit: 1).first)

        SegmentQuery.mainThreadReads = 0
        let model = ContextReaderModel(store: store, book: book, charStart: target.charStart, charEnd: target.charEnd, reader: LibraryReader(container: container))
        XCTAssertEqual(model.anchorIndex, 200)
        XCTAssertLessThanOrEqual(SegmentQuery.mainThreadReads, 1, "Only the place in the book is found on the main thread")
        try await waitUntil { !model.isLoading }
        XCTAssertEqual(model.paragraphs.map(\.index), Array(175...225))

        SegmentQuery.mainThreadReads = 0
        for _ in 0..<6 {
            try await Task.sleep(for: .milliseconds(150))
            model.loadLater()
            model.loadEarlier()
        }
        try await waitUntil { model.paragraphs.count >= ContextReaderModel.maximumParagraphs }
        XCTAssertEqual(SegmentQuery.mainThreadReads, 0, "Paging the reader reads in the background")
        let indexes = model.paragraphs.map(\.index)
        XCTAssertEqual(indexes, Array((indexes.first ?? 0)...(indexes.last ?? 0)), "No gaps")
        XCTAssertLessThanOrEqual(indexes.count, ContextReaderModel.maximumParagraphs)
    }
}
