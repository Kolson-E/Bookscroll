import SwiftData
import XCTest
@testable import Bookscroll

/// A long session takes the posts far above the screen off the list and brings them back, the
/// same as they were, before the reader scrolls up to them.
@MainActor
final class LongSessionTests: XCTestCase {
    private var keptAbove = 0
    private var droppedAbove = 0

    override func setUp() async throws {
        keptAbove = FeedViewModel.keptAbove
        droppedAbove = FeedViewModel.droppedAbove
    }

    override func tearDown() async throws {
        FeedViewModel.keptAbove = keptAbove
        FeedViewModel.droppedAbove = droppedAbove
    }

    private func makeLibrary(bookCount: Int, paragraphs: Int) -> (source: InMemorySegmentSource, books: [FeedBook]) {
        let source = InMemorySegmentSource()
        let books = (0..<bookCount).map { n -> FeedBook in
            let id = UUID()
            let segmented = Segmenter.segment(Fixtures.paragraphs(count: paragraphs, chapterEvery: 9, seed: n + 5))
            source.add(bookID: id, segmented: segmented)
            return Fixtures.feedBook(id: id, ordinal: n + 1, title: "Book \(n)", segmented: segmented)
        }
        return (source, books)
    }

    // MARK: Engine

    func testPassedPostsComeBackAsTheyWereInEveryMode() throws {
        let (source, books) = makeLibrary(bookCount: 3, paragraphs: 120)
        let ids = books.map(\.id)
        let modes: [FeedMode] = [
            .mix, .single(ids[0]), .shelf(ShelfSelection(id: UUID(), name: "Two", bookIDs: Array(ids.prefix(2)))),
            .readingList(ReadingListSelection(sets: [[ids[0]], [ids[1], ids[2]]])), .plan(PlanSelection(id: UUID(), name: "Plan", bookIDs: ids)),
        ]
        for mode in modes {
            for limit in [WordLimit.off, .words(20)] {
                let engine = FeedEngine(source: source, books: books, style: .paragraph, mode: mode, seed: 9, wordLimit: limit)
                let whole = FeedEngine(source: source, books: books, style: .paragraph, mode: mode, seed: 9, wordLimit: limit)
                // Reads on, and takes posts off the top again and again.
                var top = 0
                for _ in 0..<12 where !engine.isAtEnd {
                    engine.loadMore()
                    whole.loadMore()
                    top = whole.posts.count - 10
                    let id = whole.posts[top].id
                    XCTAssertEqual(engine.markShown(through: id), whole.markShown(through: id), "The places are the same")
                    engine.dropPassed(above: id, keeping: 15)
                    XCTAssertEqual(engine.index(ofPost: id), min(top, 15))
                }
                XCTAssertEqual(engine.passed.count + engine.posts.count, whole.posts.count)
                XCTAssertGreaterThan(engine.passed.count, 60)
                XCTAssertTrue(engine.hasEarlierPosts)
                XCTAssertTrue(engine.hasEarlierPostsInChapter, "Posts that were on the list come back whatever the chapter")
                XCTAssertNil(engine.earliestPlace, "The text before the book's first post waits for them")

                // Scrolls back to the start.
                while !engine.passed.isEmpty {
                    let first = try XCTUnwrap(engine.posts.first?.id)
                    let added = engine.loadEarlier(25, withinChapter: true)
                    XCTAssertGreaterThan(added, 0)
                    XCTAssertEqual(engine.index(ofPost: first), added)
                }
                XCTAssertEqual(engine.posts, whole.posts, "\(mode), \(limit): the same posts, texts, chapters and threads")
                XCTAssertEqual(engine.markShown(through: engine.posts[top].id), [:], "They count as shown")
                XCTAssertEqual(engine.resumeLineID, whole.resumeLineID)

                // And reads on from there.
                engine.loadMore()
                whole.loadMore()
                XCTAssertEqual(engine.posts, whole.posts)
            }
        }
    }

    func testOnlyShownPostsLeaveTheList() throws {
        let (source, books) = makeLibrary(bookCount: 2, paragraphs: 60)
        let engine = FeedEngine(source: source, books: books, style: .paragraph, mode: .mix, seed: 2)
        engine.loadMore(60)
        XCTAssertEqual(engine.dropPassed(above: engine.posts[50].id, keeping: 10), [], "Nothing was shown yet")
        engine.markShown(through: engine.posts[30].id)
        XCTAssertEqual(engine.dropPassed(above: engine.posts[50].id, keeping: 10).count, 21)
        XCTAssertEqual(engine.dropPassed(above: "unknown", keeping: 10), [])

        // A deleted book's posts do not come back; a refresh starts with an empty list above.
        engine.updateBooks([books[0]])
        XCTAssertTrue(engine.passed.allSatisfy { $0.bookID == books[0].id })
        while !engine.passed.isEmpty { engine.loadEarlier() }
        XCTAssertTrue(engine.posts.allSatisfy { $0.bookID == books[0].id })
        engine.dropPassed(above: try XCTUnwrap(engine.posts.dropFirst(12).first?.id), keeping: 0)
        engine.refresh(seed: 4)
        XCTAssertTrue(engine.passed.isEmpty)
        XCTAssertFalse(engine.hasEarlierPosts)
    }

