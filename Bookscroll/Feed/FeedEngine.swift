import Foundation

enum FeedMode: Equatable, Sendable {
    /// Interleave all books at random. Each book continues from its own position.
    case mix
    /// Go straight through one book.
    case single(UUID)
    /// Interleave the books of one shelf, like Mix. Mix filters (hidden, snoozed, finished)
    /// do not apply: the shelf is the reader's own choice.
    case shelf(ShelfSelection)
    /// The reading list: the books of the first set with a book that is not finished, mixed
    /// like a shelf. When every book of that set is finished or at its end, the next set
    /// follows in the same timeline.
    case readingList(ReadingListSelection)
    /// A reading plan: its books one after another, in order, like One book mode. When the
    /// current book is finished or at its end, the next book follows in the same timeline.
    case plan(PlanSelection)

    /// Mix, shelf and reading list mode interleave books; One book and plan mode do not.
    var interleaves: Bool { !readsInOrder }

    /// One book and plan mode: straight through the text, with the chapter in the navigation
    /// bar, threads and the "you were here" line.
    var readsInOrder: Bool {
        switch self {
        case .single, .plan: return true
        case .mix, .shelf, .readingList: return false
        }
    }
}

/// The reading plan a plan-mode feed reads.
struct PlanSelection: Equatable, Sendable {
    let id: UUID
    let name: String
    let bookIDs: [UUID]
}

/// The shelf a shelf-mode feed shows.
struct ShelfSelection: Equatable, Sendable {
    let id: UUID
    let name: String
    let bookIDs: [UUID]
}

/// The sets of the reading list, in order, as book ids, with the names they show.
struct ReadingListSelection: Equatable, Sendable {
    let sets: [[UUID]]
    var names: [String] = []

    /// The name of the set that holds the book.
    func name(ofSetContaining bookID: UUID) -> String? {
        guard let index = sets.firstIndex(where: { $0.contains(bookID) }), names.indices.contains(index) else { return nil }
        return names[index]
    }
}

/// One post in the timeline.
struct FeedPost: Identifiable, Equatable {
    let id: String
    let bookID: UUID
    let bookTitle: String
    let bookAuthor: String
    let bookTotalCharacters: Int
    let segment: SegmentRecord
    /// Set on the first post of a chapter in One book mode.
    var chapterHeader: String?
    /// This post joins the previous post in a thread (One book mode).
    var continuesThread: Bool
    /// The next post joins this one in a thread (One book mode).
    var threadContinuesBelow: Bool
    /// The post comes from Mix mode or Saved, where posts of different books or places sit
    /// together (tapping the post opens it in context).
    var showsThreadButton: Bool
    /// Part number (1-based) when a long segment was split by the word limit.
    let part: Int
    let partCount: Int
    /// The first post of a chapter: the post shows a "New chapter" line.
    var startsChapter: Bool
    /// One book mode: the navigation bar shows the chapter, so the post's grey line leaves it out.
    var chapterInTitle = false
    /// Plan mode: the first post of the plan's next book, after the last post of the one before.
    var startsBook = false

    static func makeID(bookID: UUID, style: PostStyle, index: Int, part: Int = 1, partCount: Int = 1) -> String {
        let base = "\(bookID.uuidString)|\(style.rawValue)|\(index)"
        return partCount > 1 ? "\(base)|\(part)/\(partCount)" : base
    }

    /// `segment` is the stored segment, or one part of it (same index, a sub-range of the text).
    init(segment: SegmentRecord, book: FeedBook, showsThreadButton: Bool, part: Int = 1, partCount: Int = 1) {
        self.id = FeedPost.makeID(bookID: segment.bookID, style: segment.style, index: segment.index, part: part, partCount: partCount)
        self.bookID = segment.bookID
        self.bookTitle = book.title
        self.bookAuthor = book.author
        self.bookTotalCharacters = book.totalCharacters
        self.segment = segment
        self.chapterHeader = nil
        self.continuesThread = false
        self.threadContinuesBelow = false
        self.showsThreadButton = showsThreadButton
        self.part = part
        self.partCount = partCount
        self.startsChapter = false
    }

    var percent: Int { TextUtils.percent(segment.charStart, of: bookTotalCharacters) }

