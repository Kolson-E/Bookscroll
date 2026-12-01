import SwiftData
import XCTest
@testable import Bookscroll

/// Import Books in Order (files and folders become sets in name order) and Paste a List
/// (written titles become sets of library books).
@MainActor
final class ReadingListImportTests: XCTestCase {
    private let root = URL(fileURLWithPath: "/Lists/Summer")

    private func file(_ path: String) -> URL { root.appendingPathComponent(path) }

    // MARK: Order

    func testAFoldersBooksAreSetsInNameOrderAndSubfoldersAreOneSet() {
        let files = [
            file("1 Classics/b Persuasion.epub"),
            file("1 Classics/a Emma.epub"),
            file("10 Middlemarch.pdf"),
            file("2 Dune.epub"),
            file("Extra/Deep/Walden.txt"),
        ]
        let steps = ReadingListImport.steps(folder: root, files: files)
        XCTAssertEqual(steps.map(\.name), ["1 Classics", "", "", "Extra"], "Numbers sort as numbers: 2 before 10")
        XCTAssertEqual(steps[0].files.map(\.lastPathComponent), ["b Persuasion.epub", "a Emma.epub"], "A set keeps the scan's order")
        XCTAssertEqual(steps[1].files.map(\.lastPathComponent), ["2 Dune.epub"])
        XCTAssertEqual(steps[2].files.map(\.lastPathComponent), ["10 Middlemarch.pdf"])
        XCTAssertEqual(steps[3].files.map(\.lastPathComponent), ["Walden.txt"], "Any depth joins its top subfolder")
        XCTAssertTrue(steps.allSatisfy { $0.scope == root })
        XCTAssertTrue(ReadingListImport.steps(folder: root, files: [URL(fileURLWithPath: "/Elsewhere/a.epub")]).isEmpty)
    }

    func testSeveralPickedItemsAreOrderedByName() {
        let folder = URL(fileURLWithPath: "/Picked/3 Pair")
        let empty = URL(fileURLWithPath: "/Picked/Empty")
        let picked = [
            URL(fileURLWithPath: "/Picked/12 Last.epub"),
            folder,
            URL(fileURLWithPath: "/Picked/1 First.epub"),
            empty,
        ]
        let steps = ReadingListImport.steps(picked: picked) { url in
            switch url {
            case folder: return [folder.appendingPathComponent("x.epub"), folder.appendingPathComponent("y.epub")]
            case empty: return []
            default: return nil
            }
        }
        XCTAssertEqual(steps.map(\.name), ["", "3 Pair", ""])
        XCTAssertEqual(steps.map { $0.files.map(\.lastPathComponent) }, [["1 First.epub"], ["x.epub", "y.epub"], ["12 Last.epub"]])
        XCTAssertEqual(steps[1].scope, folder)
        XCTAssertNil(steps[0].scope, "A picked file grants its own access")

        // One picked folder: its contents, not one set for the whole folder.
        let one = ReadingListImport.steps(picked: [folder]) { _ in [folder.appendingPathComponent("x.epub"), folder.appendingPathComponent("y.epub")] }
        XCTAssertEqual(one.count, 2)
    }

    func testAReadingPlanFolderIsOrderedByItsFileNumbers() {
        // A ten-year plan: numbered files, read one after another in number order.
        let files = ["100 Ulysses.epub", "002 Plato's Apology.epub", "010 The Odyssey.epub", "003 Plato's Republic.epub", "9 Beowulf.pdf"]
            .map(file)
        let steps = ReadingListImport.steps(folder: root, files: files)
        XCTAssertEqual(steps.map { $0.files[0].lastPathComponent },
                       ["002 Plato's Apology.epub", "003 Plato's Republic.epub", "9 Beowulf.pdf", "010 The Odyssey.epub", "100 Ulysses.epub"])
        XCTAssertTrue(steps.allSatisfy { $0.files.count == 1 }, "One book per set: read in order, not mixed")
        XCTAssertEqual(ReadingListImport.named(steps, "Ten-Year Plan").map(\.name).prefix(3), ["Ten-Year Plan 1", "Ten-Year Plan 2", "Ten-Year Plan 3"])
        XCTAssertEqual(ReadingListImport.named(Array(steps.prefix(1)), " Plan ").map(\.name), ["Plan"], "One set: just the name")
        XCTAssertEqual(ReadingListImport.named(steps, "  ").map(\.name), steps.map(\.name), "No name: the folder's own names")
    }

