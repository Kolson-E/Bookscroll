import SwiftData
import XCTest
@testable import Bookscroll

/// Reading plans: books read one after another in one feed, the store that keeps the plans,
/// and plans made from a numbered folder.
@MainActor
final class ReadingPlanTests: XCTestCase {
    private var suiteName: String!
    private var defaults: UserDefaults!

    override func setUpWithError() throws {
        suiteName = "ReadingPlanTests-\(UUID().uuidString)"
        defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
    }

    override func tearDownWithError() throws {
        defaults.removePersistentDomain(forName: suiteName)
    }

    private struct Library {
        let source: InMemorySegmentSource
        var books: [FeedBook]
        var segmented: [UUID: SegmentedBook]
    }

    private func makeLibrary(bookCount: Int, paragraphs: Int, chapterEvery: Int = 100) -> Library {
        let source = InMemorySegmentSource()
        var books: [FeedBook] = []
        var segmented: [UUID: SegmentedBook] = [:]
        for i in 0..<bookCount {
            let id = UUID()
            let book = Segmenter.segment(Fixtures.paragraphs(count: paragraphs, chapterEvery: chapterEvery, seed: i + 21))
            source.add(bookID: id, segmented: book)
            segmented[id] = book
            books.append(Fixtures.feedBook(id: id, ordinal: i + 1, title: "Book \(i)", segmented: book))
        }
        return Library(source: source, books: books, segmented: segmented)
    }

    private func plan(_ ids: [UUID]) -> FeedMode {
        .plan(PlanSelection(id: UUID(), name: "Ten-Year Plan", bookIDs: ids))
    }

    // MARK: Feed

    func testThePlanReadsItsBooksOneAfterAnotherInOneFeed() {
        let library = makeLibrary(bookCount: 3, paragraphs: 6)
        let ids = library.books.map(\.id)
        // The plan's order, not the library's.
        let engine = FeedEngine(source: library.source, books: library.books, style: .paragraph,
                                mode: plan([ids[2], ids[0], ids[1]]), seed: 3)
        engine.loadMore(100)
        XCTAssertEqual(engine.posts.map(\.bookID),
                       Array(repeating: ids[2], count: 6) + Array(repeating: ids[0], count: 6) + Array(repeating: ids[1], count: 6),
                       "Each book to its end, then the next, in plan order, in the same timeline")
        XCTAssertEqual(engine.posts.map(\.segment.index), Array(repeating: Array(0..<6), count: 3).flatMap { $0 })
        XCTAssertTrue(engine.isAtEnd)
        XCTAssertTrue(engine.posts.allSatisfy(\.chapterInTitle), "The navigation bar shows the chapter, as in One book mode")
        XCTAssertTrue(engine.posts.allSatisfy { !$0.showsThreadButton }, "Not mixed")
        XCTAssertEqual(engine.posts.indices.filter { engine.posts[$0].startsBook }, [6, 12], "A line marks where each next book begins")
        XCTAssertFalse(engine.posts[6].continuesThread, "A new book does not join the last book's thread")
        XCTAssertEqual(engine.posts.filter(\.continuesThread).count, 15, "Within a book, posts join in threads")
        XCTAssertTrue(engine.posts.allSatisfy { $0.progressLine.isEmpty }, "No percent or chapter on the posts")
        XCTAssertEqual(engine.resumeLineID, nil, "The resume post is first")
    }

    func testFinishedBooksAreSkippedAndThePlanStartsAtTheFirstBookToRead() {
        var library = makeLibrary(bookCount: 3, paragraphs: 5)
        library.books[0].finishedAt = Date()
        let ids = library.books.map(\.id)
        let second = library.segmented[ids[1]]!.paragraphs
        library.books[1].positionOffset = second[2].charStart
        let engine = FeedEngine(source: library.source, books: library.books, style: .paragraph,
                                mode: plan(ids), seed: 1)
        engine.loadMore(4)
        XCTAssertEqual(engine.posts.map(\.bookID), [ids[1], ids[1], ids[1], ids[2]])
        XCTAssertEqual(engine.posts.first?.segment.index, 2, "The current book goes on from its place")
        XCTAssertTrue(engine.hasEarlierPosts, "Earlier posts of the current book can go above, as in One book mode")
        XCTAssertEqual(engine.loadEarlier(), 2)
        XCTAssertEqual(engine.posts.first?.segment.index, 0)
        XCTAssertNotNil(engine.resumeLineID, "\"You were here\" marks the saved place")
        XCTAssertFalse(engine.posts[0].startsBook, "The first book of the feed has no \"next book\" line")
    }

