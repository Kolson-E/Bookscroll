import SwiftData
import XCTest
@testable import Bookscroll

/// Read in context, marks, Saved, delete and "Continue in feed" through the app model.
@MainActor
final class AppFlowTests: XCTestCase {
    private func makeApp(books: [(String, Int)]) throws -> (AppModel, [UUID]) {
        let container = try Fixtures.makeContainer()
        var ids: [UUID] = []
        for (n, book) in books.enumerated() {
            ids.append(try Fixtures.writeBook(title: book.0, paragraphs: book.1, chapterEvery: 12, seed: n + 1, into: ModelContext(container)))
        }
        let app = AppModel(container: container)
        app.feed.configure(style: .paragraph, mode: .mix)
        return (app, ids)
    }

    // MARK: Read in context

    func testReaderLoadsAWindowAroundThePostAndPagesBothWays() throws {
        let (app, ids) = try makeApp(books: [("Long", 300)])
        let book = try XCTUnwrap(app.store.feedBook(id: ids[0]))
        let target = try XCTUnwrap(app.store.segments(book: book, style: .paragraph, from: 100, limit: 1).first)
        let model = ContextReaderModel(store: app.store, book: book, charStart: target.charStart, charEnd: target.charEnd)

        XCTAssertEqual(model.anchorIndex, 100)
        XCTAssertEqual(model.paragraphs.first?.index, 100 - ContextReaderModel.window)
        XCTAssertEqual(model.paragraphs.last?.index, 100 + ContextReaderModel.window)
        XCTAssertEqual(model.paragraphs.map(\.index), Array(75...125))
        XCTAssertEqual(model.paragraphs.filter(model.isHighlighted).map(\.index), [100])
        XCTAssertEqual(model.continueOffset, target.charStart, "Before scrolling, continue from the post")

        var guardCount = 0
        while model.canLoadEarlier && guardCount < 100 { model.loadEarlier(); guardCount += 1 }
        XCTAssertEqual(model.paragraphs.map(\.index), Array(0...125), "Contiguous to the start, no gaps or repeats")

        model.topVisibleIndex = 90
        XCTAssertEqual(model.continueOffset, model.paragraphs[90].charStart)

        // Chapter headings appear at the top and where the chapter changes.
        XCTAssertEqual(model.chapterHeading(before: 0), "Chapter 1")
        XCTAssertNil(model.chapterHeading(before: 1))
        XCTAssertEqual(model.chapterHeading(before: 12), "Chapter 2")

        // Paging to the end keeps at most `maximumParagraphs`: the oldest go.
        while model.canLoadLater && guardCount < 200 { model.loadLater(); guardCount += 1 }
        let limit = ContextReaderModel.maximumParagraphs
        XCTAssertEqual(model.paragraphs.map(\.index), Array((300 - limit)..<300), "The last \(limit) paragraphs, contiguous")
        XCTAssertTrue(model.canLoadEarlier, "The paragraphs let go can be read again")
        model.loadEarlier()
        XCTAssertEqual(model.paragraphs.first?.index, 300 - limit - ContextReaderModel.window)
        XCTAssertEqual(model.paragraphs.count, limit)
    }

    func testReaderHighlightsEveryParagraphOfAPassage() throws {
        let (app, ids) = try makeApp(books: [("Passages", 80)])
        let book = try XCTUnwrap(app.store.feedBook(id: ids[0]))
        let passages = app.store.segments(book: book, style: .passage, from: 0, limit: 200)
        let wide = try XCTUnwrap(passages.first { passage in
            app.store.segmentsOverlapping(start: passage.charStart, end: passage.charEnd, book: book, style: .paragraph).count > 1
        }, "The fixture has a passage spanning paragraphs")
        let model = ContextReaderModel(store: app.store, book: book, charStart: wide.charStart, charEnd: wide.charEnd)
        let highlighted = model.paragraphs.filter(model.isHighlighted).map(\.index)
        let expected = app.store.segmentsOverlapping(start: wide.charStart, end: wide.charEnd, book: book, style: .paragraph).map(\.index)
        XCTAssertEqual(highlighted, expected)
    }