    func testTheOrderNumberIsNotPartOfAFileNameTitle() {
        XCTAssertEqual(ReadingListImport.withoutOrderNumber("002 Plato's Apology.epub"), "Plato's Apology.epub")
        XCTAssertEqual(ReadingListImport.withoutOrderNumber("1. Dune.txt"), "Dune.txt")
        XCTAssertEqual(ReadingListImport.withoutOrderNumber("001 - Emma - Jane Austen.md"), "Emma - Jane Austen.md")
        XCTAssertEqual(ReadingListImport.withoutOrderNumber("07_Walden.txt"), "Walden.txt")
        XCTAssertEqual(ReadingListImport.withoutOrderNumber("003 2001 A Space Odyssey.txt"), "2001 A Space Odyssey.txt", "Only the first number goes")
        XCTAssertEqual(ReadingListImport.withoutOrderNumber("1984.txt"), "1984.txt", "A title that is a number stays")
        XCTAssertEqual(ReadingListImport.withoutOrderNumber("12.txt"), "12.txt")
        XCTAssertEqual(ReadingListImport.withoutOrderNumber("Emma.epub"), "Emma.epub")
    }

    // MARK: Text

    func testParseReadsSetsLinesAndMarks() {
        let text = """
        1. Dune by Frank Herbert
        2) The Hobbit | The Silmarillion

        # Summer
        - Emma
        * Persuasion

        • Walden — Henry David Thoreau
        #
        ###
        ---
        """
        let sets = ReadingListText.parse(text)
        XCTAssertEqual(sets.map(\.name), ["", "", "Summer", ""])
        XCTAssertEqual(sets.map { $0.entries.map(\.title) }, [["Dune"], ["The Hobbit", "The Silmarillion"], ["Emma", "Persuasion"], ["Walden"]])
        XCTAssertEqual(sets[0].entries[0].author, "Frank Herbert")
        XCTAssertEqual(sets[3].entries[0].author, "Henry David Thoreau")
        XCTAssertNil(sets[2].entries[0].author)
    }

    func testEntryKeepsHyphenatedTitles() {
        XCTAssertEqual(ReadingListText.entry("Spider-Man")?.title, "Spider-Man")
        XCTAssertNil(ReadingListText.entry("Spider-Man")?.author)
        XCTAssertEqual(ReadingListText.entry("\u{201C}Emma\u{201D} - Jane Austen")?.title, "Emma")
        XCTAssertNil(ReadingListText.entry("1. "))
    }

    func testMatchFindsLibraryBooks() {
        let hobbit = UUID(), dune = UUID(), austen = UUID(), other = UUID(), stand = UUID(), pride = UUID(), potter = UUID(), etre = UUID()
        let books = [
            ReadingListText.LibraryBook(id: hobbit, title: "The Hobbit", author: "J. R. R. Tolkien"),
            .init(id: dune, title: "Dune: Deluxe Edition", author: "Frank Herbert"),
            .init(id: other, title: "Emma", author: "Someone Else"),
            .init(id: austen, title: "Emma", author: "Jane Austen"),
            .init(id: stand, title: "Stand by Me", author: "Stephen King"),
            .init(id: pride, title: "Pride and Prejudice", author: "Jane Austen"),
            .init(id: potter, title: "Harry Potter and the Philosopher\u{2019}s Stone", author: "J. K. Rowling"),
            .init(id: etre, title: "L\u{2019}\u{00C9}tranger", author: "Albert Camus"),
        ]
        func id(_ line: String) -> UUID? { ReadingListText.entry(line).flatMap { ReadingListText.match($0, in: books) } }
        XCTAssertEqual(id("hobbit"), hobbit, "Case and a leading article do not matter")
        XCTAssertEqual(id("Dune"), dune, "A subtitle does not matter")
        XCTAssertEqual(id("Emma by Austen"), austen, "The author tells same titles apart")
        XCTAssertEqual(id("Emma — Someone Else"), other)
        XCTAssertEqual(id("Stand by Me"), stand, "\u{201C}by\u{201D} inside a title: the whole line is tried")
        XCTAssertEqual(id("Pride Prejudice"), pride, "Most words shared")
        XCTAssertEqual(id("Harry Potter and the Philosophers Stone"), potter, "Apostrophes do not matter")
        XCTAssertEqual(id("L'Etranger"), etre, "Accents do not matter")
        XCTAssertNil(id("Moby Dick"))
        XCTAssertNil(id("The"), "Too little to go on")
    }