    func testUnseenPostsStayWhenTheLibraryChangesAndTheEndIsReported() {
        let library = makeLibrary(bookCount: 2, paragraphs: 4)
        let ids = library.books.map(\.id)
        let engine = FeedEngine(source: library.source, books: library.books, style: .paragraph, mode: plan(ids), seed: 1)
        engine.loadMore(8)
        XCTAssertEqual(engine.posts.count, 8)
        engine.updateBooks(library.books)
        XCTAssertEqual(engine.posts.count, 8, "The next book's posts stay")
        engine.markShown(through: engine.posts[3].id)
        XCTAssertEqual(engine.takeCompletedBooks(), [ids[0]], "Reaching a book's last post finishes it")
    }

    func testModeChoiceResolvesThePlan() {
        let a = UUID(), b = UUID()
        let saved = ReadingPlan(name: "Classics", bookIDs: [a, b])
        let mode = FeedModeChoice.resolve(modeRaw: "plan", singleBookID: "", feedShelfID: "", focusShelfID: "", shelves: [],
                                          planID: saved.id.uuidString, plans: [saved])
        XCTAssertEqual(mode, .plan(PlanSelection(id: saved.id, name: "Classics", bookIDs: [a, b])))
        XCTAssertTrue(mode.readsInOrder)
        XCTAssertFalse(mode.interleaves)
        XCTAssertEqual(
            FeedModeChoice.resolve(modeRaw: "plan", singleBookID: "", feedShelfID: "", focusShelfID: "", shelves: [],
                                   planID: UUID().uuidString, plans: [saved]),
            .mix,
            "A deleted plan falls back to Mix"
        )
    }

    // MARK: Store

    func testPlansKeepTheirOrderAndEachBookOnce() {
        let store = ReadingPlanStore(defaults: defaults)
        let a = UUID(), b = UUID(), c = UUID()
        let first = store.add(name: "  Ten-Year Plan ", bookIDs: [a, b, a])
        let second = store.add(name: "  ")
        XCTAssertEqual(store.plans.map(\.name), ["Ten-Year Plan", "Reading Plan"])
        XCTAssertEqual(store.plan(id: first)?.bookIDs, [a, b], "Repeats go")
        XCTAssertEqual(store.plan(id: second)?.bookIDs, [], "A plan can start empty (an import fills it)")

        store.setBooks([c, a, b], of: second)
        XCTAssertEqual(store.plan(id: second)?.bookIDs, [c, a, b], "A book can be in several plans")
        store.moveBooks(in: second, fromOffsets: [0], toOffset: 3)
        XCTAssertEqual(store.plan(id: second)?.bookIDs, [a, b, c])
        store.move(fromOffsets: [1], toOffset: 0)
        XCTAssertEqual(store.plans.map(\.id), [second, first])
        store.rename(first, to: "Classics")
        XCTAssertEqual(store.plan(id: first)?.name, "Classics")

        XCTAssertEqual(ReadingPlanStore(defaults: defaults).plans, store.plans, "Kept between launches")

        store.replaceEverywhere(a, with: c)
        XCTAssertEqual(store.plan(id: second)?.bookIDs, [c, b], "A replaced file keeps its place, once")
        XCTAssertEqual(store.plan(id: first)?.bookIDs, [c, b])
        store.removeEverywhere(b)
        store.remove([c], from: first)
        XCTAssertEqual(store.plan(id: first)?.bookIDs, [])
        XCTAssertEqual(store.plan(id: second)?.bookIDs, [c])
        store.delete(first)
        XCTAssertEqual(store.plans.map(\.id), [second])
    }