    func testOpenReaderAndContinueInFeed() throws {
        let (app, ids) = try makeApp(books: [("Alpha", 60), ("Beta", 60)])
        let post = try XCTUnwrap(app.feed.posts.first)
        app.openReader(for: post)
        let model = try XCTUnwrap(app.readerRequest?.model)
        XCTAssertEqual(model.book.id, post.bookID)

        let book = try XCTUnwrap(app.store.feedBook(id: ids[1]))
        let target = try XCTUnwrap(app.store.segments(book: book, style: .paragraph, from: 30, limit: 1).first)
        app.selectedTab = .saved
        app.continueInFeed(bookID: ids[1], offset: target.charStart)

        XCTAssertNil(app.readerRequest)
        XCTAssertEqual(app.selectedTab, .feed)
        XCTAssertEqual(app.store.book(id: ids[1])?.positionOffset, target.charStart)
        XCTAssertEqual(app.feed.posts.first?.bookID, ids[1])
        XCTAssertEqual(app.feed.posts.first?.segment.index, 30)
        XCTAssertEqual(app.feed.scrolledID, app.feed.posts.first?.id)
    }

    // MARK: Marks and Saved

    func testBookmarksToggleTakeColoursAndShowInSaved() throws {
        let (app, _) = try makeApp(books: [("Alpha", 40)])
        let posts = Array(app.feed.posts.prefix(3))
        XCTAssertEqual(posts.count, 3)

        app.marks.toggle(.bookmark, posts[0])
        app.marks.toggle(.bookmark, posts[1])
        app.marks.toggle(.bookmark, posts[2])
        XCTAssertEqual(app.marks.bookmarkColor(posts[0]), .noHighlight, "A new bookmark has no highlight")
        XCTAssertTrue(app.marks.bookmarkHighlights(for: posts[0]).isEmpty, "No highlight, no colour on the text")
        XCTAssertEqual(app.store.allMarks().count, 3, "Marks are saved")

        app.marks.setBookmarkColor(.red, posts[1])
        app.marks.setBookmarkColor(.yellow, posts[2])
        XCTAssertEqual(app.marks.bookmarkColor(posts[1]), .red)
        let highlight = try XCTUnwrap(app.marks.bookmarkHighlights(for: posts[1]).first)
        XCTAssertEqual(highlight.color, .red)
        XCTAssertEqual(highlight.range, NSRange(location: 0, length: (posts[1].segment.text as NSString).length), "The whole post is coloured")
        XCTAssertEqual(app.store.allMarks().count, 3, "A colour does not add a bookmark")

        // A colour on a post without a bookmark bookmarks it; a second add does nothing.
        let fourth = try XCTUnwrap(app.feed.posts.dropFirst(3).first)
        app.marks.setBookmarkColor(.blue, fourth)
        XCTAssertEqual(app.marks.bookmarkColor(fourth), .blue)
        app.marks.addBookmark(fourth)
        XCTAssertEqual(app.store.allMarks().count, 4)

        XCTAssertEqual(app.savedPosts(filter: .bookmarked, style: .paragraph).map(\.id), [fourth.id, posts[2].id, posts[1].id, posts[0].id], "Newest first")
        XCTAssertEqual(app.savedPosts(filter: .bookmarked, style: .paragraph, color: .red).map(\.id), [posts[1].id])
        XCTAssertEqual(app.savedPosts(filter: .bookmarked, style: .paragraph, color: .noHighlight).map(\.id), [posts[0].id])
        XCTAssertTrue(app.savedPosts(filter: .highlights, style: .paragraph).isEmpty)
        XCTAssertEqual(app.bookmarkCounts(), [.noHighlight: 1, .red: 1, .yellow: 1, .blue: 1])

        // In Passages style the same marks show as the passages that overlap them.
        let passages = app.savedPosts(filter: .bookmarked, style: .passage, color: .red)
        XCTAssertFalse(passages.isEmpty)
        XCTAssertTrue(passages.allSatisfy { $0.segment.style == .passage && app.marks.bookmarkColor($0) == .red })

        app.marks.toggle(.bookmark, posts[0])
        XCTAssertNil(app.marks.bookmarkColor(posts[0]))
        XCTAssertEqual(app.store.allMarks().count, 3)

        // A fresh app (relaunch) reads the same marks and colours.
        let relaunched = AppModel(container: app.container)
        XCTAssertEqual(relaunched.marks.bookmarkColor(posts[1]), .red)
        XCTAssertEqual(relaunched.marks.bookmarkColor(posts[2]), .yellow)
        XCTAssertNil(relaunched.marks.bookmarkColor(posts[0]))
    }