    /// "Chapter 3 · 42%", or "42%" when the book has no chapter labels, then "· 1/3" for parts.
    /// The grey line under the title: the chapter, the percent only on the first post of a
    /// chapter, and the part number of a split paragraph. Empty when there is nothing to show.
    /// In One book mode only the part number ("1/3"): the navigation bar shows the chapter and
    /// the place, so the post's top row stays clear for its buttons.
    var progressLine: String {
        chapterInTitle
            ? line(showingChapter: false, showingPercent: false)
            : line(showingChapter: true, showingPercent: startsChapter)
    }

    /// The chapter, the percent and the part number, always (context peek).
    var fullProgressLine: String {
        line(showingChapter: true, showingPercent: true)
    }

    /// The first line of a post without its title line, beside the buttons. Mix: the chapter
    /// and percent. One book mode: only the part number, often empty (the row then holds only
    /// the buttons).
    var leadLine: String {
        if chapterInTitle || !progressLine.isEmpty { return progressLine }
        return line(showingChapter: true, showingPercent: true)
    }

    private func line(showingChapter: Bool, showingPercent: Bool) -> String {
        var parts: [String] = []
        if showingChapter && !segment.chapter.isEmpty { parts.append(segment.chapter) }
        if showingPercent { parts.append("\(percent)%") }
        if partCount > 1 { parts.append("\(part)/\(partCount)") }
        return parts.joined(separator: " \u{00B7} ")
    }
}

/// A post that was taken off the top of a long feed: what is needed to make the same post again
/// from the library, without its text.
struct PassedPost {
    /// Shares its characters with `FeedEngine.shownIDs`.
    let id: String
    let bookID: UUID
    let style: PostStyle
    let index: Int
    let charStart: Int
    let charEnd: Int
    let part: Int
    let partCount: Int
    let startsChapter: Bool
    let hasChapterHeader: Bool
    let startsBook: Bool
    let continuesThread: Bool
    let threadContinuesBelow: Bool

    init(_ post: FeedPost) {
        id = post.id
        bookID = post.bookID
        style = post.segment.style
        index = post.segment.index
        charStart = post.segment.charStart
        charEnd = post.segment.charEnd
        part = post.part
        partCount = post.partCount
        startsChapter = post.startsChapter
        hasChapterHeader = post.chapterHeader != nil
        startsBook = post.startsBook
        continuesThread = post.continuesThread
        threadContinuesBelow = post.threadContinuesBelow
    }

    /// The post again, from its whole segment.
    func post(from segment: SegmentRecord, book: FeedBook, mode: FeedMode) -> FeedPost {
        var own = segment
        if partCount > 1 {
            // As `PostPiece.pieces` cut it.
            let text = segment.text as NSString
            let start = min(max(0, charStart - segment.charStart), text.length)
            let end = part == partCount ? text.length : min(max(start, charEnd - segment.charStart), text.length)
            own = SegmentRecord(
                bookID: segment.bookID, style: segment.style, index: segment.index,
                charStart: charStart, charEnd: charEnd, chapter: segment.chapter,
                text: text.substring(with: NSRange(location: start, length: end - start)).trimmingCharacters(in: .whitespacesAndNewlines)
            )
        }
        var post = FeedPost(segment: own, book: book, showsThreadButton: mode.interleaves, part: part, partCount: partCount)
        post.chapterInTitle = mode.readsInOrder
        post.startsChapter = startsChapter
        post.chapterHeader = hasChapterHeader ? segment.chapter : nil
        post.startsBook = startsBook
        post.continuesThread = continuesThread
        post.threadContinuesBelow = threadContinuesBelow
        return post
    }
}

/// A segment to show: the whole segment, or one part of it.
struct PostPiece: Equatable {
    let segment: SegmentRecord
    let part: Int
    let partCount: Int