    func testProgressNamesTheCurrentBook() {
        let a = UUID(), b = UUID(), gone = UUID(), c = UUID()
        let plan = ReadingPlan(name: "P", bookIDs: [a, gone, b, c])
        let library: Set<UUID> = [a, b, c]
        XCTAssertEqual(ReadingPlanStore.progress(of: plan, finished: [], library: library),
                       ReadingPlanProgress(currentID: a, currentNumber: 1, count: 3, finished: 0))
        XCTAssertEqual(ReadingPlanStore.progress(of: plan, finished: [a], library: library),
                       ReadingPlanProgress(currentID: b, currentNumber: 2, count: 3, finished: 1), "Books not in the library do not count")
        XCTAssertEqual(ReadingPlanStore.progress(of: plan, finished: [a, b, c], library: library),
                       ReadingPlanProgress(currentID: nil, currentNumber: nil, count: 3, finished: 3))
    }

    func testFilesAreInPlanOrder() {
        let root = URL(fileURLWithPath: "/tmp/Plan", isDirectory: true)
        let files = ["100 Ulysses.epub", "002 Plato's Apology.epub", "010 The Odyssey.epub", "1 Part/b Second.txt", "1 Part/a First.txt", "003 Plato's Republic.epub"]
            .map { root.appendingPathComponent($0) }
        let order = ReadingListImport.planOrder(ReadingListImport.steps(folder: root, files: files))
        XCTAssertEqual(order.map(\.file.lastPathComponent),
                       ["a First.txt", "b Second.txt", "002 Plato's Apology.epub", "003 Plato's Republic.epub", "010 The Odyssey.epub", "100 Ulysses.epub"])
        XCTAssertTrue(order.allSatisfy { $0.scope == root })
    }

    // MARK: App

    func testFinishingABookMovesTheFeedToTheNextBookWithoutStartingAgain() async throws {
        let container = try Fixtures.makeContainer()
        let context = ModelContext(container)
        let first = try Fixtures.writeBook(title: "Short", paragraphs: 4, seed: 1, into: context)
        let second = try Fixtures.writeBook(title: "Next", paragraphs: 4, seed: 2, into: context)
        let plans = ReadingPlanStore(defaults: defaults)
        let planID = plans.add(name: "Plan", bookIDs: [first, second])
        let app = AppModel(container: container, readingPlans: plans)
        let mode = FeedMode.plan(FeedModeChoice.selection(try XCTUnwrap(plans.plan(id: planID))))
        app.feed.configure(style: .paragraph, mode: mode)

        let posts = app.feed.posts
        XCTAssertEqual(posts.map(\.bookID), Array(repeating: first, count: 4) + Array(repeating: second, count: 4))
        XCTAssertEqual(app.feed.title, "Short", "The title is the book being read")
        XCTAssertEqual(app.feed.planBookID, first)
        XCTAssertNotNil(app.feed.chapterPlace)
        app.feed.scrolledID = posts[4].id
        app.feed.didScroll(to: posts[4].id)
        app.feed.settleNow()
        XCTAssertNotNil(app.store.book(id: first)?.finishedAt, "Scrolling past the last post finishes the book")
        XCTAssertEqual(app.feed.title, "Next")
        XCTAssertEqual(app.feed.planBookID, second)
        XCTAssertEqual(app.feed.posts.map(\.id), posts.map(\.id), "The same feed goes on: nothing starts again")

        // A relaunch starts at the next book.
        let relaunched = AppModel(container: container, readingPlans: ReadingPlanStore(defaults: defaults))
        relaunched.feed.configure(style: .paragraph, mode: mode)
        XCTAssertEqual(relaunched.feed.posts.first?.bookID, second)

        // Deleting a book takes it out of the plan.
        await relaunched.deleteBook(id: second)?.value
        XCTAssertEqual(relaunched.readingPlans.plan(id: planID)?.bookIDs, [first])
    }

