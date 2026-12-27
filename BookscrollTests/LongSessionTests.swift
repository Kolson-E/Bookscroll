import SwiftData
import XCTest
@testable import Bookscroll

/// A long session takes the text of the posts far above the screen out of memory. The posts stay
/// on the list, and a post that comes on screen again has the same text as before.
@MainActor
final class LongSessionTests: XCTestCase {
    private var keptAbove = 0
    private var asideLimit = 0

    override func setUp() async throws {
        keptAbove = FeedViewModel.keptAbove
        asideLimit = FeedViewModel.asideLimit
    }

    override func tearDown() async throws {
        FeedViewModel.keptAbove = keptAbove
        FeedViewModel.asideLimit = asideLimit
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

    func testPostsAreTheSameAgainInEveryMode() throws {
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
                // Reads on, and takes text out of memory again and again.
                var top = 0
                for _ in 0..<12 where !engine.isAtEnd {
                    engine.loadMore()
                    whole.loadMore()
                    top = whole.posts.count - 10
                    let id = whole.posts[top].id
                    XCTAssertEqual(engine.markShown(through: id), whole.markShown(through: id), "The places are the same")
                    engine.setTextAside(above: id, keeping: 15, limit: 15)
                    XCTAssertEqual(engine.index(ofPost: id), top, "No post leaves the list")
                    XCTAssertEqual(engine.posts.filter(\.hasText).count, engine.posts.count - max(0, top - 15))
                }
                XCTAssertGreaterThan(engine.posts.filter { !$0.hasText }.count, 60)
                XCTAssertTrue(engine.posts.allSatisfy { $0.hasText || $0.segment.text.isEmpty })
                XCTAssertEqual(engine.posts.map(\.textEnd), whole.posts.map(\.textEnd), "Highlights find their place without the text")
                XCTAssertTrue(zip(engine.posts, whole.posts).allSatisfy { $0.looksLike($1) && $1.looksLike($0) })
                XCTAssertFalse(engine.posts[0].looksLike(whole.posts[1]))
                XCTAssertEqual(engine.posts.map(engine.whole), whole.posts, "\(mode), \(limit): the same posts, texts, chapters and threads")
                XCTAssertEqual(engine.hasEarlierPosts, whole.hasEarlierPosts)
                XCTAssertEqual(engine.resumeLineID, whole.resumeLineID)

                // And reads on from there.
                engine.loadMore()
                whole.loadMore()
                XCTAssertEqual(engine.posts.map(engine.whole), whole.posts)
            }
        }
    }

    /// One book mode, back to the start of the book: the earlier posts go above posts without text.
    func testEarlierPostsGoAbovePostsWithoutText() throws {
        let (source, books) = makeLibrary(bookCount: 1, paragraphs: 200)
        let engine = FeedEngine(source: source, books: books, style: .paragraph, mode: .single(books[0].id), seed: 1)
        let start = try XCTUnwrap(source.segments(book: books[0], style: .paragraph, from: 80, limit: 1).first).charStart
        engine.resetBook(books[0].id, offset: start)
        engine.refresh(seed: 1)
        engine.loadMore(60)
        engine.markShown(through: engine.posts[50].id)
        XCTAssertEqual(engine.setTextAside(above: engine.posts[50].id, keeping: 10, limit: 10).count, 40)
        while engine.loadEarlier(25) > 0 {}
        XCTAssertEqual(engine.posts.map(\.segment.index), Array(0..<engine.posts.count))
        let texts = source.segments(book: books[0], style: .paragraph, from: 0, limit: engine.posts.count).map(\.text)
        XCTAssertEqual(engine.posts.map { engine.whole($0).segment.text }, texts)
    }

    func testOnlyShownPostsLoseTheirText() throws {
        let (source, books) = makeLibrary(bookCount: 2, paragraphs: 60)
        let engine = FeedEngine(source: source, books: books, style: .paragraph, mode: .mix, seed: 2)
        engine.loadMore(60)
        let top = engine.posts[50].id
        XCTAssertEqual(engine.setTextAside(above: top, keeping: 10, limit: 10), [], "Nothing was shown yet")
        engine.markShown(through: engine.posts[30].id)
        XCTAssertEqual(engine.setTextAside(above: top, keeping: 10, limit: 50), [], "Not over the limit")
        XCTAssertEqual(engine.setTextAside(above: top, keeping: 10, limit: 10).count, 21)
        XCTAssertEqual(engine.setTextAside(above: "unknown", keeping: 10, limit: 10), [])
        XCTAssertEqual(engine.placesWithoutText(in: 15..<40).count, 6)

        // A deleted book's posts leave the list; a refresh starts with new posts.
        engine.updateBooks([books[0]])
        XCTAssertTrue(engine.posts.allSatisfy { $0.bookID == books[0].id })
        XCTAssertTrue(engine.posts.map(engine.whole).allSatisfy(\.hasText))
        engine.refresh(seed: 4)
        XCTAssertTrue(engine.posts.allSatisfy(\.hasText))
    }

    // MARK: Feed

    /// Hours of reading in Mix: only the nearest posts keep their text, the list and the place on
    /// screen stay, and scrolling back reads nothing on the main thread.
    func testALongMixKeepsLittleTextAndScrollsBackFromMemory() async throws {
        FeedViewModel.keptAbove = 60
        FeedViewModel.asideLimit = 90
        let container = try Fixtures.makeContainer()
        for n in 0..<12 { try Fixtures.writeBook(title: "Book \(n)", paragraphs: 60, seed: n + 1, into: ModelContext(container)) }
        let app = AppModel(container: container)
        var clock: TimeInterval = 100
        app.feed.now = { clock }
        app.feed.configure(style: .paragraph, mode: .mix)
        func wait() async throws {
            for _ in 0..<500 where app.feed.prefetcher.isLoading { try await Task.sleep(for: .milliseconds(10)) }
        }
        func textCount() -> Int { app.feed.posts.filter(\.hasText).count }
        try await wait()

        var seen: [FeedPost] = []
        for _ in 0..<40 {
            let top = try XCTUnwrap(app.feed.posts.firstIndex { $0.id == app.feed.scrolledID })
            let next = min(top + 10, app.feed.posts.count - 1)
            seen += app.feed.posts[top..<next]
            app.feed.scrolledID = app.feed.posts[next].id
            app.feed.didScroll(to: app.feed.scrolledID)
            app.feed.feedScrolled(to: 0)
            let before = textCount()
            app.feed.setPassedTextAside()
            XCTAssertEqual(textCount(), before, "Not while the feed moves")
            clock += 1
            app.feed.settleNow()
            let ids = app.feed.posts.map(\.id), place = app.feed.scrolledID
            app.feed.setPassedTextAside()
            XCTAssertEqual(app.feed.posts.map(\.id), ids, "The list stays as it is")
            XCTAssertEqual(app.feed.scrolledID, place)
            XCTAssertLessThan(textCount(), 200, "Little text stays in memory")
            try await wait()
        }
        XCTAssertEqual(seen.count, 400)
        XCTAssertTrue(seen.allSatisfy(\.hasText))
        XCTAssertGreaterThan(app.feed.posts.count - textCount(), 250)

        SegmentQuery.mainThreadReads = 0
        for n in stride(from: seen.count - 1, through: 0, by: -1) {
            // As the row does it: it is built, then it appears.
            let post = app.feed.whole(app.feed.posts[n])
            XCTAssertEqual(post, seen[n], "The same post, with its text")
            app.feed.postAppeared(post.id)
            // About a screen of posts goes by before the background gets time.
            if n % 5 == 0 { try await wait() }
        }
        XCTAssertEqual(SegmentQuery.mainThreadReads, 0, "The text comes from memory")
        app.feed.pulledDown()
        XCTAssertNotEqual(app.feed.posts.first?.id, seen.first?.id, "At the top a pull starts Mix again")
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
