import Foundation
import SwiftData

/// Stores a book's text once (`BookTextStore`) instead of in every post row, and converts the
/// books imported before that.
///
/// Integrity first: the text is written, read back from the files, and every post's text is
/// rebuilt from it and compared byte for byte with the text the post had. Only when all of them
/// match are the rows' copies cleared, in saves of `saveBatch` rows (a run cut short goes on
/// at the next launch, after the rows still holding text are checked again). A book where any post differs keeps its
/// rows' text as before, and is not tried again.
enum TextStorage {
    /// Books whose posts could not be rebuilt exactly; they keep their text in the rows.
    static let keptBooksKey = "textStorageKeptBooks"
    /// Set when every book was converted (or kept); later launches skip the check.
    static let migratedKey = "textStorageMigrated"

    typealias Post = (style: PostStyle, start: Int, end: Int, text: String)

    /// Writes the text and checks every post against it. False (and nothing left behind) when
    /// any post's text would differ: then the rows must keep their text.
    static func storeOnce(text: String, paragraphStarts: [Int], posts: [Post], bookID: UUID, root: URL = BookTextStore.directory) -> Bool {
        do {
            try BookTextStore.write(text: text, paragraphStarts: paragraphStarts, bookID: bookID, in: root)
        } catch {
            BookTextStore.remove(bookID: bookID, in: root)
            return false
        }
        guard let reader = BookTextStore.Reader(bookID: bookID, root: root),
              reader.manifest.total == (text as NSString).length,
              reader.matches(posts) else {
            BookTextStore.remove(bookID: bookID, in: root)
            return false
        }
        return true
    }

    /// At import: the segmenter's text and posts.
    static func storeOnce(text: String, paragraphs: [SegmentDraft], posts: [SegmentDraft], bookID: UUID, root: URL = BookTextStore.directory) -> Bool {
        storeOnce(
            text: text,
            paragraphStarts: paragraphs.map(\.charStart),
            posts: posts.map { ($0.style, $0.charStart, $0.charEnd, $0.text) },
            bookID: bookID,
            root: root
        )
    }

    // MARK: Converting older books

    struct MigrationResult: Equatable {
        /// Books whose text is now stored once.
        var converted = 0
        /// Books that keep their rows' text (a post could not be rebuilt exactly).
        var kept = 0
        /// Books that could not be saved this time; tried again at the next launch.
        var failed = 0
    }

    enum BookOutcome: Equatable {
        case notNeeded, converted, kept, failed
    }