    func testAFolderBecomesOnePlanInFileNumberOrder() async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("ReadingPlan-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: folder) }
        func write(_ path: String, seed: Int) throws {
            let url = folder.appendingPathComponent(path)
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            let text = (0..<30).map { "Paragraph \($0) of book \(seed) tells how the river ran past the mill and on to the sea." }
                .joined(separator: "\n\n")
            try text.write(to: url, atomically: true, encoding: .utf8)
        }
        try write("010 Gamma.txt", seed: 3)
        try write("002 Beta.txt", seed: 2)
        try write("001 Alpha.txt", seed: 1)
        try write("003 2001 A Space Odyssey.txt", seed: 4)
        try write("notes.jpg", seed: 9)

        let container = try Fixtures.makeContainer()
        let app = AppModel(container: container, readingPlans: ReadingPlanStore(defaults: defaults))
        await app.derivedBackfill?.value

        let planID = try XCTUnwrap(app.importReadingPlan([folder], name: "Ten-Year Plan"))
        XCTAssertEqual(app.readingPlans.plans.map(\.name), ["Ten-Year Plan"], "One plan, at once")
        XCTAssertEqual(app.planImport?.total, 4, "Only book files count")
        let deadline = Date().addingTimeInterval(30)
        while app.planImport != nil && Date() < deadline {
            try await Task.sleep(nanoseconds: 50_000_000)
        }
        XCTAssertNil(app.planImport, "The import finished")
        XCTAssertEqual(app.readingPlans.plan(id: planID)?.importReport,
                       PlanImportReport(found: 5, notAdded: [.init(name: "notes.jpg", reason: PlanImportReport.unsupportedReason(fileName: "notes.jpg"))]),
                       "The file that is not a book is in the plan's report, with the reason")
        XCTAssertEqual(app.planImportNote?.contains("4 of 5 files added"), true, "\(app.planImportNote ?? "")")
        let titles = { (id: UUID) in app.readingPlans.plan(id: id)?.bookIDs.compactMap { app.store.book(id: $0)?.title } }
        XCTAssertEqual(titles(planID), ["Alpha", "Beta", "2001 A Space Odyssey", "Gamma"],
                       "Every book in one plan, in file-number order; the number is not part of the title")

        // The same folder again: a second plan with the same books, nothing imported twice.
        let bookCount = app.store.allBooks().count
        let again = try XCTUnwrap(app.importReadingPlan([folder], name: ""))
        while app.planImport != nil && Date() < deadline.addingTimeInterval(30) {
            try await Task.sleep(nanoseconds: 50_000_000)
        }
        XCTAssertEqual(app.store.allBooks().count, bookCount, "No duplicates")
        XCTAssertEqual(titles(again), titles(planID))
        XCTAssertEqual(app.readingPlans.plan(id: again)?.name, "Reading Plan")

        // An empty folder makes no plan.
        let empty = folder.appendingPathComponent("empty", isDirectory: true)
        try FileManager.default.createDirectory(at: empty, withIntermediateDirectories: true)
        XCTAssertNil(app.importReadingPlan([empty], name: "Nothing"))
        XCTAssertNotNil(app.planImportNote)
        XCTAssertEqual(app.readingPlans.plans.count, 2)
    }