    /// The library cannot be read for a moment: the posts are not lost.
    func testPassedPostsWaitWhenTheLibraryGivesNothing() throws {
        final class Silent: SegmentSource {
            let source: InMemorySegmentSource
            var isSilent = false
            init(_ source: InMemorySegmentSource) { self.source = source }
            func segments(book: FeedBook, style: PostStyle, from index: Int, limit: Int) -> [SegmentRecord] {
                isSilent ? [] : source.segments(book: book, style: style, from: index, limit: limit)
            }
            func indexContaining(offset: Int, book: FeedBook, style: PostStyle) -> Int? {
                source.indexContaining(offset: offset, book: book, style: style)
            }
        }
        let (source, books) = makeLibrary(bookCount: 1, paragraphs: 60)
        let silent = Silent(source)
        let engine = FeedEngine(source: silent, books: books, style: .paragraph, mode: .mix, seed: 2)
        engine.loadMore(60)
        engine.markShown(through: engine.posts[50].id)
        engine.dropPassed(above: engine.posts[50].id, keeping: 10)
        silent.isSilent = true
        XCTAssertEqual(engine.loadEarlier(), 0)
        XCTAssertEqual(engine.passed.count, 40)
        silent.isSilent = false
        XCTAssertEqual(engine.loadEarlier(100), 40)
    }

    // MARK: Feed

    /// Hours of reading in Mix: the list stays short, the place on screen stays, and scrolling
    /// back reads nothing on the main thread.
    func testALongMixStaysShortAndScrollsBackFromMemory() async throws {
        FeedViewModel.keptAbove = 60
        FeedViewModel.droppedAbove = 90
        let container = try Fixtures.makeContainer()
        for n in 0..<12 { try Fixtures.writeBook(title: "Book \(n)", paragraphs: 60, seed: n + 1, into: ModelContext(container)) }
        let app = AppModel(container: container)
        var clock: TimeInterval = 100
        app.feed.now = { clock }
        app.feed.configure(style: .paragraph, mode: .mix)
        func wait() async throws {
            for _ in 0..<500 where app.feed.prefetcher.isLoading { try await Task.sleep(for: .milliseconds(10)) }
        }
        try await wait()

        var seen: [String] = []
        for _ in 0..<40 {
            let top = try XCTUnwrap(app.feed.posts.firstIndex { $0.id == app.feed.scrolledID })
            let next = min(top + 10, app.feed.posts.count - 1)
            seen += app.feed.posts[top..<next].map(\.id)
            app.feed.scrolledID = app.feed.posts[next].id
            app.feed.didScroll(to: app.feed.scrolledID)
            app.feed.feedScrolled(to: 0)
            let count = app.feed.posts.count
            app.feed.dropPassedPosts()
            XCTAssertEqual(app.feed.posts.count, count, "Not while the feed moves")
            clock += 1
            app.feed.settleNow()
            app.feed.dropPassedPosts()
            XCTAssertLessThanOrEqual(app.feed.posts.firstIndex { $0.id == app.feed.scrolledID } ?? .max, 90 + 10)
            XCTAssertLessThan(app.feed.posts.count, 200, "The list stays short")
            try await wait()
        }
        XCTAssertEqual(seen.count, 400)

        SegmentQuery.mainThreadReads = 0
        var place = try XCTUnwrap(app.feed.scrolledID)
        for _ in 0..<20 where app.feed.posts.first?.id != seen.first {
            app.feed.postAppeared(try XCTUnwrap(app.feed.posts.first?.id))
            XCTAssertEqual(app.feed.scrolledID, place, "The place on screen stays")
            place = try XCTUnwrap(app.feed.posts.first?.id)
            app.feed.scrolledID = place
            try await wait()
        }
        XCTAssertEqual(SegmentQuery.mainThreadReads, 0, "The posts come back from memory")
        XCTAssertEqual(Array(app.feed.posts.prefix(seen.count).map(\.id)), seen, "Every post is back, in order")
        XCTAssertFalse(app.feed.posts.contains { $0.segment.text.isEmpty })
        app.feed.pulledDown()
        XCTAssertNotEqual(app.feed.posts.first?.id, seen.first, "At the real top a pull starts Mix again")
    }

    // MARK: Leaving the feed

    func testLeavingTheFeedShowsThePlaceAtOnceAndSavesItSoon() async throws {
        let container = try Fixtures.makeContainer()
        let id = try Fixtures.writeBook(title: "Alpha", paragraphs: 80, into: ModelContext(container))
        let app = AppModel(container: container)
        app.feed.configure(style: .paragraph, mode: .single(id))
        func saved() throws -> Int? { try ModelContext(container).fetch(FetchDescriptor<Book>()).first?.positionOffset }
        func scroll(to index: Int) -> Int {
            let post = app.feed.posts[index]
            app.feed.scrolledID = post.id
            app.feed.didScroll(to: post.id)
            return post.segment.charStart
        }
        var settled = 0
        let onSettled = app.feed.onSettled
        app.feed.onSettled = { settled += 1; onSettled?() }

        let first = scroll(to: 8)
        app.selectedTab = .library
        XCTAssertEqual(app.store.book(id: id)?.positionOffset, first, "The other tab shows the place at once")
        XCTAssertEqual(settled, 0, "Nothing is written while the tab opens")
        for _ in 0..<100 where settled == 0 { try await Task.sleep(for: .milliseconds(20)) }
        XCTAssertEqual(settled, 1)
        XCTAssertEqual(try saved(), first)

        // The app leaves the front right after the tab change: saved at once, and only once.
        app.selectedTab = .feed
        let second = scroll(to: 16)
        app.selectedTab = .library
        app.sceneDidLeaveForeground(toBackground: false)
        XCTAssertEqual(settled, 2)
        XCTAssertEqual(try saved(), second)
        try await Task.sleep(for: .seconds(FeedViewModel.saveDelay + 0.3))
        XCTAssertEqual(settled, 2)
    }
}
