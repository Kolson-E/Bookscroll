#if DEBUG
import Foundation
import SwiftData
import SwiftUI

/// Launch arguments for the UI tests. Compiled into debug builds only.
@MainActor
enum UITestSupport {
    /// Use an empty in-memory library and default settings.
    static let inMemoryArgument = "-UITestInMemoryStore"
    /// Also add two generated sample books.
    static let sampleBooksArgument = "-UITestSampleBooks"
    /// With the sample books: a reading plan of both, the second book first.
    static let samplePlanArgument = "-UITestSamplePlan"
    /// Also put a picture after the first paragraph of each sample book.
    static let sampleImagesArgument = "-UITestSampleImages"
    /// A large library: `largeLibraryCount` generated books with covers, some with pictures,
    /// and one long book (`largeLibraryLongTitle`), for the stall test.
    static let largeLibraryArgument = "-UITestLargeLibrary"
    static let largeLibraryCount = 200
    static let largeLibraryLongTitle = "The Long Road"
    /// With the large library: a reading list with every book in it, in sets of 40.
    static let largeReadingListArgument = "-UITestLargeReadingList"
    /// The feed takes the text of old posts out of memory after 90 posts, not 500: for the test
    /// of long sessions.
    static let shortFeedArgument = "-UITestShortFeed"
    /// One book of 400 paragraphs, every third one long enough for "Show more", with the
    /// reader in the middle of it: for the scroll-up test.
    static let tallPostsArgument = "-UITestTallPosts"
    static let tallPostsTitle = "The Tall Tale"
    /// Start with a library file that cannot be opened (not with the in-memory library).
    static let damagedStoreArgument = "-UITestDamagedStore"
    /// With the sample books: ask whether the second book replaces the first.
    static let replacementPromptArgument = "-UITestReplacementPrompt"
    // Settings can be given as launch arguments, for example `-appTheme light`: UserDefaults
    // reads them before the stored values.

    static func askAboutReplacementIfRequested(_ app: AppModel) {
        guard ProcessInfo.processInfo.arguments.contains(replacementPromptArgument) else { return }
        let books = app.store.allBooks()
        guard let old = books.first(where: { $0.title == sampleTitles[0] }),
              let new = books.first(where: { $0.title == sampleTitles[1] }) else { return }
        app.replacementPrompts.append(ReplacementPrompt(oldID: old.id, newID: new.id, bookTitle: old.title, fileName: "Harbour Notes.epub"))
    }

    /// A file that is not a library, in a temporary folder.
    static func damagedStoreIfRequested() -> URL? {
        guard ProcessInfo.processInfo.arguments.contains(damagedStoreArgument) else { return nil }
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("UITestDamaged.store")
        do {
            try Data(repeating: 0x42, count: 16_384).write(to: url)
        } catch {
            fatalError("The UI test damaged library could not be written: \(error)")
        }
        return url
    }

    static func makeContainerIfRequested() -> ModelContainer? {
        let arguments = ProcessInfo.processInfo.arguments
        guard arguments.contains(inMemoryArgument) else { return nil }
        for key in ["postStyle", "feedMode", "singleBookID", "feedShelfID", FeedModeChoice.chosenBooksKey, ReadingListStore.key, ReadingPlanStore.key, ReadingPlanStore.importsKey, FeedModeChoice.planIDKey, "savedFilter", "savedBookmarkColor", "shareCardStyle", "shareCardTheme", "librarySort", "libraryStatus", "libraryFormat", FeedViewModel.mixTopBookKey, FocusFeed.key] + AppSettings.Key.all + FolderSync.Key.all + BookFinder.Key.all {
            UserDefaults.standard.removeObject(forKey: key)
        }
        if arguments.contains(shortFeedArgument) {
            FeedViewModel.keptAbove = 60
            FeedViewModel.asideLimit = 90
        }
        // Book pictures go to an empty temporary folder.
        let images = FileManager.default.temporaryDirectory.appendingPathComponent("UITestBookImages", isDirectory: true)
        try? FileManager.default.removeItem(at: images)
        BookImageStore.directory = images
        BookImageCache.shared.root = images
        // Book text too.
        let text = FileManager.default.temporaryDirectory.appendingPathComponent("UITestBookText", isDirectory: true)
        try? FileManager.default.removeItem(at: text)
        BookTextStore.directory = text
        let container: ModelContainer
        do {
            if arguments.contains(largeLibraryArgument) {
                // On disk, as on a phone: an in-memory store does not wait on the database
                // the way a real library does.
                let folder = FileManager.default.temporaryDirectory.appendingPathComponent("UITestLibrary", isDirectory: true)
                try? FileManager.default.removeItem(at: folder)
                try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
                container = try LibraryContainer.make(url: folder.appendingPathComponent("Library.store"))
            } else {
                container = try LibraryContainer.make(inMemory: true)
            }
        } catch {
            fatalError("The UI test library could not be created: \(error)")
        }
        if arguments.contains(largeLibraryArgument) {
            // Covers go to an empty temporary folder too.
            let covers = FileManager.default.temporaryDirectory.appendingPathComponent("UITestCovers", isDirectory: true)
            try? FileManager.default.removeItem(at: covers)
            try? FileManager.default.createDirectory(at: covers, withIntermediateDirectories: true)
            CoverCache.shared.folder = covers
            do {
                try addLargeLibrary(to: container.mainContext, covers: covers)
            } catch {
                fatalError("The UI test large library could not be added: \(error)")
            }
        }
        if arguments.contains(tallPostsArgument) {
            do {
                try addTallPosts(to: container.mainContext)
            } catch {
                fatalError("The UI test book of tall posts could not be added: \(error)")
            }
        }
        if arguments.contains(sampleBooksArgument) {
            do {
                try addSampleBooks(to: container.mainContext)
            } catch {
                fatalError("The UI test sample books could not be added: \(error)")
            }
        }
        return container
    }

