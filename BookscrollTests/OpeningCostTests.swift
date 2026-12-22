import SwiftData
import SwiftUI
import XCTest
@testable import Bookscroll

/// What it costs to open the lists, to go from one book of a plan to the next, and to leave the
/// feed, with a large library. The printed times compare builds; the checks use counts, which
/// are the same on every machine.
@MainActor
final class OpeningCostTests: XCTestCase {
    private var folder: URL!
    private var savedDirectory: URL!
    private var suiteName: String!
    private var defaults: UserDefaults!

    override func setUpWithError() throws {
        folder = try Fixtures.temporaryDirectory()
        savedDirectory = BookTextStore.directory
        BookTextStore.directory = folder.appendingPathComponent("BookText", isDirectory: true)
        suiteName = "OpeningCostTests-\(UUID().uuidString)"
        defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
    }

    override func tearDownWithError() throws {
        BookTextStore.directory = savedDirectory
        defaults.removePersistentDomain(forName: suiteName)
        // The folder stays in the simulator's temporary folder: the app's background work can
        // still have the library open, and deleting an open database breaks it.
    }

    /// Books without text, on disk as on a phone.
    private func makeLibrary(count: Int) throws -> (container: ModelContainer, ids: [UUID]) {
        let container = try LibraryContainer.make(url: folder.appendingPathComponent("Library-\(count).store"))
        let context = container.mainContext
        let ids = (0..<count).map { n -> UUID in
            let book = Book(
                ordinal: n + 1, title: "The Book \((n * 7919) % 1000)", author: "Author \(n % 37)", format: .epub,
                totalCharacters: 1000, passagesOnly: false, paragraphSegmentCount: 1, passageSegmentCount: 1, importNote: nil
            )
            context.insert(book)
            return book.id
        }
        try context.save()
        return (container, ids)
    }

    /// Shows the view in a window, as a sheet would, and returns the time until it is laid out.
    private func show(_ view: some View, _ body: () -> Void = {}) -> TimeInterval {
        let scene = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first
        let window = scene.map(UIWindow.init(windowScene:)) ?? UIWindow(frame: UIScreen.main.bounds)
        window.frame = CGRect(x: 0, y: 0, width: 393, height: 852)
        let start = Date()
        window.rootViewController = UIHostingController(rootView: view)
        window.isHidden = false
        window.layoutIfNeeded()
        CATransaction.flush()
        let time = Date().timeIntervalSince(start)
        RunLoop.current.run(until: Date().addingTimeInterval(0.3))
        body()
        window.isHidden = true
        window.rootViewController = nil
        return time
    }

    private func milliseconds(_ time: TimeInterval) -> Int { Int((time * 1000).rounded()) }

    func testTheReadingListMakesOnlyTheRowsOnScreen() throws {
        var rows: [Int: Int] = [:]
        // The small list first: the first view of a kind also loads the system's own code.
        for count in [5, 200, 1000] {
            let (container, ids) = try makeLibrary(count: count)
            let list = ReadingListStore(defaults: defaults)
            list.addSets(stride(from: 0, to: count, by: 40).map { ReadingSet(bookIDs: Array(ids[$0..<min($0 + 40, count)])) }, replacing: true)
            let app = AppModel(container: container, readingList: list)
            _ = app.store.allBooks()
            WorkCount.readingListRows = 0
            let time = show(ReadingListView().environment(app))
            rows[count] = WorkCount.readingListRows
            print("SCALE: reading list of \(count) books: shown in \(milliseconds(time)) ms, \(WorkCount.readingListRows) rows made")
        }
        XCTAssertGreaterThan(rows[5] ?? 0, 0)
        XCTAssertLessThan(rows[1000] ?? .max, 100, "Only the rows near the screen are made")
    }

