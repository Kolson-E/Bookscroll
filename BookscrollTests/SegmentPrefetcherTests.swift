import SwiftData
import XCTest
@testable import Bookscroll

/// One book mode reads the book's next posts in the background, so the feed takes them from
/// memory; the posts are the same as when read from the library.
@MainActor
final class SegmentPrefetcherTests: XCTestCase {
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

    private func waitUntilIdle(_ prefetcher: SegmentPrefetcher) async throws {
        for _ in 0..<500 where prefetcher.isLoading {
            try await Task.sleep(for: .milliseconds(20))
        }
        XCTAssertFalse(prefetcher.isLoading, "The background batch finished")
    }

    func testTheBooksNextPostsAreReadAheadAndServedFromMemory() async throws {
        let container = try Fixtures.makeContainer()
        let id = try Fixtures.writeBook(title: "Long", paragraphs: 900, into: container.mainContext)
        let store = LibraryStore(context: container.mainContext)
        let book = try XCTUnwrap(store.feedBooks().first { $0.id == id })
        XCTAssertGreaterThan(book.segmentCount(.paragraph), 400)
        let prefetcher = SegmentPrefetcher(store: store)
        prefetcher.focus(on: id)
        var batches: [[SegmentRecord]] = []
        prefetcher.onPrefetched = { batches.append($0) }

        let first = prefetcher.segments(book: book, style: .paragraph, from: 0, limit: 20)
        XCTAssertEqual(first.map(\.index), Array(0..<20))
        XCTAssertEqual(prefetcher.misses, 1, "The first posts come from the library")
        try await waitUntilIdle(prefetcher)
        XCTAssertEqual(batches.first?.map(\.index), Array(20..<(20 + SegmentPrefetcher.ahead)), "The next posts, read in the background")

        let served = prefetcher.segments(book: book, style: .paragraph, from: 20, limit: 200)
        XCTAssertEqual(prefetcher.hits, 1, "Served from memory")
        XCTAssertEqual(prefetcher.misses, 1)
        let expected = store.segments(book: book, style: .paragraph, from: 20, limit: 200)
        XCTAssertEqual(served, expected)
        XCTAssertTrue(zip(served, expected).allSatisfy { $0.text.utf8.elementsEqual($1.text.utf8) }, "Byte for byte")
        XCTAssertFalse(served.contains { $0.text.isEmpty }, "The text is already taken out of the book text")
        try await waitUntilIdle(prefetcher)
        XCTAssertEqual(batches.count, 2, "Fewer than \(SegmentPrefetcher.refillBelow) left ahead: the next batch")
    }

    func testOtherBooksAndModesReadFromTheLibrary() throws {
        let container = try Fixtures.makeContainer()
        let one = try Fixtures.writeBook(title: "One", paragraphs: 60, into: container.mainContext)
        let two = try Fixtures.writeBook(title: "Two", paragraphs: 60, seed: 2, into: container.mainContext)
        let store = LibraryStore(context: container.mainContext)
        let books = store.feedBooks()
        let bookTwo = try XCTUnwrap(books.first { $0.id == two })
        let prefetcher = SegmentPrefetcher(store: store)

        _ = prefetcher.segments(book: bookTwo, style: .paragraph, from: 0, limit: 20)
        XCTAssertEqual(prefetcher.keptCount, 0, "No focus (Mix): nothing kept")
        XCTAssertFalse(prefetcher.isLoading)

        prefetcher.focus(on: one)
        _ = prefetcher.segments(book: bookTwo, style: .paragraph, from: 0, limit: 20)
        XCTAssertEqual(prefetcher.keptCount, 0, "Not the focus: nothing kept")
        XCTAssertFalse(prefetcher.isLoading)
    }

    func testOneBookFeedIsTheSameWithReadingAhead() async throws {
        let container = try Fixtures.makeContainer()
        let id = try Fixtures.writeBook(title: "Same", paragraphs: 700, seed: 3, into: container.mainContext)
        let store = LibraryStore(context: container.mainContext)
        let books = store.feedBooks()
        let prefetcher = SegmentPrefetcher(store: store)
        prefetcher.focus(on: id)
        let plain = FeedEngine(source: store, books: books, style: .paragraph, mode: .single(id), seed: 1)
        let ahead = FeedEngine(source: prefetcher, books: books, style: .paragraph, mode: .single(id), seed: 1)
        for _ in 0..<15 {
            plain.loadMore()
            ahead.loadMore()
            try await waitUntilIdle(prefetcher)
        }
        XCTAssertEqual(ahead.posts.count, plain.posts.count)
        XCTAssertEqual(ahead.posts.map(\.id), plain.posts.map(\.id))
        XCTAssertEqual(ahead.posts.map(\.segment), plain.posts.map(\.segment))
        XCTAssertGreaterThan(prefetcher.hits, prefetcher.misses * 5, "Most batches came from memory: hits \(prefetcher.hits), misses \(prefetcher.misses)")
        print("DEBUG: prefetch hits \(prefetcher.hits) misses \(prefetcher.misses) kept \(prefetcher.keptCount)")
    }
}