    /// Splits a segment by the word limit. Each part keeps the segment's index and chapter;
    /// the last part's range runs to the segment's end, so the parts tile the segment.
    static func pieces(of segment: SegmentRecord, limit: Int?, splitter: SentenceSplitter) -> [PostPiece] {
        guard let limit else { return [PostPiece(segment: segment, part: 1, partCount: 1)] }
        let ranges = PostSplitter.parts(of: segment.text, limit: limit, splitter: splitter)
        guard ranges.count > 1 else { return [PostPiece(segment: segment, part: 1, partCount: 1)] }
        let text = segment.text as NSString
        return ranges.enumerated().map { n, range in
            let isLast = n == ranges.count - 1
            let part = SegmentRecord(
                bookID: segment.bookID,
                style: segment.style,
                index: segment.index,
                charStart: segment.charStart + range.lowerBound,
                charEnd: isLast ? segment.charEnd : segment.charStart + range.upperBound,
                chapter: segment.chapter,
                text: text.substring(with: NSRange(range)).trimmingCharacters(in: .whitespacesAndNewlines)
            )
            return PostPiece(segment: part, part: n + 1, partCount: ranges.count)
        }
    }
}

/// SplitMix64. Deterministic, so tests can fix the shuffle.
struct SeededGenerator: RandomNumberGenerator {
    private var state: UInt64

    init(seed: UInt64) {
        state = seed
    }

    mutating func next() -> UInt64 {
        state &+= 0x9E37_79B9_7F4A_7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
        z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
        return z ^ (z >> 31)
    }
}

/// Builds the timeline. Pure logic over a `SegmentSource`; it holds no UI state.
///
/// Guarantees within one session (one engine):
/// - A post is never shown twice and the list never holds a post twice.
/// - A book's position changes only through `markShown`, which is called for posts that
///   were actually on screen.
/// - Segments are fetched in small batches by (book, style, index); the engine never loads
///   a whole book.
/// - With a word limit, a long segment becomes parts of at most that many words; parts tile
///   the segment, so positions resume inside a segment at the right part.
/// - Mix leaves out hidden and snoozed books and picks books in proportion to their weight.
final class FeedEngine {
    static let fetchBatchSize = 20
    static let pageSize = 30

    let style: PostStyle
    let mode: FeedMode
    let wordLimit: WordLimit
    private(set) var books: [UUID: FeedBook] = [:]
    private var bookOrder: [UUID] = []
    private(set) var posts: [FeedPost] = []
    /// The posts above `posts` that a long session took off the list (`dropPassed`), oldest
    /// first. `loadEarlier` brings them back.
    private(set) var passed: [PassedPost] = []
    private(set) var isAtEnd = false
    private(set) var shownIDs: Set<String> = []

    private let source: SegmentSource
    private let now: () -> Date
    private var rng: SeededGenerator
    private let splitter = SentenceSplitter()
    private var nextIndex: [UUID: Int] = [:]
    private var buffers: [UUID: [PostPiece]] = [:]
    private var exhausted: Set<UUID> = []
    /// End offset of the furthest post shown per book in this session.
    private var lastShownEnd: [UUID: Int] = [:]
    /// Parts that end at or before this offset are skipped (resuming inside a segment).
    private var skipBefore: [UUID: Int] = [:]
    /// Chapter of the segment before the next one to emit, per book.
    private var previousChapter: [UUID: String] = [:]
    private var emittedIDs: Set<String> = []
    private var positionByID: [String: Int] = [:]
    private var shownPrefix = 0
    private var leadingBook: UUID?
    /// Mix, shelves, reading list: the book whose split paragraph is not finished yet. Its
    /// next part comes next, so no other book comes between the parts of one paragraph.
    private var unfinishedParagraphBook: UUID?
    /// One book mode: the first post of this build, which holds the reader's saved place (the
    /// post that was at the top of the screen when they left).
    private var resumePostID: String?

    /// One book mode: the post that marks where the reader was, once earlier posts sit above it
    /// (the feed draws a faint line on top of it). Nil while it is the first post, and in Mix.
    var resumeLineID: String? {
        guard let resumePostID, posts.first?.id != resumePostID || !passed.isEmpty, positionByID[resumePostID] != nil else { return nil }
        return resumePostID
    }
    /// Books whose last post was shown since the last `takeCompletedBooks()`.
    private var completedBooks: [UUID] = []