    func testLikesBecomeBookmarks() throws {
        let (app, ids) = try makeApp(books: [("Alpha", 40)])
        let posts = Array(app.feed.posts.prefix(2))
        // A like where a bookmark already is goes; the other like becomes a bookmark.
        app.store.addMark(kind: .bookmark, bookID: ids[0], charStart: posts[0].segment.charStart, charEnd: posts[0].segment.charEnd)
        let context = ModelContext(app.container)
        for post in posts {
            let like = Mark(bookID: ids[0], kind: .like, charStart: post.segment.charStart, charEnd: post.segment.charEnd)
            context.insert(like)
        }
        try context.save()
        XCTAssertEqual(LibraryStore(context: ModelContext(app.container)).convertLikesToBookmarks(), 2)
        let marks = LibraryStore(context: ModelContext(app.container)).allMarks()
        XCTAssertEqual(marks.count, 2)
        XCTAssertTrue(marks.allSatisfy { $0.kind == .bookmark && $0.color == .noHighlight })
        // addMark never stores a like.
        XCTAssertEqual(app.store.addMark(kind: .like, bookID: ids[0], charStart: 0, charEnd: 5)?.kind, .bookmark)
    }

    // MARK: Delete

    func testDeleteHidesTheBookAtOnceAndRemovesItsRows() async throws {
        let (app, ids) = try makeApp(books: [("Keep", 30), ("Drop", 50)])
        let dropPost = try XCTUnwrap(app.feed.posts.first { $0.bookID == ids[1] })
        app.marks.toggle(.bookmark, dropPost)
        XCTAssertEqual(app.savedPosts(filter: .bookmarked, style: .paragraph).count, 1)

        let task = app.deleteBook(id: ids[1])
        XCTAssertNotNil(task)
        XCTAssertEqual(app.feed.books.map(\.id), [ids[0]], "Gone from the feed before the rows are deleted")
        XCTAssertFalse(app.feed.posts.contains { $0.bookID == ids[1] })
        XCTAssertTrue(app.store.feedBooks().allSatisfy { $0.id != ids[1] }, "Gone from the Library")
        XCTAssertTrue(app.savedPosts(filter: .bookmarked, style: .paragraph).isEmpty, "Gone from Saved")
        XCTAssertNil(app.deleteBook(id: ids[1]), "A second swipe does nothing")

        _ = await task?.value
        XCTAssertEqual(try Fixtures.segmentCount(bookID: ids[1], in: app.container), 0)
        XCTAssertGreaterThan(try Fixtures.segmentCount(bookID: ids[0], in: app.container), 0)
        XCTAssertTrue(app.store.allMarks().isEmpty)
        XCTAssertNil(app.errorMessage)
        XCTAssertEqual(app.libraryVersion, 1)
    }

    func testDeletingSeveralBooksIsOneChangeThatKeepsTheLibraryListInPlace() async throws {
        let (app, ids) = try makeApp(books: [("Keep", 30), ("Drop A", 30), ("Drop B", 30)])
        let listVersion = app.libraryListVersion
        let version = app.libraryVersion
        let task = app.deleteBooks(ids: [ids[1], ids[2], ids[1]])
        XCTAssertNotNil(task)
        XCTAssertEqual(app.store.feedBooks().map(\.id), [ids[0]], "Both hidden at once")
        XCTAssertEqual(app.feed.books.map(\.id), [ids[0]])
        XCTAssertNil(app.deleteBooks(ids: [ids[1], ids[2]]), "Already on their way out")
        _ = await task?.value
        XCTAssertEqual(try Fixtures.segmentCount(bookID: ids[1], in: app.container), 0)
        XCTAssertEqual(try Fixtures.segmentCount(bookID: ids[2], in: app.container), 0)
        XCTAssertGreaterThan(try Fixtures.segmentCount(bookID: ids[0], in: app.container), 0)
        XCTAssertEqual(app.libraryVersion, version + 1, "One refresh for the whole batch")
        XCTAssertEqual(app.libraryListVersion, listVersion, "The Library list is not built again, so it keeps its scroll position")
        XCTAssertNil(app.errorMessage)
    }

