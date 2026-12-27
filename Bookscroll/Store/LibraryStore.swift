import Foundation
import SwiftData

/// Where the feed engine gets its segments. The SwiftData store and the test fixtures conform.
protocol SegmentSource: AnyObject {
    /// Up to `limit` segments of a book and style, starting at `index`, in order.
    func segments(book: FeedBook, style: PostStyle, from index: Int, limit: Int) -> [SegmentRecord]
    /// Index of the segment whose range contains `offset`.
    func indexContaining(offset: Int, book: FeedBook, style: PostStyle) -> Int?
    /// Single segments of any books, by `SegmentPlace.key`. One that is gone is left out.
    func segments(at places: [SegmentPlace]) -> [Int64: SegmentRecord]
}

/// Where one segment is in the library.
struct SegmentPlace: Sendable {
    let book: FeedBook
    let style: PostStyle
    let index: Int

    /// The segment's indexed key (`Segment.indexKey`).
    var key: Int64 { SegmentKey.make(ordinal: book.ordinal, style: style, value: index) }
}

extension SegmentSource {
    func segments(at places: [SegmentPlace]) -> [Int64: SegmentRecord] {
        var result: [Int64: SegmentRecord] = [:]
        for place in places where result[place.key] == nil {
            result[place.key] = segments(book: place.book, style: place.style, from: place.index, limit: 1).first { $0.index == place.index }
        }
        return result
    }
}

/// All SwiftData access for the UI. Every query is bounded by a fetch limit and uses the
/// indexed segment keys, so no query loads all segments of a book.
final class LibraryStore: SegmentSource {
    let context: ModelContext
    /// Every save goes through it, so a failed one is reported.
    private let saver: LibrarySaver
    private var bookCache: [UUID: Book] = [:]

    init(context: ModelContext, saver: LibrarySaver = LibrarySaver()) {
        self.context = context
        self.saver = saver
    }

    // MARK: Books

    /// The last `allBooks()` answer. Views ask for the books many times while they draw; the
    /// list is read again only after a book was added, deleted or hidden for deletion
    /// (`invalidateBooks`). The books themselves are live objects, so a change of place,
    /// title or state shows without a new read.
    private var cachedBooks: [Book]?

    /// Books hidden for deletion in this run. A test once got such a book back from a fetch
    /// while its rows were deleted in the background, so the lists do not rely on
    /// `deletionPending` alone.
    private var deletedIDs = Set<UUID>()

    /// Books in the library, newest first. Books being deleted are left out.
    func allBooks() -> [Book] {
        if let cachedBooks, cachedBooks.allSatisfy({ $0.modelContext != nil && !$0.deletionPending }) {
            return cachedBooks
        }
        let descriptor = FetchDescriptor<Book>(
            predicate: #Predicate { $0.deletionPending == false },
            sortBy: [SortDescriptor(\.addedAt, order: .reverse)]
        )
        let books = ((try? context.fetch(descriptor)) ?? []).filter { !deletedIDs.contains($0.id) }
        for book in books { bookCache[book.id] = book }
        cachedBooks = books
        return books
    }

    /// Reads the book list again at the next `allBooks()` (a book was added or removed through
    /// another context).
    func invalidateBooks() {
        cachedBooks = nil
    }

    /// What the storage report needs about each book.
    func storageFacts() -> [StorageReport.BookFacts] {
        allBooks().map {
            StorageReport.BookFacts(id: $0.id, title: $0.title, author: $0.author, format: $0.format, characters: $0.totalCharacters)
        }
    }

    func feedBooks() -> [FeedBook] {
        allBooks().map(FeedBook.init)
    }