    init(
        source: SegmentSource,
        books: [FeedBook],
        style: PostStyle,
        mode: FeedMode,
        seed: UInt64,
        wordLimit: WordLimit = .off,
        now: @escaping () -> Date = { Date() }
    ) {
        self.source = source
        self.style = style
        self.mode = mode
        self.wordLimit = wordLimit
        self.now = now
        self.rng = SeededGenerator(seed: seed)
        for book in books {
            self.books[book.id] = book
            bookOrder.append(book.id)
        }
    }

    func style(for bookID: UUID) -> PostStyle {
        books[bookID]?.effectiveStyle(style) ?? style
    }

    func index(ofPost id: String) -> Int? {
        positionByID[id]
    }

    /// Appends up to `count` posts. Sets `isAtEnd` when every active book is exhausted.
    func loadMore(_ count: Int = FeedEngine.pageSize) {
        var added = 0
        while added < count {
            guard let bookID = pickBook() else {
                isAtEnd = true
                break
            }
            guard let piece = nextPiece(for: bookID) else {
                exhausted.insert(bookID)
                continue
            }
            let id = FeedPost.makeID(bookID: bookID, style: piece.segment.style, index: piece.segment.index, part: piece.part, partCount: piece.partCount)
            if emittedIDs.contains(id) { continue }
            append(piece)
            added += 1
        }
    }

    /// One book and plan mode: the book of the first post, when earlier posts of it can go
    /// above the list.
    private var earlierBook: UUID? {
        guard let first = posts.first else { return nil }
        switch mode {
        case let .single(bookID): return first.bookID == bookID ? bookID : nil
        case let .plan(plan): return plan.bookIDs.contains(first.bookID) ? first.bookID : nil
        case .mix, .shelf, .readingList: return nil
        }
    }

    /// Earlier posts can go above the list: posts that `dropPassed` took off it, or, in One
    /// book and plan mode, the text before a list that does not start at the beginning of the
    /// book.
    var hasEarlierPosts: Bool {
        if !passed.isEmpty { return true }
        guard earlierBook != nil, let first = posts.first else { return false }
        return first.segment.charStart > 0
    }

    /// One book mode: there are earlier posts in the first post's own chapter, so scrolling up
    /// can go back to the start of the chapter. Posts that were on the list before always count.
    var hasEarlierPostsInChapter: Bool {
        if !passed.isEmpty { return true }
        guard hasEarlierPosts, let bookID = earlierBook, let book = books[bookID], let first = posts.first else { return false }
        if first.part > 1 { return true }
        guard first.segment.index > 0,
              let previous = source.segments(book: book, style: first.segment.style, from: first.segment.index - 1, limit: 1).first
        else { return false }
        return previous.chapter == first.segment.chapter
    }