    func testAnInterruptedDeletionFinishesAtLaunch() async throws {
        let container = try Fixtures.makeContainer()
        let keep = try Fixtures.writeBook(title: "Keep", paragraphs: 20, into: ModelContext(container))
        let drop = try Fixtures.writeBook(title: "Drop", paragraphs: 20, seed: 2, into: ModelContext(container))
        // The app stopped after hiding the book, before its rows were deleted.
        LibraryStore(context: ModelContext(container)).markForDeletion(id: drop)

        let app = AppModel(container: container)
        XCTAssertEqual(app.resumedDeletions.count, 1)
        for task in app.resumedDeletions { await task.value }
        XCTAssertEqual(try Fixtures.segmentCount(bookID: drop, in: container), 0)
        XCTAssertEqual(app.store.feedBooks().map(\.id), [keep])
        XCTAssertTrue(BookDeleter.pendingBookIDs(in: ModelContext(container)).isEmpty)
    }

    func testDeletingTheOneBookInOneBookModeFallsBackToMix() async throws {
        let (app, ids) = try makeApp(books: [("Keep", 30), ("Drop", 30)])
        app.feed.configure(style: .paragraph, mode: .single(ids[1]))
        XCTAssertEqual(app.feed.title, "Drop")
        XCTAssertTrue(app.feed.posts.allSatisfy { $0.bookID == ids[1] })

        _ = await app.deleteBook(id: ids[1])?.value
        XCTAssertEqual(app.feed.mode, .mix)
        XCTAssertEqual(app.feed.title, "Feed")
        XCTAssertFalse(app.feed.posts.isEmpty)
        XCTAssertTrue(app.feed.posts.allSatisfy { $0.bookID == ids[0] })
    }

    // MARK: Feed position

    /// One book mode scrolls back to the start of the chapter; with "Scroll back through the
    /// book" on, to the start of the book. The place stays where it was.
    func testOneBookModeScrollsBackToTheChapterStart() throws {
        let (app, ids) = try makeApp(books: [("Alpha", 80)])
        let book = try XCTUnwrap(app.store.feedBook(id: ids[0]))
        let place = try XCTUnwrap(app.store.segments(book: book, style: .paragraph, from: 30, limit: 1).first)
        app.store.setPosition(bookID: ids[0], offset: place.charStart)
        app.feed.scrollsBack = { false }
        app.feed.configure(style: .paragraph, mode: .single(ids[0]))
        XCTAssertEqual(app.feed.posts.first?.segment.index, 30)

        app.feed.postAppeared(try XCTUnwrap(app.feed.posts.first?.id))
        XCTAssertEqual(app.feed.posts.first?.segment.index, 24, "Chapters are 12 paragraphs: chapter 3 starts at 24")
        XCTAssertEqual(app.feed.posts.first?.segment.chapter, place.chapter)
        app.feed.postAppeared(try XCTUnwrap(app.feed.posts.first?.id))
        XCTAssertEqual(app.feed.posts.first?.segment.index, 24, "No further than the chapter")
        XCTAssertEqual(app.store.book(id: ids[0])?.positionOffset, place.charStart, "The place does not move back")

        app.feed.scrollsBack = { true }
        app.feed.postAppeared(try XCTUnwrap(app.feed.posts.first?.id))
        XCTAssertEqual(app.feed.posts.first?.segment.index, 0, "With the setting on, back to the start of the book")
    }

    /// Earlier posts load while the feed stands still, long before the first post shows, and
    /// never in the middle of a flick.
    func testEarlierPostsLoadWhileTheFeedStandsStill() async throws {
        let (app, ids) = try makeApp(books: [("Alpha", 400)])
        let book = try XCTUnwrap(app.store.feedBook(id: ids[0]))
        let place = try XCTUnwrap(app.store.segments(book: book, style: .paragraph, from: 300, limit: 1).first)
        app.store.setPosition(bookID: ids[0], offset: place.charStart)
        var clock: TimeInterval = 100
        app.feed.now = { clock }
        app.feed.scrollsBack = { true }
        app.feed.configure(style: .paragraph, mode: .single(ids[0]))
        app.feed.postAppeared(try XCTUnwrap(app.feed.posts.first?.id))
        let top = 300 - FeedViewModel.earlierPageSize
        XCTAssertEqual(app.feed.posts.first?.segment.index, top)
        XCTAssertEqual(app.feed.posts.first { $0.id == app.feed.scrolledID }?.segment.index, 300, "The place on screen stays")

        // In a flick: a post near the first one shows, and the list stays as it is.
        app.feed.feedScrolled(to: 1000)
        app.feed.postAppeared(app.feed.posts[20].id)
        try await Task.sleep(for: .milliseconds(400))
        XCTAssertEqual(app.feed.posts.first?.segment.index, top, "Not while the feed moves")
        // It stands still.
        clock += 1
        for _ in 0..<100 where app.feed.posts.first?.segment.index == top { try await Task.sleep(for: .milliseconds(50)) }
        XCTAssertEqual(app.feed.posts.first?.segment.index, top - FeedViewModel.earlierPageSize)
        let indexes = app.feed.posts.map(\.segment.index)
        XCTAssertEqual(indexes, Array((indexes.first ?? 0)...(indexes.last ?? 0)))
    }