    static let sampleTitles = ["The Stone Bridge", "Harbour Notes"]

    private static let sentences = [
        "The river ran fast under the old stone bridge.",
        "Nobody in the town could remember when it was built, or by whom.",
        "Children threw sticks from one side and raced across to watch them appear on the other.",
        "Their parents warned them about the current, but the warnings never stuck.",
        "In spring the water rose and the arches sang with a low and steady voice.",
        "By autumn it was quiet again, and the swallows left for warmer places.",
        "He did not answer at first.",
        "Then he nodded, slowly, as if the sound had reached him from very far away.",
    ]

    private static func addSampleBooks(to context: ModelContext) throws {
        let books: [(title: String, author: String, paragraphs: Int, chapterEvery: Int)] = [
            (sampleTitles[0], "Ada Lane", 60, 12),
            (sampleTitles[1], "Ben Ito", 40, 10),
        ]
        var ids: [UUID] = []
        for (n, sample) in books.enumerated() {
            var paragraphs: [ParsedParagraph] = []
            for i in 0..<sample.paragraphs {
                // The second paragraph of the first book is long, so "Show more" appears.
                let count = (n == 0 && i == 1) ? 18 : 1 + (i * 7 + n) % 5
                let text = (0..<count).map { sentences[(i + $0 * 3 + n) % sentences.count] }.joined(separator: " ")
                paragraphs.append(ParsedParagraph(text: text, chapter: "Chapter \(i / sample.chapterEvery + 1)"))
            }
            let parsed = ParsedBook(
                title: sample.title,
                author: sample.author,
                format: .epub,
                paragraphs: paragraphs,
                passagesOnly: false,
                note: nil
            )
            let segmented = Segmenter.segment(parsed.paragraphs)
            let id = try BookWriter.write(parsed: parsed, segmented: segmented, into: context)
            ids.append(id)
            if ProcessInfo.processInfo.arguments.contains(sampleImagesArgument), let first = segmented.paragraphs.first {
                addSamplePicture(bookID: id, offset: first.charStart + first.text.utf16.count, hue: n == 0 ? 0.58 : 0.08)
            }
        }
        if ProcessInfo.processInfo.arguments.contains(samplePlanArgument) {
            let plan = ReadingPlan(name: "Ten-Year Plan", bookIDs: ids.reversed())
            UserDefaults.standard.set(try JSONEncoder().encode([plan]), forKey: ReadingPlanStore.key)
        }
    }