    func book(id: UUID) -> Book? {
        if let cached = bookCache[id], cached.modelContext != nil { return cached }
        var descriptor = FetchDescriptor<Book>(predicate: #Predicate { $0.id == id })
        descriptor.fetchLimit = 1
        let book = try? context.fetch(descriptor).first
        bookCache[id] = book
        return book
    }

    func feedBook(id: UUID) -> FeedBook? {
        book(id: id).map(FeedBook.init)
    }

    /// Changes a book's feed settings (hide, snooze, weight) and saves at once.
    func updateBook(id: UUID, _ change: (Book) -> Void) {
        guard let book = book(id: id) else { return }
        change(book)
        save()
    }

    /// Writes values computed by `DerivedDataBackfill`. Returns true when a book changed.
    @discardableResult
    func applyDerived(_ results: [DerivedDataBackfill.Result]) -> Bool {
        var changed = false
        for result in results {
            guard let book = book(id: result.bookID) else { continue }
            book.autoWordLimit = result.wordLimit
            book.chapterTable = result.chapterTable
            book.language = result.language
            book.derivedVersion = DerivedData.currentVersion
            changed = true
        }
        if changed { save() }
        return changed
    }

    /// The book's chapters in order (empty when it has no chapter labels).
    func chapters(bookID: UUID) -> [ChapterEntry] {
        DerivedData.decode(book(id: bookID)?.chapterTable)
    }

    func setPosition(bookID: UUID, offset: Int) {
        guard let book = book(id: bookID) else { return }
        let clamped = min(max(0, offset), max(0, book.totalCharacters - 1))
        if book.positionOffset != clamped {
            book.positionOffset = clamped
            book.lastReadAt = .now
        }
    }

    /// Deletes a book with all its segments and marks, on this context.
    func deleteBook(id: UUID) throws {
        save()
        try BookDeleter.delete(bookID: id, in: context)
        bookCache[id] = nil
        cachedBooks = nil
    }

    /// Hides a book at once. `BookDeleter` then removes its rows.
    func markForDeletion(id: UUID) {
        markForDeletion(ids: [id])
    }

    /// Hides the books with one save.
    func markForDeletion(ids: [UUID]) {
        let books = ids.compactMap { book(id: $0) }
        guard !books.isEmpty else { return }
        for book in books { book.deletionPending = true }
        deletedIDs.formUnion(ids)
        cachedBooks = nil
        save()
    }

    /// Drops the cached object for a book deleted through another context.
    func forgetBook(id: UUID) {
        bookCache[id] = nil
        cachedBooks = nil
    }

    private var lastSave = Date.distantPast

    func save() {
        lastSave = .now
        saver.save(context)
    }

    /// Saves at most every `interval` seconds. Used while scrolling, so a crash or a forced
    /// quit loses at most a few seconds of reading position.
    func saveIfDue(interval: TimeInterval = 5, now: Date = .now) {
        guard now.timeIntervalSince(lastSave) >= interval else { return }
        save()
        lastSave = now
    }

    // MARK: Segments

    func segments(book: FeedBook, style: PostStyle, from index: Int, limit: Int) -> [SegmentRecord] {
        SegmentQuery.segments(book: book, style: style, from: index, limit: limit, in: context)
    }

    func segments(at places: [SegmentPlace]) -> [Int64: SegmentRecord] {
        SegmentQuery.segments(at: places.map(\.key), in: context)
    }

    /// Segments before `index` (exclusive), oldest first.
    func segments(book: FeedBook, style: PostStyle, before index: Int, limit: Int) -> [SegmentRecord] {
        SegmentQuery.segments(book: book, style: style, before: index, limit: limit, in: context)
    }

    func indexContaining(offset: Int, book: FeedBook, style: PostStyle) -> Int? {
        SegmentQuery.indexContaining(offset: offset, book: book, style: style, in: context)
    }

    /// Segments whose ranges overlap `start..<end`, in order.
    func segmentsOverlapping(start: Int, end: Int, book: FeedBook, style: PostStyle, limit: Int = 64) -> [SegmentRecord] {
        SegmentQuery.segmentsOverlapping(start: start, end: end, book: book, style: style, limit: limit, in: context)
    }

    // MARK: Marks

    /// Every mark, newest first. Marks of books being deleted are left out.
    func allMarks() -> [MarkRecord] {
        let descriptor = FetchDescriptor<Mark>(sortBy: [SortDescriptor(\.createdAt, order: .reverse)])
        return ((try? context.fetch(descriptor)) ?? []).map(MarkRecord.init).filter { !deletedIDs.contains($0.bookID) }
    }

    /// Adds a mark. A like (removed kind) is stored as a bookmark. `replaced`: marks the new one
    /// takes the place of. They go in the same save, so the library never holds neither.
    @discardableResult
    func addMark(kind: MarkKind, bookID: UUID, charStart: Int, charEnd: Int, color: MarkColor = .noHighlight, replacing replaced: [UUID] = []) -> MarkRecord? {
        guard let book = book(id: bookID) else { return nil }
        remove(marks: replaced)
        let mark = Mark(bookID: bookID, kind: kind == .like ? .bookmark : kind, charStart: charStart, charEnd: charEnd, color: color)
        context.insert(mark)
        mark.book = book
        saver.save(context)
        return MarkRecord(mark)
    }

    func setMarkColor(ids: [UUID], color: MarkColor) {
        guard !ids.isEmpty else { return }
        let descriptor = FetchDescriptor<Mark>(predicate: #Predicate { ids.contains($0.id) })
        for mark in (try? context.fetch(descriptor)) ?? [] {
            mark.colorRaw = color.rawValue
        }
        saver.save(context)
    }

    /// Likes were removed. Each stored like becomes a bookmark (no highlight), or goes when a bookmark
    /// already overlaps it. Returns how many likes there were.
    @discardableResult
    func convertLikesToBookmarks() -> Int {
        let likeRaw = MarkKind.like.rawValue
        let bookmarkRaw = MarkKind.bookmark.rawValue
        let likes = (try? context.fetch(FetchDescriptor<Mark>(predicate: #Predicate { $0.kindRaw == likeRaw }))) ?? []
        guard !likes.isEmpty else { return 0 }
        var bookmarks = (try? context.fetch(FetchDescriptor<Mark>(predicate: #Predicate { $0.kindRaw == bookmarkRaw }))) ?? []
        for like in likes {
            let covered = bookmarks.contains {
                $0.bookID == like.bookID && $0.charStart < like.charEnd && like.charStart < $0.charEnd
            }
            if covered {
                context.delete(like)
            } else {
                like.kindRaw = bookmarkRaw
                like.colorRaw = MarkColor.noHighlight.rawValue
                bookmarks.append(like)
            }
        }
        saver.save(context)
        return likes.count
    }

    func deleteMarks(ids: [UUID]) {
        guard !ids.isEmpty else { return }
        remove(marks: ids)
        saver.save(context)
    }

    /// Deletes the marks without a save.
    private func remove(marks ids: [UUID]) {
        guard !ids.isEmpty else { return }
        let descriptor = FetchDescriptor<Mark>(predicate: #Predicate { ids.contains($0.id) })
        for mark in (try? context.fetch(descriptor)) ?? [] {
            context.delete(mark)
        }
    }
}

/// Deletes a book, its marks and its segments. The book is already hidden (`deletionPending`),
/// so a book with part of its segments is never shown. Segments go first, by key range in
/// the store; the book row goes last, and the cascade rule removes anything left. A deletion
/// that did not finish (the app stopped) runs again at the next launch.
enum BookDeleter {
    static let defaultChunkSize = 2000

    static func delete(bookID: UUID, in context: ModelContext, chunkSize: Int = defaultChunkSize) throws {
        var bookDescriptor = FetchDescriptor<Book>(predicate: #Predicate { $0.id == bookID })
        bookDescriptor.fetchLimit = 1
        if let ordinal = try context.fetch(bookDescriptor).first?.ordinal {
            // Fast path: remove the segments in the store by key range, without loading them.
            // If the store refuses, the cascade below removes them instead.
            let lower = SegmentKey.lowerBound(ordinal: ordinal, style: .paragraph)
            let upper = SegmentKey.lowerBound(ordinal: ordinal + 1, style: .paragraph)
            do {
                try context.delete(model: Segment.self, where: #Predicate { $0.indexKey >= lower && $0.indexKey < upper })
                try context.save()
            } catch {
                context.rollback()
            }
        }
        if let book = try context.fetch(bookDescriptor).first {
            context.delete(book)
            try context.save()
        }

        // Rows without a book link (not written by this version of the app) go in bounded chunks.
        for model in [0, 1] {
            while true {
                let chunk: [any PersistentModel]
                if model == 0 {
                    var descriptor = FetchDescriptor<Mark>(predicate: #Predicate { $0.bookID == bookID })
                    descriptor.fetchLimit = max(1, chunkSize)
                    chunk = try context.fetch(descriptor)
                } else {
                    var descriptor = FetchDescriptor<Segment>(predicate: #Predicate { $0.bookID == bookID })
                    descriptor.fetchLimit = max(1, chunkSize)
                    chunk = try context.fetch(descriptor)
                }
                if chunk.isEmpty { break }
                for item in chunk { context.delete(item) }
                try context.save()
            }
        }
    }

    /// Ids of books whose deletion was started but not finished.
    static func pendingBookIDs(in context: ModelContext) -> [UUID] {
        let descriptor = FetchDescriptor<Book>(predicate: #Predicate { $0.deletionPending == true })
        return ((try? context.fetch(descriptor)) ?? []).map(\.id)
    }
}

/// In-memory view of all marks, grouped by book, for fast overlap checks while scrolling.
struct MarkIndex: Equatable {
    private var byBook: [UUID: [MarkRecord]] = [:]

    init(_ marks: [MarkRecord] = []) {
        for mark in marks { byBook[mark.bookID, default: []].append(mark) }
    }

    var all: [MarkRecord] {
        byBook.values.flatMap { $0 }.sorted { $0.createdAt > $1.createdAt }
    }

    var count: Int { byBook.values.reduce(0) { $0 + $1.count } }

    /// A post is marked when its range overlaps any mark of that kind in the same book.
    func isMarked(_ kind: MarkKind, bookID: UUID, start: Int, end: Int) -> Bool {
        byBook[bookID]?.contains { $0.kind == kind && $0.overlaps(start: start, end: end) } ?? false
    }

    func overlapping(_ kind: MarkKind, bookID: UUID, start: Int, end: Int) -> [MarkRecord] {
        byBook[bookID]?.filter { $0.kind == kind && $0.overlaps(start: start, end: end) } ?? []
    }

    mutating func insert(_ mark: MarkRecord) {
        byBook[mark.bookID, default: []].append(mark)
    }

    mutating func setColor(_ color: MarkColor, ids: Set<UUID>) {
        for key in byBook.keys {
            guard var marks = byBook[key] else { continue }
            for position in marks.indices where ids.contains(marks[position].id) {
                marks[position].color = color
            }
            byBook[key] = marks
        }
    }

    mutating func remove(ids: Set<UUID>) {
        for key in byBook.keys {
            byBook[key]?.removeAll { ids.contains($0.id) }
        }
    }

    mutating func removeBook(_ bookID: UUID) {
        byBook[bookID] = nil
    }
}