    /// Mix and One book mode can start with the same post. Its row is on screen already, so it
    /// does not appear again; the posts before it load all the same, also after a refresh.
    func testEarlierPostsLoadWhenTheFirstPostWasAlreadyOnScreen() async throws {
        let (app, ids) = try makeApp(books: [("Alpha", 400)])
        let book = try XCTUnwrap(app.store.feedBook(id: ids[0]))
        let place = try XCTUnwrap(app.store.segments(book: book, style: .paragraph, from: 300, limit: 1).first)
        app.store.setPosition(bookID: ids[0], offset: place.charStart)
        app.feed.scrollsBack = { true }
        app.feed.reloadFromLibrary()
        let first = app.feed.posts.first?.id
        app.feed.configure(style: .paragraph, mode: .single(ids[0]))
        XCTAssertEqual(app.feed.posts.first?.id, first, "The same post is at the top")
        func waitForEarlier() async throws {
            for _ in 0..<100 where app.feed.posts.first?.segment.index == 300 { try await Task.sleep(for: .milliseconds(50)) }
            XCTAssertEqual(app.feed.posts.first?.segment.index, 300 - FeedViewModel.earlierPageSize)
            XCTAssertEqual(app.feed.scrolledID, first, "The place on screen stays")
        }
        try await waitForEarlier()
        app.feed.refresh()
        XCTAssertEqual(app.feed.posts.first?.id, first)
        try await waitForEarlier()
    }

    /// The last posts of a book cannot scroll to the top of the screen. The book is finished when
    /// the feed stands still at its end and the last post was there long enough to read.
    func testReadingTheLastScreenFinishesTheBook() async throws {
        let (app, ids) = try makeApp(books: [("Alpha", 6)])
        var clock: TimeInterval = 100
        app.feed.now = { clock }
        app.feed.configure(style: .paragraph, mode: .single(ids[0]))
        app.feed.loadMore()
        XCTAssertTrue(app.feed.isAtEnd)
        let last = try XCTUnwrap(app.feed.posts.last)
        for post in app.feed.posts { app.feed.postVisibility(post.id, isVisible: true) }
        app.feed.feedScrolled(to: 10)
        app.feed.feedScrolled(to: 0)

        clock += 1
        XCTAssertFalse(app.feed.finishAtEnd(), "The feed moved a moment ago")
        app.selectedTab = .library
        clock += 600
        app.selectedTab = .feed
        XCTAssertFalse(app.feed.finishAtEnd(), "Time in another tab does not count")
        clock += 60
        app.feed.endVisibility(true)
        for _ in 0..<100 where app.store.book(id: ids[0])?.positionOffset != last.segment.charStart {
            try await Task.sleep(for: .milliseconds(50))
            clock += 0.05
        }
        app.feed.settleNow()
        let book = try XCTUnwrap(app.store.book(id: ids[0]))
        XCTAssertEqual(book.positionOffset, last.segment.charStart)
        XCTAssertNotNil(book.finishedAt)
        XCTAssertEqual(app.feed.posts.last?.id, last.id, "The feed stays where it is")
    }