    /// One book mode: puts up to `count` posts from before the first post above it, in book
    /// order. With `withinChapter` it stops at the start of the first post's chapter (the
    /// default); without it ("Scroll back through the book") it goes on to the start of the
    /// book. They count as already shown, because they are behind the reader's place, so the
    /// place never moves back and reading time is not counted again.
    /// Posts that `dropPassed` took off the list come back first, in every mode.
    /// Returns the number of posts added.
    @discardableResult
    func loadEarlier(_ count: Int = FeedEngine.pageSize, withinChapter: Bool = false) -> Int {
        if !passed.isEmpty { return restorePassed(count) }
        guard hasEarlierPosts, let bookID = earlierBook, let book = books[bookID], let first = posts.first else { return 0 }
        let bookStyle = first.segment.style
        let chapter = first.segment.chapter
        var reachedChapterStart = false
        let limit = wordLimit.limit(for: book)
        var earlier: [PostPiece] = []
        // Parts of the first post's own segment that come before it.
        if first.part > 1, let own = source.segments(book: book, style: bookStyle, from: first.segment.index, limit: 1).first {
            earlier = PostPiece.pieces(of: own, limit: limit, splitter: splitter)
                .filter { $0.segment.charEnd <= first.segment.charStart }
        }
        var upper = first.segment.index
        while earlier.count < count && upper > 0 && !reachedChapterStart {
            let from = max(0, upper - FeedEngine.fetchBatchSize)
            var batch = segments(of: book, style: bookStyle, from: from, to: upper)
            guard !batch.isEmpty else { break }
            if withinChapter, let last = batch.lastIndex(where: { $0.chapter != chapter }) {
                batch.removeSubrange(...last)
                reachedChapterStart = true
            }
            earlier = batch.flatMap { PostPiece.pieces(of: $0, limit: limit, splitter: splitter) } + earlier
            upper = from
        }
        // Only posts that are in the list now are left out. Posts above the reader's place also
        // count as shown, and after a refresh the feed must be able to show them again.
        let pieces = earlier.suffix(count).filter {
            positionByID[FeedPost.makeID(bookID: bookID, style: $0.segment.style, index: $0.segment.index, part: $0.part, partCount: $0.partCount)] == nil
        }
        guard let earliest = pieces.first else { return 0 }

        // Chapter of the segment before the earliest new post, for the "New chapter" line.
        var previous: String? = nil
        if earliest.part > 1 {
            previous = earliest.segment.chapter
        } else if earliest.segment.index > 0 {
            previous = source.segments(book: book, style: bookStyle, from: earliest.segment.index - 1, limit: 1).first?.chapter
        }
        var added: [FeedPost] = []
        for piece in pieces {
            var post = FeedPost(segment: piece.segment, book: book, showsThreadButton: false, part: piece.part, partCount: piece.partCount)
            post.chapterInTitle = true
            if piece.part == 1 {
                post.startsChapter = !piece.segment.chapter.isEmpty && piece.segment.chapter != previous
                    && (previous != nil || piece.segment.index == 0)
            }
            previous = piece.segment.chapter
            if let last = added.indices.last, Self.continues(added[last], post) {
                post.continuesThread = true
                added[last].threadContinuesBelow = true
            } else if post.startsChapter {
                post.chapterHeader = piece.segment.chapter
            }
            added.append(post)
        }
        // The old first post now has a post above it: join the thread or keep its header.
        var oldFirst = posts[0]
        oldFirst.continuesThread = false
        oldFirst.chapterHeader = nil
        if let last = added.indices.last, Self.continues(added[last], oldFirst) {
            oldFirst.continuesThread = true
            added[last].threadContinuesBelow = true
        } else if oldFirst.startsChapter {
            oldFirst.chapterHeader = oldFirst.segment.chapter
        }
        posts[0] = oldFirst
        for post in added {
            emittedIDs.insert(post.id)
            shownIDs.insert(post.id)
        }
        posts = added + posts
        rebuildPostIndex()
        return added.count
    }

    // MARK: Long sessions

    /// Takes the posts more than `count` above the post `id` off the list, so the list stays
    /// short however long the session is. Only posts that count as shown go. They come back
    /// with `loadEarlier`. Returns their ids.
    @discardableResult
    func dropPassed(above id: String, keeping count: Int) -> [String] {
        guard let top = positionByID[id] else { return [] }
        let drop = min(top, shownPrefix) - max(0, count)
        guard drop > 0 else { return [] }
        let dropped = posts[..<drop].map(PassedPost.init)
        passed += dropped
        posts.removeFirst(drop)
        rebuildPostIndex()
        return dropped.map(\.id)
    }

    /// Where the last `count` posts taken off the list are, so they can be read ahead.
    func passedPlaces(last count: Int) -> [SegmentPlace] {
        places(of: passed.suffix(count))
    }

    private func places(of posts: ArraySlice<PassedPost>) -> [SegmentPlace] {
        var seen = Set<Int64>()
        return posts.compactMap { post in
            guard let book = books[post.bookID] else { return nil }
            let place = SegmentPlace(book: book, style: post.style, index: post.index)
            return seen.insert(place.key).inserted ? place : nil
        }
    }

    /// Puts up to `count` of the posts taken off the list back on top of it, as they were.
    private func restorePassed(_ count: Int) -> Int {
        let batch = passed.suffix(max(1, count))
        let places = places(of: batch)
        let records = source.segments(at: places)
        // The library gave nothing at all: the posts stay where they are for the next try.
        guard !records.isEmpty else { return 0 }
        let restored = batch.compactMap { post -> FeedPost? in
            guard let book = books[post.bookID],
                  let record = records[SegmentPlace(book: book, style: post.style, index: post.index).key] else { return nil }
            return post.post(from: record, book: book, mode: mode)
        }
        passed.removeLast(batch.count)
        posts = restored + posts
        rebuildPostIndex()
        return restored.count
    }