    func testResolveUsesABookOnce() {
        let emma = UUID()
        let books = [ReadingListText.LibraryBook(id: emma, title: "Emma", author: "Jane Austen")]
        let resolved = ReadingListText.resolve(ReadingListText.parse("Emma\nMoby Dick\nemma"), in: books)
        XCTAssertEqual(resolved.map { $0.entries.map(\.resolution) }, [[.found(emma)], [.notFound], [.repeated(emma)]])
        XCTAssertEqual(resolved.flatMap(\.bookIDs), [emma])
    }

    // MARK: Store

    func testAddSetsAppendsOrReplaces() throws {
        let suite = "ReadingListImportTests-\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let store = ReadingListStore(defaults: defaults)
        let a = UUID(), b = UUID(), c = UUID()
        store.addSet(name: "Old", bookIDs: [a, b])
        store.addSets([ReadingSet(name: " New ", bookIDs: [b, c])], replacing: false)
        XCTAssertEqual(store.sets.map(\.name), ["Old", "New"])
        XCTAssertEqual(store.sets.map(\.bookIDs), [[a], [b, c]], "A book moves to its new set")
        store.addSets([ReadingSet(bookIDs: [c])], replacing: true)
        XCTAssertEqual(store.sets.map(\.bookIDs), [[c]])

        // Append: into its set while it exists, else a new set with the name.
        let set = store.append(a, toSet: nil, name: "Pair")
        XCTAssertEqual(store.append(b, toSet: set, name: "Pair"), set)
        XCTAssertEqual(store.sets.last?.bookIDs, [a, b])
        XCTAssertEqual(store.sets.last?.name, "Pair")
        store.delete(try XCTUnwrap(set))
        let again = store.append(c, toSet: set, name: "Pair")
        XCTAssertNotEqual(again, set)
        XCTAssertEqual(store.sets.map(\.bookIDs), [[c]], "The book moved from its old set into the new one")
    }

    // MARK: End to end

    func testImportBooksInOrderFillsTheReadingList() async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("ReadingListImport-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: folder) }
        func write(_ path: String, seed: Int) throws {
            let url = folder.appendingPathComponent(path)
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            let text = (0..<30).map { "Paragraph \($0) of book \(seed) tells how the river ran past the mill and on to the sea." }
                .joined(separator: "\n\n")
            try text.write(to: url, atomically: true, encoding: .utf8)
        }
        try write("10 Gamma.txt", seed: 3)
        try write("2 Beta.txt", seed: 2)
        try write("1 Pair/b Second.txt", seed: 5)
        try write("1 Pair/a First.txt", seed: 4)
        try write("notes.jpg", seed: 9)

        let suite = "ReadingListImportTests-\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let container = try Fixtures.makeContainer()
        let app = AppModel(container: container, readingList: ReadingListStore(defaults: defaults))
        await app.derivedBackfill?.value

        app.importReadingList([folder])
        XCTAssertEqual(app.readingListImport?.total, 4, "Only book files count")
        let deadline = Date().addingTimeInterval(30)
        while app.readingListImport != nil && Date() < deadline {
            try await Task.sleep(nanoseconds: 50_000_000)
        }
        XCTAssertNil(app.readingListImport, "The import finished")
        XCTAssertNil(app.readingListImportNote)
        let titles = app.readingList.sets.map { set in set.bookIDs.compactMap { app.store.book(id: $0)?.title } }
        XCTAssertEqual(app.readingList.sets.map(\.name), ["1 Pair", "", ""])
        XCTAssertEqual(titles, [["a First", "b Second"], ["Beta"], ["Gamma"]], "File-name titles leave out the order number")

        // The same folder again: the books are already there, so the same books form new sets
        // (each book moves to its new set) and nothing is imported twice.
        let bookCount = app.store.allBooks().count
        app.importReadingList([folder])
        while app.readingListImport != nil && Date() < deadline.addingTimeInterval(30) {
            try await Task.sleep(nanoseconds: 50_000_000)
        }
        XCTAssertEqual(app.store.allBooks().count, bookCount, "No duplicates")
        XCTAssertEqual(app.readingList.sets.map { $0.bookIDs.compactMap { app.store.book(id: $0)?.title } }, titles)
    }
}