    /// Quick flicks at the first post keep the feed bouncing: the posts before it load anyway.
    func testEarlierPostsLoadWhileTheFeedBouncesAtItsStart() async throws {
        let (app, ids) = try makeApp(books: [("Alpha", 400)])
        let book = try XCTUnwrap(app.store.feedBook(id: ids[0]))
        let place = try XCTUnwrap(app.store.segments(book: book, style: .paragraph, from: 300, limit: 1).first)
        app.store.setPosition(bookID: ids[0], offset: place.charStart)
        app.feed.scrollsBack = { true }
        app.feed.configure(style: .paragraph, mode: .single(ids[0]))
        for n in 0..<150 where app.feed.posts.first?.segment.index == 300 {
            app.feed.feedScrolled(to: CGFloat(-n))
            try await Task.sleep(for: .milliseconds(20))
        }
        XCTAssertEqual(app.feed.posts.first?.segment.index, 300 - FeedViewModel.earlierPageSize)
    }

    /// A pull at the top of a book shows what comes before; it does not start the feed again
    /// while there is more above.
    func testAPullAtTheTopOfABookLoadsEarlierPosts() throws {
        let (app, ids) = try makeApp(books: [("Alpha", 400)])
        let book = try XCTUnwrap(app.store.feedBook(id: ids[0]))
        let place = try XCTUnwrap(app.store.segments(book: book, style: .paragraph, from: 100, limit: 1).first)
        app.store.setPosition(bookID: ids[0], offset: place.charStart)
        app.feed.scrollsBack = { true }
        app.feed.configure(style: .paragraph, mode: .single(ids[0]))
        let first = app.feed.scrolledID
        app.feed.pulledDown()
        XCTAssertEqual(app.feed.posts.first?.segment.index, 100 - FeedViewModel.earlierPageSize)
        XCTAssertEqual(app.feed.scrolledID, first, "The place on screen stays")
        app.feed.pulledDown()
        XCTAssertEqual(app.feed.posts.first?.segment.index, 0, "Never back to the saved place")
        app.feed.pulledDown()
        XCTAssertEqual(app.feed.posts.first?.segment.index, 100, "At the start of the book it goes back to the saved place")
    }

    /// A sheet's flag that stayed on after its sheet could not show must not make the next
    /// taps do nothing.
    func testTheReadingListOpensAfterASheetThatNeverShowed() async throws {
        let (app, ids) = try makeApp(books: [("Alpha", 20)])
        app.presentJump(bookID: ids[0])
        app.presentReadingList()
        XCTAssertNil(app.jumpRequest, "A request left behind does not keep the list away")
        XCTAssertTrue(app.isReadingListPresented)
        // The flag is still on: the next tap turns it off and on, so SwiftUI presents again.
        app.presentReadingList()
        XCTAssertFalse(app.isReadingListPresented)
        for _ in 0..<50 where !app.isReadingListPresented { try await Task.sleep(for: .milliseconds(10)) }
        XCTAssertTrue(app.isReadingListPresented)
    }

    /// "Continue in feed from here" for a book the feed does not show opens that book.
    func testContinueInFeedOpensABookTheFeedDoesNotShow() throws {
        let defaults = UserDefaults.standard
        let keys = ["feedMode", "singleBookID", FocusFeed.key]
        let saved = keys.map { defaults.object(forKey: $0) }
        defer { for (key, value) in zip(keys, saved) { defaults.set(value, forKey: key) } }
        let (app, ids) = try makeApp(books: [("Alpha", 40), ("Beta", 40)])
        let beta = try XCTUnwrap(app.store.feedBook(id: ids[1]))
        let place = try XCTUnwrap(app.store.segments(book: beta, style: .paragraph, from: 12, limit: 1).first)

        FocusFeed.set(shelfID: UUID())
        app.feed.configure(style: .paragraph, mode: .single(ids[0]))
        app.continueInFeed(bookID: ids[1], offset: place.charStart)
        XCTAssertEqual(app.feed.mode, .single(ids[1]))
        XCTAssertEqual(app.feed.posts.first?.segment.index, 12)
        XCTAssertEqual(defaults.string(forKey: "feedMode"), "single")
        XCTAssertNil(defaults.string(forKey: FocusFeed.key), "The Focus shelf does not take the feed back")

        // A feed that shows the book stays as it is.
        app.feed.configure(style: .paragraph, mode: .mix)
        app.continueInFeed(bookID: ids[1], offset: place.charStart)
        XCTAssertEqual(app.feed.mode, .mix)
        XCTAssertEqual(app.feed.posts.first?.bookID, ids[1])
    }