    /// Every segment from `start` up to (not with) `end`. A source may answer in parts (the
    /// prefetcher gives what it has in memory, or a few at a time), so it is asked again until
    /// the range is full: a part taken for the whole would leave text out of the feed.
    private func segments(of book: FeedBook, style: PostStyle, from start: Int, to end: Int) -> [SegmentRecord] {
        var result: [SegmentRecord] = []
        var next = start
        while next < end {
            let part = source.segments(book: book, style: style, from: next, limit: end - next)
            guard let last = part.last, last.index >= next else { return [] }
            result += part
            next = last.index + 1
        }
        return result
    }

    /// One book and plan mode: the book and segment of the first post, when there is text
    /// before it, so the posts above can be read ahead.
    var earliestPlace: (book: FeedBook, style: PostStyle, index: Int)? {
        guard passed.isEmpty, hasEarlierPosts, let bookID = earlierBook, let book = books[bookID], let first = posts.first else { return nil }
        return (book, first.segment.style, first.segment.index)
    }

    /// `post` follows `previous` directly in the same chapter of the same book (a thread).
    private static func continues(_ previous: FeedPost, _ post: FeedPost) -> Bool {
        previous.bookID == post.bookID
            && previous.segment.charEnd == post.segment.charStart
            && previous.segment.chapter == post.segment.chapter
    }

    /// Marks the post with `id` and every post above it as shown. Returns the new positions
    /// of the books whose position moved forward.
    @discardableResult
    func markShown(through id: String) -> [UUID: Int] {
        guard let last = positionByID[id], last >= shownPrefix else { return [:] }
        var updates: [UUID: Int] = [:]
        for i in shownPrefix...last {
            let post = posts[i]
            guard shownIDs.insert(post.id).inserted else { continue }
            let bookID = post.bookID
            if isLastPost(post), books[bookID]?.isFinished == false, !completedBooks.contains(bookID) {
                completedBooks.append(bookID)
            }
            lastShownEnd[bookID] = max(lastShownEnd[bookID] ?? 0, post.segment.charEnd)
            if var book = books[bookID], post.segment.charStart > book.positionOffset {
                book.positionOffset = post.segment.charStart
                books[bookID] = book
                updates[bookID] = book.positionOffset
            }
        }
        shownPrefix = last + 1
        return updates
    }

    /// The books whose last post scrolled past since the last call: the reader reached the
    /// end, so the app marks them finished.
    func takeCompletedBooks() -> [UUID] {
        defer { completedBooks = [] }
        return completedBooks
    }

    /// Rebuilds the list. Mix mode gets a new shuffle. Posts already shown in this session
    /// are never loaded again; loaded but unseen posts can come back.
    func refresh(seed: UInt64, leadingBook: UUID? = nil) {
        rng = SeededGenerator(seed: seed)
        posts = []
        passed = []
        positionByID = [:]
        shownPrefix = 0
        buffers = [:]
        nextIndex = [:]
        skipBefore = [:]
        previousChapter = [:]
        exhausted = []
        emittedIDs = shownIDs
        isAtEnd = false
        resumePostID = nil
        self.leadingBook = leadingBook
        unfinishedParagraphBook = nil
        loadMore()
    }

    /// Moves a book to `offset` on an explicit request ("Continue in feed from here", "Jump to").
    /// The book's posts may then be shown again.
    func resetBook(_ bookID: UUID, offset: Int) {
        guard var book = books[bookID] else { return }
        book.positionOffset = offset
        books[bookID] = book
        lastShownEnd[bookID] = nil
        let prefix = bookID.uuidString + "|"
        shownIDs = shownIDs.filter { !$0.hasPrefix(prefix) }
    }