    private static func addTallPosts(to context: ModelContext) throws {
        let paragraphs = (0..<400).map { i -> ParsedParagraph in
            let count = i % 3 == 1 ? 16 + i % 7 : 1 + i % 5
            let text = (0..<count).map { sentences[(i + $0 * 3) % sentences.count] }.joined(separator: " ")
            return ParsedParagraph(text: "\(i + 1). " + text, chapter: "Chapter \(i / 100 + 1)")
        }
        let parsed = ParsedBook(title: tallPostsTitle, author: "Cy Moor", format: .epub, paragraphs: paragraphs, passagesOnly: false, note: nil)
        let segmented = Segmenter.segment(parsed.paragraphs)
        let id = try BookWriter.write(parsed: parsed, segmented: segmented, into: context)
        let descriptor = FetchDescriptor<Book>(predicate: #Predicate { $0.id == id })
        try context.fetch(descriptor).first?.positionOffset = segmented.paragraphs[200].charStart
        try context.save()
    }

    private static func addLargeLibrary(to context: ModelContext, covers: URL) throws {
        var ids: [UUID] = []
        defer {
            if ProcessInfo.processInfo.arguments.contains(largeReadingListArgument) {
                let sets = stride(from: 0, to: ids.count, by: 40).map { ReadingSet(bookIDs: Array(ids[$0..<min($0 + 40, ids.count)])) }
                UserDefaults.standard.set(try? JSONEncoder().encode(sets), forKey: ReadingListStore.key)
            }
        }
        for n in 0...largeLibraryCount {
            let isLong = n == largeLibraryCount
            let count = isLong ? 1500 : 30 + n % 40
            var paragraphs: [ParsedParagraph] = []
            for i in 0..<count {
                let length = 1 + (i * 5 + n) % 6
                let text = (0..<length).map { sentences[(i + $0 * 3 + n) % sentences.count] }.joined(separator: " ")
                paragraphs.append(ParsedParagraph(text: text, chapter: "Chapter \(i / 15 + 1)"))
            }
            let parsed = ParsedBook(
                title: isLong ? largeLibraryLongTitle : String(format: "Shelf Book %03d", n),
                author: "Author \(n % 37)",
                format: .epub,
                paragraphs: paragraphs,
                passagesOnly: false,
                note: nil
            )
            let segmented = Segmenter.segment(parsed.paragraphs)
            let id = try BookWriter.write(parsed: parsed, segmented: segmented, into: context)
            ids.append(id)
            if let cover = coverJPEG(hue: CGFloat(n % 24) / 24) {
                _ = CoverStore.save(cover, bookID: id, in: covers)
            }
            if n % 10 == 0, let first = segmented.paragraphs.first {
                addSamplePicture(bookID: id, offset: first.charStart + first.text.utf16.count, hue: CGFloat(n % 12) / 12)
            }
        }
    }

    /// A 600 × 900 cover: a colour and a band.
    private static func coverJPEG(hue: CGFloat) -> Data? {
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        let size = CGSize(width: 600, height: 900)
        return UIGraphicsImageRenderer(size: size, format: format).jpegData(withCompressionQuality: 0.8) { context in
            UIColor(hue: hue, saturation: 0.6, brightness: 0.8, alpha: 1).setFill()
            context.fill(CGRect(origin: .zero, size: size))
            UIColor(white: 1, alpha: 0.85).setFill()
            context.fill(CGRect(x: 60, y: 300, width: 480, height: 160))
        }
    }

    /// A 1200 × 800 picture: a coloured sky, a sun and hills.
    private static func addSamplePicture(bookID: UUID, offset: Int, hue: CGFloat) {
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        let size = CGSize(width: 1200, height: 800)
        let data = UIGraphicsImageRenderer(size: size, format: format).jpegData(withCompressionQuality: 0.85) { context in
            UIColor(hue: hue, saturation: 0.5, brightness: 0.95, alpha: 1).setFill()
            context.fill(CGRect(origin: .zero, size: size))
            UIColor(hue: 0.13, saturation: 0.8, brightness: 1, alpha: 1).setFill()
            context.cgContext.fillEllipse(in: CGRect(x: 820, y: 120, width: 220, height: 220))
            UIColor(hue: 0.33, saturation: 0.6, brightness: 0.55, alpha: 1).setFill()
            context.cgContext.fillEllipse(in: CGRect(x: -200, y: 520, width: 900, height: 600))
            context.cgContext.fillEllipse(in: CGRect(x: 500, y: 560, width: 1000, height: 600))
        }
        let staging = BookImageStore.makeStagingFolder()
        defer { try? FileManager.default.removeItem(at: staging) }
        guard let file = BookImageStore.prepare(data, name: "0", in: staging) else { return }
        let image = ParsedImage(file: file.file, width: file.width, height: file.height, alt: "Hills under a yellow sun")
        BookImageStore.save([image], anchors: [ImageAnchor(offset: offset, image: 0)], bookID: bookID, in: BookImageStore.directory)
    }
}
#endif