    /// Scrolling inside one book changes the top post, not what the title and toolbar show.
    func testTheTitleOnlyChangesWithTheBookAtTheTop() throws {
        let (app, ids) = try makeApp(books: [("Alpha", 60)])
        app.feed.configure(style: .paragraph, mode: .plan(PlanSelection(id: UUID(), name: "Plan", bookIDs: ids)))
        let changed = expectation(description: "The title or the toolbar changed")
        changed.isInverted = true
        withObservationTracking {
            _ = app.feed.title
            _ = app.feed.planBookID
        } onChange: { changed.fulfill() }
        for post in app.feed.posts.prefix(20) {
            app.feed.scrolledID = post.id
            app.feed.didScroll(to: post.id)
        }
        // The navigation bar is not drawn again at every post.
        wait(for: [changed], timeout: 0.2)
        XCTAssertEqual(app.feed.title, "Alpha")
    }

    /// Posts on screen long enough to read count in the stats; posts that went by too fast do
    /// not, but the place in the book still moves past them.
    func testOnlyPostsOnScreenLongEnoughCountAsRead() throws {
        let (app, ids) = try makeApp(books: [("Alpha", 80)])
        var clock: TimeInterval = 1_000
        app.feed.now = { clock }
        app.feed.configure(style: .paragraph, mode: .single(ids[0]))
        let posts = app.feed.posts
        XCTAssertGreaterThan(posts.count, 14)

        // A screen of four posts read for a minute, then flicked away in one move.
        for post in posts[0...3] { app.feed.postVisibility(post.id, isVisible: true) }
        clock += 60
        for post in posts[0...2] { app.feed.postVisibility(post.id, isVisible: false) }
        app.feed.didScroll(to: posts[3].id)
        app.feed.settleNow()
        let screen = posts[3].segment.charStart - posts[0].segment.charStart
        XCTAssertEqual(app.stats.day(.now).characters, screen, "Read, then flicked: it all counts")
        XCTAssertEqual(app.stats.day(.now).skimmedCharacters, 0)

        // Posts 4 to 12 each go by in a tenth of a second.
        app.feed.postVisibility(posts[3].id, isVisible: false)
        for post in posts[4...12] {
            app.feed.postVisibility(post.id, isVisible: true)
            clock += 0.1
            app.feed.postVisibility(post.id, isVisible: false)
        }
        app.feed.didScroll(to: posts[13].id)
        app.feed.settleNow()
        let post3 = posts[4].segment.charStart - posts[3].segment.charStart
        XCTAssertEqual(app.stats.day(.now).characters, screen + post3, "Only post 3, which was on screen for a minute, counts")
        XCTAssertEqual(app.stats.day(.now).skimmedCharacters, posts[13].segment.charStart - posts[4].segment.charStart)
        XCTAssertEqual(app.store.book(id: ids[0])?.positionOffset, posts[13].segment.charStart, "The place still moves past skimmed posts")
    }

    func testScrollingSavesPositionsOnlyForShownPosts() throws {
        let (app, ids) = try makeApp(books: [("Alpha", 80)])
        var clock: TimeInterval = 1_000
        app.feed.now = { clock }
        app.feed.configure(style: .paragraph, mode: .single(ids[0]))
        let posts = app.feed.posts
        XCTAssertGreaterThan(posts.count, 12)

        // The posts were on screen long enough to read.
        for post in posts[0...10] { app.feed.postVisibility(post.id, isVisible: true) }
        clock += 600
        app.feed.didScroll(to: posts[10].id)
        app.feed.settleNow()
        XCTAssertEqual(app.store.book(id: ids[0])?.positionOffset, posts[10].segment.charStart)
        app.feed.didScroll(to: posts[4].id)
        app.feed.settleNow()
        XCTAssertEqual(app.store.book(id: ids[0])?.positionOffset, posts[10].segment.charStart, "Scrolling back never moves the position back")
        XCTAssertEqual(app.stats.totalCharacters, posts[10].segment.charStart, "Reading stats count the text moved past, once")

        // Switching style resumes at the passage that holds the saved offset.
        app.feed.configure(style: .passage, mode: .single(ids[0]))
        let first = try XCTUnwrap(app.feed.posts.first)
        XCTAssertTrue(first.segment.contains(offset: posts[10].segment.charStart))
    }
}