    /// Converts every book whose rows still hold their text, one at a time. Safe to stop at any
    /// point: a book is converted by one save, after its text is written and checked.
    @discardableResult
    static func migrate(container: ModelContainer, root: URL = BookTextStore.directory, defaults: UserDefaults = .standard) -> MigrationResult {
        var result = MigrationResult()
        guard !defaults.bool(forKey: migratedKey) else { return result }
        let keptBefore = Set(defaults.stringArray(forKey: keptBooksKey) ?? [])
        let books: [(id: UUID, ordinal: Int, total: Int)]
        do {
            let descriptor = FetchDescriptor<Book>(predicate: #Predicate { $0.deletionPending == false })
            books = try ModelContext(container).fetch(descriptor).map { ($0.id, $0.ordinal, $0.totalCharacters) }
        } catch {
            return result
        }
        var kept = keptBefore
        for book in books where !keptBefore.contains(book.id.uuidString) {
            switch migrateBook(id: book.id, ordinal: book.ordinal, total: book.total, container: container, root: root) {
            case .notNeeded: break
            case .converted: result.converted += 1
            case .kept:
                result.kept += 1
                kept.insert(book.id.uuidString)
            case .failed: result.failed += 1
            }
        }
        if kept != keptBefore { defaults.set(kept.sorted(), forKey: keptBooksKey) }
        if result.failed == 0 { defaults.set(true, forKey: migratedKey) }
        return result
    }

    /// Rows cleared per save. Small saves keep each write short, so the feed's own saves (the
    /// reading place) never wait long behind the conversion.
    static let saveBatch = 500

    static func migrateBook(id: UUID, ordinal: Int, total: Int, container: ModelContainer, root: URL = BookTextStore.directory) -> BookOutcome {
        let context = ModelContext(container)
        context.autosaveEnabled = false
        func rows(_ style: PostStyle) throws -> [Segment] {
            let lower = SegmentKey.lowerBound(ordinal: ordinal, style: style)
            let upper = SegmentKey.upperBound(ordinal: ordinal, style: style)
            return try context.fetch(FetchDescriptor<Segment>(
                predicate: #Predicate { $0.indexKey >= lower && $0.indexKey < upper },
                sortBy: [SortDescriptor(\.indexKey)]
            ))
        }
        // A book is converted when none of its rows keeps text.
        let lower = SegmentKey.lowerBound(ordinal: ordinal, style: .paragraph)
        let upper = SegmentKey.lowerBound(ordinal: ordinal + 1, style: .paragraph)
        var probe = FetchDescriptor<Segment>(predicate: #Predicate { $0.indexKey >= lower && $0.indexKey < upper && $0.text != "" })
        probe.fetchLimit = 1
        guard let withText = try? context.fetch(probe), !withText.isEmpty else { return .notNeeded }

        let paragraphs: [Segment]
        let passages: [Segment]
        do {
            paragraphs = try rows(.paragraph)
            passages = try rows(.passage)
        } catch {
            return .failed
        }
        let all = paragraphs + passages
        let posts: [Post] = all.filter { !$0.text.isEmpty }.map { ($0.style, $0.charStart, $0.charEnd, $0.text) }
        var wroteText = false
        if posts.count < all.count {
            // An earlier run stopped part way: the text is stored and some rows are cleared.
            // The rest are cleared only when they match the stored text byte for byte.
            guard let reader = BookTextStore.Reader(bookID: id, root: root),
                  reader.manifest.total == total,
                  reader.matches(posts) else { return .kept }
        } else {
            // The paragraphs joined by the blank line are the book's text, which every offset uses.
            let text = paragraphs.map(\.text).joined(separator: Segmenter.separator)
            guard (text as NSString).length == total else { return .kept }
            guard storeOnce(text: text, paragraphStarts: paragraphs.map(\.charStart), posts: posts, bookID: id, root: root) else {
                return .kept
            }
            wroteText = true
        }
        var saved = false
        let pending = all.filter { !$0.text.isEmpty }
        for start in stride(from: 0, to: pending.count, by: saveBatch) {
            for segment in pending[start ..< min(start + saveBatch, pending.count)] { segment.text = "" }
            do {
                try context.save()
                saved = true
            } catch {
                context.rollback()
                // Rows already cleared read the stored text, so it stays once any save went in.
                if wroteText && !saved { BookTextStore.remove(bookID: id, in: root) }
                return .failed
            }
        }
        return .converted
    }

    // MARK: Clean-up

    /// Removes text folders of books that are no longer in the library, and folders left by
    /// an interrupted write. Only folders older than `minimumAge`: a book being imported right
    /// now has its folder before its rows.
    ///
    /// A folder without a book is rare: the app stopped between two steps. When more old
    /// folders have no book than the library has books, the library is incomplete (it opened
    /// empty, or was started again), and those folders hold the only copy of the text. They
    /// all stay then.
    static func removeOrphans(container: ModelContainer, root: URL = BookTextStore.directory, minimumAge: TimeInterval = 24 * 60 * 60, now: Date = .now) {
        let manager = FileManager.default
        let keys: [URLResourceKey] = [.contentModificationDateKey]
        guard let items = try? manager.contentsOfDirectory(at: root, includingPropertiesForKeys: keys, options: []) else { return }
        guard let ids = try? ModelContext(container).fetch(FetchDescriptor<Book>()).map(\.id.uuidString) else { return }
        let known = Set(ids)
        let old = items.filter { item in
            let modified = (try? item.resourceValues(forKeys: Set(keys)))?.contentModificationDate ?? .distantPast
            return now.timeIntervalSince(modified) > minimumAge
        }
        for item in old where item.lastPathComponent.hasPrefix(".staging-") {
            try? manager.removeItem(at: item)
        }
        let orphans = old.filter { UUID(uuidString: $0.lastPathComponent) != nil && !known.contains($0.lastPathComponent) }
        guard orphans.count <= known.count else { return }
        for item in orphans {
            try? manager.removeItem(at: item)
        }
    }
}