    /// Applies library changes: removes deleted books, adds new ones, and takes the new feed
    /// settings (hide, snooze, weight) of existing books. Unseen posts of books that Mix now
    /// leaves out are removed; posts already shown stay. Keeps session state.
    func updateBooks(_ newBooks: [FeedBook]) {
        let newIDs = Set(newBooks.map(\.id))
        let removed = Set(bookOrder).subtracting(newIDs)
        for id in removed {
            books[id] = nil
            nextIndex[id] = nil
            buffers[id] = nil
            exhausted.remove(id)
            lastShownEnd[id] = nil
            skipBefore[id] = nil
            previousChapter[id] = nil
        }
        bookOrder.removeAll { removed.contains($0) }
        if !removed.isEmpty { passed.removeAll { removed.contains($0.bookID) } }
        for book in newBooks {
            if let current = books[book.id] {
                // New details, Mix settings and finish date; the feed keeps its own place.
                var updated = book
                updated.positionOffset = current.positionOffset
                books[book.id] = updated
            } else {
                books[book.id] = book
                bookOrder.append(book.id)
                isAtEnd = false
            }
        }
        let active = retainedBooks()
        let before = posts.count
        posts = posts.enumerated().filter { n, post in
            guard !removed.contains(post.bookID) else { return false }
            return active.contains(post.bookID) || n < shownPrefix || shownIDs.contains(post.id)
        }.map(\.element)
        if posts.count != before {
            // A removed post can break a thread; keep a line only where the next post continues it.
            for n in posts.indices {
                posts[n].threadContinuesBelow = n + 1 < posts.count
                    && posts[n + 1].continuesThread
                    && posts[n + 1].bookID == posts[n].bookID
            }
            rebuildPostIndex()
        }
    }

    // MARK: - Private

    private func activeBooks() -> [UUID] {
        switch mode {
        case .mix:
            let date = now()
            return bookOrder.filter { books[$0]?.isExcludedFromMix(now: date) == false }
        case let .single(id):
            return books[id] == nil ? [] : [id]
        case let .shelf(shelf):
            let ids = Set(shelf.bookIDs)
            return bookOrder.filter { ids.contains($0) }
        case let .readingList(list):
            // The first set with a book still to read; finished books and books at their end
            // in this session do not count.
            for set in list.sets {
                let open = set.filter { id in
                    guard let book = books[id] else { return false }
                    return !book.isFinished && !exhausted.contains(id)
                }
                if !open.isEmpty { return open }
            }
            return []
        case let .plan(plan):
            // The first book of the plan still to read.
            let current = plan.bookIDs.first { id in
                guard let book = books[id] else { return false }
                return !book.isFinished && !exhausted.contains(id)
            }
            return current.map { [$0] } ?? []
        }
    }

    /// Books whose unseen posts stay in the list when the library changes. In the reading
    /// list, that is every book not finished: the last posts of a set stay while the next
    /// set loads.
    private func retainedBooks() -> Set<UUID> {
        if case let .readingList(list) = mode {
            return Set(list.sets.joined().filter { books[$0]?.isFinished == false })
        }
        if case let .plan(plan) = mode {
            return Set(plan.bookIDs.filter { books[$0]?.isFinished == false })
        }
        return Set(activeBooks())
    }

    /// The post is the last piece of its book.
    private func isLastPost(_ post: FeedPost) -> Bool {
        guard let book = books[post.bookID], post.part == post.partCount else { return false }
        return post.segment.index >= book.segmentCount(post.segment.style) - 1
    }

    /// Random book, weighted by `feedWeight` (Mix). One book mode has one candidate.
    private func pickBook() -> UUID? {
        let candidates = activeBooks().filter { !exhausted.contains($0) }
        guard !candidates.isEmpty else { return nil }
        if let unfinished = unfinishedParagraphBook {
            unfinishedParagraphBook = nil
            if candidates.contains(unfinished) { return unfinished }
        }
        if let leading = leadingBook {
            leadingBook = nil
            if candidates.contains(leading) { return leading }
        }
        if candidates.count == 1 { return candidates[0] }
        let weights = candidates.map { min(max(books[$0]?.feedWeight ?? 1, 0.1), 10) }
        let total = weights.reduce(0, +)
        var target = Double.random(in: 0..<total, using: &rng)
        for (candidate, weight) in zip(candidates, weights) {
            if target < weight { return candidate }
            target -= weight
        }
        return candidates[candidates.count - 1]
    }