    /// A folder of 34 files that gave a plan of 15 books: every file that is not in the plan
    /// is reported with its reason, and an EPUB saved as a folder is a book.
    func testEveryFileThatIsNotAddedIsReportedWithItsReason() async throws {
        let folder = try Fixtures.temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: folder) }
        func write(_ path: String, _ text: String) throws {
            let url = folder.appendingPathComponent(path)
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data(text.utf8).write(to: url)
        }
        let book = { (seed: Int) in
            (0..<30).map { "Paragraph \($0) of book \(seed) tells how the river ran past the mill and on to the sea." }.joined(separator: "\n\n")
        }
        try write("001 Alpha.txt", book(1))
        try write("003 Republic.mobi", "BOOKMOBI")
        try write("004 Broken.pdf", "not a pdf at all")
        try write(".DS_Store", "hidden")
        try write("A/002 Same.txt", book(2))
        try write("B/002 Same.txt", book(2))
        // An EPUB saved as a folder, as macOS and Apple Books keep some.
        let epub = "005 Harbour.epub/"
        try write(epub + "mimetype", "application/epub+zip")
        try write(epub + "META-INF/container.xml", EPUBFixture.container)
        try write(epub + "OEBPS/content.opf", EPUBFixture.opf)
        try write(epub + "OEBPS/nav.xhtml", EPUBFixture.nav)
        try write(epub + "OEBPS/Text/cover.xhtml", EPUBFixture.cover)
        try write(epub + "OEBPS/Text/chapter 1.xhtml", EPUBFixture.chapterOne)
        try write(epub + "OEBPS/Text/ch2.xhtml", EPUBFixture.chapterTwo)

        let contents = FolderScan.contents(of: folder, includingNotDownloaded: true)
        XCTAssertEqual(contents.books.map { FolderScan.relativePath(of: $0.url, in: folder) },
                       ["001 Alpha.txt", "004 Broken.pdf", "005 Harbour.epub", "A/002 Same.txt", "B/002 Same.txt"],
                       "The EPUB folder is one book; its pages are not books of their own")
        XCTAssertEqual(contents.others.map(\.lastPathComponent), [])
        XCTAssertEqual(contents.convertible.map(\.url.lastPathComponent), ["003 Republic.mobi"], "A Kindle file is converted to EPUB")

        let app = AppModel(container: try Fixtures.makeContainer(), readingPlans: ReadingPlanStore(defaults: defaults))
        await app.derivedBackfill?.value
        // Converting the Kindle file fails: it is not a real one, and the report says why.
        let planID = try XCTUnwrap(app.importReadingPlan([folder], name: "Plan", converts: true))
        let deadline = Date().addingTimeInterval(60)
        while app.planImport != nil && Date() < deadline {
            try await Task.sleep(nanoseconds: 50_000_000)
        }
        XCTAssertNil(app.planImport, "The import finished")
        let plan = try XCTUnwrap(app.readingPlans.plan(id: planID))
        XCTAssertEqual(plan.bookIDs.compactMap { app.store.book(id: $0)?.title }, ["Alpha", "The Harbour Tales", "Same"])
        let report = try XCTUnwrap(plan.importReport)
        XCTAssertEqual(report.found, 6, "Every visible file counts, not only book files")
        XCTAssertEqual(report.found - report.notAdded.count, plan.bookIDs.count, "Each file is in the plan or in the report")
        let reasons = Dictionary(uniqueKeysWithValues: report.notAdded.map { ($0.name, $0.reason) })
        XCTAssertEqual(Set(reasons.keys), ["003 Republic.mobi", "004 Broken.pdf", "B/002 Same.txt"])
        XCTAssertEqual(reasons["003 Republic.mobi"]?.contains("Kindle"), true, reasons["003 Republic.mobi"] ?? "")
        XCTAssertEqual(reasons["003 Republic.mobi"]?.contains("converted to EPUB"), true, reasons["003 Republic.mobi"] ?? "")
        XCTAssertEqual(reasons["004 Broken.pdf"]?.contains("PDF"), true, reasons["004 Broken.pdf"] ?? "")
        XCTAssertEqual(reasons["B/002 Same.txt"]?.contains("A/002 Same.txt"), true, reasons["B/002 Same.txt"] ?? "")
        XCTAssertEqual(app.planImportNote?.contains("3 of 6 files added"), true, app.planImportNote ?? "")

        // The report lasts (it is saved with the plan) until the reader clears it.
        XCTAssertEqual(ReadingPlanStore(defaults: defaults).plan(id: planID)?.importReport, report)
        app.readingPlans.setImportReport(nil, of: planID)
        XCTAssertNil(ReadingPlanStore(defaults: defaults).plan(id: planID)?.importReport)
    }

    private func waitForPlanImports(_ app: AppModel, seconds: TimeInterval) async throws {
        let deadline = Date().addingTimeInterval(seconds)
        while (app.planImport != nil || !app.readingPlans.importJobs.isEmpty) && Date() < deadline {
            try await Task.sleep(nanoseconds: 50_000_000)
        }
        XCTAssertNil(app.planImport, "The import finished")
        XCTAssertEqual(app.readingPlans.importJobs, [], "No import is left unfinished")
    }

    private func bookText(_ seed: Int) -> String {
        (0..<12).map { "Paragraph \($0) of book \(seed) tells how the river ran past the mill and on to the sea." }.joined(separator: "\n\n")
    }

    /// A large folder: 12 numbered part folders of 10 books each, with files in other formats,
    /// a broken file, the same book twice and hidden files among them. Every visible file is in
    /// the plan, in order, or in the report; none is in both, none is missing.
    func testALargeFolderAccountsForEveryFile() async throws {
        let folder = try Fixtures.temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: folder) }
        func write(_ path: String, _ text: String) throws {
            let url = folder.appendingPathComponent(path)
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data(text.utf8).write(to: url)
        }
        var expectedTitles = ["Introduction"]
        var expectedNotAdded: Set<String> = []
        try write("000 Introduction.txt", bookText(0))
        try write(".DS_Store", "hidden")
        for part in 1...12 {
            for number in 1...10 {
                let name = String(format: "%02d", number) + " Part \(part) Book \(number).txt"
                try write("Part \(part)/\(name)", bookText(part * 100 + number))
                expectedTitles.append("Part \(part) Book \(number)")
            }
            try write("Part \(part)/Part \(part) Notes.mobi", "BOOKMOBI")
            try write("Part \(part)/.hidden.txt", "hidden")
            expectedNotAdded.insert("Part \(part)/Part \(part) Notes.mobi")
        }
        try write("Part 3/Cover.jpg", "image")
        try write("Part 7/Essay.docx", "word")
        try write("Part 9/11 Damaged.pdf", "not a pdf")
        // The same book as Part 1's first book, again in Part 12.
        try write("Part 12/11 Part 1 Book 1.txt", bookText(101))
        expectedNotAdded.formUnion(["Part 3/Cover.jpg", "Part 7/Essay.docx", "Part 9/11 Damaged.pdf", "Part 12/11 Part 1 Book 1.txt"])
        let visibleFiles = 1 + 12 * 10 + 12 + 4

        let app = AppModel(container: try Fixtures.makeContainer(), readingPlans: ReadingPlanStore(defaults: defaults))
        await app.derivedBackfill?.value
        let planID = try XCTUnwrap(app.importReadingPlan([folder], name: "Great Books", converts: false))
        XCTAssertEqual(app.readingPlans.importJobs.count, 1, "The import is saved while it runs")
        try await waitForPlanImports(app, seconds: 300)

        let plan = try XCTUnwrap(app.readingPlans.plan(id: planID))
        let titles = plan.bookIDs.compactMap { app.store.book(id: $0)?.title }
        XCTAssertEqual(titles.count, plan.bookIDs.count, "Every book of the plan is in the library")
        XCTAssertEqual(titles, expectedTitles, "Every book, in folder and file-number order (Part 10 after Part 9)")
        let report = try XCTUnwrap(plan.importReport)
        XCTAssertEqual(report.found, visibleFiles, "Every visible file is counted")
        XCTAssertEqual(Set(report.notAdded.map(\.name)), expectedNotAdded)
        XCTAssertEqual(report.notAdded.count, expectedNotAdded.count, "No file is reported twice")
        XCTAssertEqual(plan.bookIDs.count + report.notAdded.count, report.found, "Each file is in the plan or in the report")
        XCTAssertTrue(report.notAdded.allSatisfy { !$0.reason.isEmpty })
        XCTAssertEqual(app.planImportNote?.contains("\(expectedTitles.count) of \(visibleFiles) files added"), true, app.planImportNote ?? "")
        // The progress the Shelves tab shows counts every book of the plan at once.
        XCTAssertTrue(planProgressText(app, plan: plan).contains("of \(expectedTitles.count)"), planProgressText(app, plan: plan))
    }

    /// Bookscroll closed during an import: at the next launch the import goes on. A file that
    /// was being imported is tried again once; one that Bookscroll closed during twice, or
    /// whose folder cannot be opened again, is reported, not lost.
    func testAnImportCutShortGoesOnAtTheNextLaunch() async throws {
        let folder = try Fixtures.temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: folder) }
        let names = (1...6).map { "0\($0) Volume \($0).txt" }
        for (index, name) in names.enumerated() {
            try Data(bookText(500 + index).utf8).write(to: folder.appendingPathComponent(name))
        }
        let store = ReadingPlanStore(defaults: defaults)
        let planID = store.add(name: "Interrupted")
        store.setImportReport(PlanImportReport(found: 6), of: planID)
        var files = names.map { PlanImportJob.File(name: $0, folder: 0, path: $0) }
        files[1].state = .started
        files[1].starts = 1
        files[2].state = .started
        files[2].starts = 2
        files[3].folder = 1
        let bookmark = try folder.bookmarkData(options: [], includingResourceValuesForKeys: nil, relativeTo: nil)
        store.saveImportJob(PlanImportJob(planID: planID, folders: [bookmark, nil], files: files))

        // The next launch: a new app model on the same saved state.
        let app = AppModel(container: try Fixtures.makeContainer(), readingPlans: ReadingPlanStore(defaults: defaults))
        try await waitForPlanImports(app, seconds: 60)
        let plan = try XCTUnwrap(app.readingPlans.plan(id: planID))
        XCTAssertEqual(plan.bookIDs.compactMap { app.store.book(id: $0)?.title }, ["Volume 1", "Volume 2", "Volume 5", "Volume 6"])
        let report = try XCTUnwrap(plan.importReport)
        XCTAssertEqual(report.notAdded.map(\.name).sorted(), [names[2], names[3]])
        XCTAssertEqual(report.notAdded.first { $0.name == names[2] }?.reason.contains("closed twice"), true)
        XCTAssertEqual(report.notAdded.first { $0.name == names[3] }?.reason.contains("could not be opened again"), true)
        XCTAssertEqual(ReadingPlanStore(defaults: defaults).importJobs, [], "The finished import is no longer saved")
    }

    func testUnsupportedReasonsNameTheKindOfFile() {
        XCTAssertTrue(PlanImportReport.unsupportedReason(fileName: "a.AZW3").contains("Kindle"))
        XCTAssertTrue(PlanImportReport.unsupportedReason(fileName: "a.docx").contains("PDF"))
        XCTAssertTrue(PlanImportReport.unsupportedReason(fileName: "README").contains("extension"))
        XCTAssertTrue(PlanImportReport.unsupportedReason(fileName: "a.xyz").contains(".xyz"))
        // Plans saved before reports existed still load.
        let old = #"[{"id":"7C1B5E0E-55B3-4C49-9E0E-5C8D3C6E2A10","name":"Old","bookIDs":[]}]"#
        XCTAssertEqual(ReadingPlanStore.decode(Data(old.utf8)).first?.name, "Old")
    }

    func testBackupsKeepThePlans() throws {
        let old = #"{"version":1,"createdAt":"2026-01-01T00:00:00Z","books":[],"shelves":[]}"#
        XCTAssertNil(try LibraryBackup.decode(Data(old.utf8)).readingPlans, "Backups from before plans still open")
        let backup = LibraryBackup(createdAt: Date(timeIntervalSince1970: 0), books: [], shelves: [],
                                   readingPlans: [.init(name: "Ten-Year Plan", books: [1, 0])])
        XCTAssertEqual(try LibraryBackup.decode(backup.encoded()).readingPlans, backup.readingPlans)
    }

    func testSeveralSetsAreDeletedTogether() {
        let store = ReadingListStore(defaults: defaults)
        let a = UUID(), b = UUID(), c = UUID()
        let one = store.addSet(bookIDs: [a])!
        let two = store.addSet(bookIDs: [b])!
        store.addSet(bookIDs: [c])
        store.delete([one, two])
        XCTAssertEqual(store.sets.map(\.bookIDs), [[c]])
    }
}