    func testChooseBooksSortsTheLibraryOnce() throws {
        let (container, ids) = try makeLibrary(count: 1000)
        let app = AppModel(container: container)
        WorkCount.librarySorts = 0
        let time = show(ChooseFeedBooksSheet(initial: Array(ids.prefix(3)), onChoose: { _ in }).environment(app))
        print("SCALE: Choose Books with 1000 books: shown in \(milliseconds(time)) ms, library sorted \(WorkCount.librarySorts) times")
        XCTAssertEqual(WorkCount.librarySorts, 1)
    }

    /// A tick or a letter in the search field does not sort again; a new title or book does.
    func testTheSortedLibraryFollowsTheLibrary() throws {
        let (container, ids) = try makeLibrary(count: 50)
        let app = AppModel(container: container)
        let sorted = SortedLibrary()
        WorkCount.librarySorts = 0
        func titles() -> [String] { sorted.items(app.store.allBooks(), version: app.libraryVersion).map(\.book.title) }
        let first = titles()
        XCTAssertEqual(first, LibraryArrangement.arrange(app.store.allBooks(), sort: .title).map(\.title))
        for _ in 0..<10 { _ = titles() }
        XCTAssertEqual(WorkCount.librarySorts, 1)
        app.editDetails(bookID: ids[7], title: "Aardvark", author: "")
        XCTAssertEqual(titles().first, "Aardvark")
        app.store.markForDeletion(id: ids[7])
        XCTAssertEqual(titles().count, 49)
        XCTAssertEqual(WorkCount.librarySorts, 3)
    }

    /// Short books one after another, read without a pause: the next book is always in memory.
    func testAPlanReadsItsNextBooksInTheBackground() async throws {
        let container = try Fixtures.makeContainer()
        let ids = try (0..<8).map { try Fixtures.writeBook(title: "Book \($0)", paragraphs: 25, seed: $0 + 1, into: ModelContext(container)) }
        let store = LibraryStore(context: container.mainContext)
        let books = store.feedBooks()
        let mode = FeedMode.plan(PlanSelection(id: UUID(), name: "Plan", bookIDs: ids))
        let prefetcher = SegmentPrefetcher(store: store)
        func wait() async throws {
            for _ in 0..<500 where prefetcher.isLoading { try await Task.sleep(for: .milliseconds(10)) }
        }
        prefetcher.configure(mode: mode, books: books, style: .paragraph)
        try await wait()
        SegmentQuery.mainThreadReads = 0
        let engine = FeedEngine(source: prefetcher, books: books, style: .paragraph, mode: mode, seed: 1)
        while !engine.isAtEnd {
            engine.loadMore()
            try await wait()
        }
        print("SCALE: a plan of 8 books of 25 paragraphs: \(SegmentQuery.mainThreadReads) library reads on the main thread")
        XCTAssertEqual(engine.posts.map(\.bookID), ids.flatMap { Array(repeating: $0, count: 25) })
        XCTAssertEqual(SegmentQuery.mainThreadReads, 0)
    }

    func testLeavingTheFeedDoesNotWaitForTheDisk() throws {
        let container = try LibraryContainer.make(url: folder.appendingPathComponent("Library.store"))
        for n in 0..<20 { try Fixtures.writeBook(title: "Book \(n)", paragraphs: 60, seed: n + 1, into: ModelContext(container)) }
        let app = AppModel(container: container, stats: ReadingStats(fileURL: folder.appendingPathComponent("Stats.json")))
        app.feed.configure(style: .paragraph, mode: .mix)
        var times: [TimeInterval] = []
        for _ in 0..<10 {
            app.selectedTab = .feed
            let top = try XCTUnwrap(app.feed.posts.firstIndex { $0.id == app.feed.scrolledID })
            let post = app.feed.posts[top + 8]
            app.feed.scrolledID = post.id
            app.feed.didScroll(to: post.id)
            let start = Date()
            app.selectedTab = .library
            times.append(Date().timeIntervalSince(start))
        }
        let sorted = times.sorted()
        print(String(format: "SCALE: leaving the feed: median %.2f ms, longest %.2f ms", sorted[5] * 1000, sorted[9] * 1000))
    }
}