    /// Where a book continues: after the furthest post shown in this session, or at its
    /// saved position. Sets the skip offset and the chapter of the segment before.
    private func startIndex(for bookID: UUID) -> Int? {
        guard let book = books[bookID] else { return nil }
        let bookStyle = style(for: bookID)
        let offset = lastShownEnd[bookID] ?? book.positionOffset
        if lastShownEnd[bookID] != nil && offset >= book.totalCharacters { return nil }
        let index = source.indexContaining(offset: offset, book: book, style: bookStyle) ?? 0
        skipBefore[bookID] = offset
        if index > 0, let before = source.segments(book: book, style: bookStyle, from: index - 1, limit: 1).first {
            previousChapter[bookID] = before.chapter
        }
        return index
    }

    private func nextPiece(for bookID: UUID) -> PostPiece? {
        guard let book = books[bookID] else { return nil }
        let bookStyle = style(for: bookID)
        let limit = wordLimit.limit(for: book)
        while buffers[bookID, default: []].isEmpty {
            let start: Int
            if let next = nextIndex[bookID] {
                start = next
            } else if let first = startIndex(for: bookID) {
                start = first
            } else {
                return nil
            }
            guard start < book.segmentCount(bookStyle) else { return nil }
            let batch = source.segments(book: book, style: bookStyle, from: start, limit: FeedEngine.fetchBatchSize)
            guard let last = batch.last else { return nil }
            nextIndex[bookID] = last.index + 1
            let skip = skipBefore[bookID] ?? 0
            skipBefore[bookID] = nil
            buffers[bookID] = batch
                .flatMap { PostPiece.pieces(of: $0, limit: limit, splitter: splitter) }
                .filter { $0.segment.charEnd > skip }
        }
        guard var buffer = buffers[bookID], !buffer.isEmpty else { return nil }
        let piece = buffer.removeFirst()
        buffers[bookID] = buffer
        return piece
    }

    private func append(_ piece: PostPiece) {
        let segment = piece.segment
        guard let book = books[segment.bookID] else { return }
        var post = FeedPost(segment: segment, book: book, showsThreadButton: mode.interleaves, part: piece.part, partCount: piece.partCount)
        let previous = previousChapter[segment.bookID]
        if piece.part == 1 {
            post.startsChapter = !segment.chapter.isEmpty && segment.chapter != previous
                && (previous != nil || segment.index == 0)
        }
        previousChapter[segment.bookID] = segment.chapter
        if mode.readsInOrder {
            post.chapterInTitle = true
            if posts.isEmpty { resumePostID = post.id }
            if case .plan = mode, let last = posts.last, last.bookID != segment.bookID {
                // The plan goes on with its next book: a line above the post says which.
                post.startsBook = true
            }
            if let lastIndex = posts.indices.last,
               posts[lastIndex].bookID == segment.bookID,
               posts[lastIndex].segment.charEnd == segment.charStart,
               posts[lastIndex].segment.chapter == segment.chapter {
                post.continuesThread = true
                posts[lastIndex].threadContinuesBelow = true
            } else if post.startsChapter {
                // Only where a chapter begins: the navigation bar shows the current chapter.
                post.chapterHeader = segment.chapter
            }
        } else if piece.part > 1, let lastIndex = posts.indices.last,
                  posts[lastIndex].bookID == segment.bookID,
                  posts[lastIndex].segment.index == segment.index,
                  posts[lastIndex].segment.charEnd == segment.charStart {
            // The parts of one paragraph, together: a thread, as in One book mode.
            post.continuesThread = true
            posts[lastIndex].threadContinuesBelow = true
        }
        // The rest of this paragraph comes next, before any other book.
        unfinishedParagraphBook = piece.part < piece.partCount ? segment.bookID : nil
        emittedIDs.insert(post.id)
        positionByID[post.id] = posts.count
        posts.append(post)
    }

    private func rebuildPostIndex() {
        positionByID = [:]
        for (i, post) in posts.enumerated() { positionByID[post.id] = i }
        shownPrefix = 0
        while shownPrefix < posts.count, shownIDs.contains(posts[shownPrefix].id) { shownPrefix += 1 }
    }
}
