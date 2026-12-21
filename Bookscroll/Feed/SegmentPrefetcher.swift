import Foundation
import SwiftData

/// Keeps the feed's next posts in memory, so scrolling never waits for the library.
///
/// The posts ahead are read in the background, in model contexts of their own, with their
/// text already taken out of the compressed book text (`BookTextStore`). The feed then takes
/// its next posts from memory on the main thread, without a fetch.
///
/// - One book mode keeps the next 150 to 450 posts of the book.
/// - Mix, shelves and the reading list pick a book at random for each post, so any book can
///   come next. When the feed opens, the first few posts of every book in it are read in the
///   background (up to `warmBookLimit` books); a book whose posts run low gets its next posts
///   read in the background too.
///
/// A request that finds nothing in memory still reads the library at once (a miss), as before.
/// Books outside the feed always read from the library.
final class SegmentPrefetcher: SegmentSource {
    struct Plan: Equatable {
        /// Posts read in one background batch for a book.
        let ahead: Int
        /// Fewer posts than this left ahead in a book starts its next batch.
        let refillBelow: Int
        /// Posts kept behind the place the feed reads in a book, for scrolling back.
        let keepBehind: Int
        /// Most posts a miss reads at once (the rest come in the background).
        let missLimit: Int
    }

    static let onePlan = Plan(ahead: 300, refillBelow: 150, keepBehind: 100, missLimit: .max)
    static let manyBooksPlan = Plan(ahead: 20, refillBelow: 4, keepBehind: 2, missLimit: 4)

    /// Mixed feeds: posts kept ahead in each book. A page of the feed (`FeedEngine.pageSize`
    /// posts) is made at once, without waiting for the background, so with few books each
    /// book must hold about two pages' share: 4 with many books, 12 with 6, 62 with one.
    static func mixDepth(books: Int) -> Int {
        max(manyBooksPlan.refillBelow, FeedEngine.pageSize * 2 / max(1, books) + 2)
    }

    /// The mixed-feed plan for `books` books.
    static func mixPlan(books: Int) -> Plan {
        let depth = mixDepth(books: books)
        return Plan(ahead: max(manyBooksPlan.ahead, depth * 3), refillBelow: depth, keepBehind: manyBooksPlan.keepBehind, missLimit: manyBooksPlan.missLimit)
    }
    /// One book mode: kept for the tests and the README.
    static var ahead: Int { onePlan.ahead }
    static var refillBelow: Int { onePlan.refillBelow }
    static var keepBehind: Int { onePlan.keepBehind }
    /// Most books read ahead when a mixed feed opens, so a very large library stays small in
    /// memory (about 5 posts each).
    static let warmBookLimit = 800

    private struct Key: Hashable {
        let bookID: UUID
        let ordinal: Int
        let style: PostStyle
    }

    private final class Lane {
        var records: [Int: SegmentRecord] = [:]
        /// Index of the segment that contains an offset (the places the feed starts at).
        var starts: [Int: Int] = [:]
        /// The end of the furthest request, so a look back does not start a batch behind.
        var frontier = 0
        var loading = false
        var loadingEarlier = false
    }

    private let store: LibraryStore
    private let container: ModelContainer
    private let queue = DispatchQueue(label: "Bookscroll.SegmentPrefetcher", qos: .userInitiated)

    private(set) var plan = SegmentPrefetcher.onePlan
    private var isMixed = false
    /// Books whose posts are kept; empty: none (every request reads the library).
    private var candidates: Set<UUID> = []
    private var style: PostStyle?
    private var lanes: [Key: Lane] = [:]
    /// Changes when everything is cleared, so a batch for an old feed is dropped.
    private var generation = 0
    private var warming = 0

    /// Called on the main thread with the posts of each background batch.
    var onPrefetched: (([SegmentRecord]) -> Void)?
    /// Requests answered from memory, and requests that needed the library (tests, logs).
    private(set) var hits = 0
    private(set) var misses = 0

    init(store: LibraryStore) {
        self.store = store
        self.container = store.context.container
    }

    /// One book mode: keeps the posts of this book ahead. Another book (or nil) clears what is
    /// kept.
    func focus(on bookID: UUID?) {
        let wanted: Set<UUID> = bookID.map { [$0] } ?? []
        guard wanted != candidates || isMixed else { return }
        clear()
        plan = Self.onePlan
        isMixed = false
        candidates = wanted
    }

    /// Sets up for a new feed: One book mode keeps one book far ahead; the other modes keep a
    /// few posts of each of `books` and read them now, in the background.
    func configure(mode: FeedMode, books: [FeedBook], style: PostStyle, now: Date = .now) {
        if case let .single(id) = mode {
            focus(on: id)
            self.style = style
            return
        }
        // A mixed feed again in the same style (pull to refresh, another shelf): the posts in
        // memory stay, and only books without their next posts there are read again.
        if !isMixed || self.style != style { clear() }
        isMixed = true
        self.style = style
        let feedBooks = Self.feedBooks(of: mode, in: books, now: now)
        candidates = Set(feedBooks.map(\.id))
        plan = Self.mixPlan(books: candidates.count)
        lanes = lanes.filter { candidates.contains($0.key.bookID) }
        warm(feedBooks.filter { !isWarm($0, style: style) }, style: style)
    }

    /// The book's place and the `plan.refillBelow` posts from it are in memory.
    private func isWarm(_ book: FeedBook, style: PostStyle) -> Bool {
        let bookStyle = book.effectiveStyle(style)
        guard let lane = lanes[Key(bookID: book.id, ordinal: book.ordinal, style: bookStyle)],
              let start = lane.starts[book.positionOffset] else { return false }
        let end = min(start + plan.refillBelow, book.segmentCount(bookStyle))
        return (max(0, start - 1)..<end).allSatisfy { lane.records[$0] != nil }
    }

    /// The library changed (a mixed feed): keeps the books still in it and reads the first
    /// posts of new ones.
    func booksChanged(mode: FeedMode, books: [FeedBook], now: Date = .now) {
        guard isMixed, let style else { return }
        let current = Set(Self.feedBooks(of: mode, in: books, now: now).map(\.id))
        let added = current.subtracting(candidates)
        candidates = current
        plan = Self.mixPlan(books: current.count)
        lanes = lanes.filter { current.contains($0.key.bookID) }
        warm(books.filter { added.contains($0.id) }, style: style)
    }

    func clear() {
        generation += 1
        lanes = [:]
        candidates = []
        warming = 0
    }

    /// True while a background batch is being read.
    var isLoading: Bool { warming > 0 || lanes.values.contains { $0.loading || $0.loadingEarlier } }

    /// Posts kept in memory now.
    var keptCount: Int { lanes.values.reduce(0) { $0 + $1.records.count } }

    /// The books a mixed feed can pick from.
    static func feedBooks(of mode: FeedMode, in books: [FeedBook], now: Date) -> [FeedBook] {
        switch mode {
        case .mix:
            return books.filter { !$0.isExcludedFromMix(now: now) }
        case let .single(id):
            return books.filter { $0.id == id }
        case let .shelf(shelf):
            let ids = Set(shelf.bookIDs)
            return books.filter { ids.contains($0.id) }
        case let .readingList(list):
            // The set the feed reads now and the one after it (a long list would otherwise
            // warm every book in it and keep few posts of the one being read).
            let byID = Dictionary(books.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
            let open = list.sets.map { $0.compactMap { byID[$0] }.filter { !$0.isFinished } }
            guard let current = open.firstIndex(where: { !$0.isEmpty }) else { return [] }
            let next = open[(current + 1)...].first { !$0.isEmpty } ?? []
            return open[current] + next
        case let .plan(plan):
            // The book the plan reads now and the next one, so the next book's first posts
            // are ready when the current book ends.
            let byID = Dictionary(books.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
            let open = plan.bookIDs.compactMap { byID[$0] }.filter { !$0.isFinished }
            return Array(open.prefix(2))
        }
    }

    // MARK: SegmentSource

    func segments(book: FeedBook, style: PostStyle, from index: Int, limit: Int) -> [SegmentRecord] {
        guard candidates.contains(book.id), index >= 0, limit > 0 else {
            return store.segments(book: book, style: style, from: index, limit: limit)
        }
        let key = Key(bookID: book.id, ordinal: book.ordinal, style: style)
        let lane = lane(for: key)
        var result: [SegmentRecord] = []
        var next = index
        while result.count < limit, let record = lane.records[next] {
            result.append(record)
            next += 1
        }
        if result.isEmpty {
            misses += 1
            // Behind the reader nothing comes in the background by itself: all of it at once.
            result = store.segments(book: book, style: style, from: index, limit: index < lane.frontier ? limit : min(limit, plan.missLimit))
            for record in result { lane.records[record.index] = record }
        } else {
            hits += 1
        }
        let end = (result.last?.index ?? index - 1) + 1
        if end >= lane.frontier - plan.keepBehind {
            lane.frontier = max(lane.frontier, end)
            trim(lane, keepingFrom: index - plan.keepBehind)
            refill(lane, key: key, after: end, total: book.segmentCount(style))
        }
        return result
    }

    func indexContaining(offset: Int, book: FeedBook, style: PostStyle) -> Int? {
        let key = Key(bookID: book.id, ordinal: book.ordinal, style: style)
        if candidates.contains(book.id), let index = lanes[key]?.starts[offset] {
            hits += 1
            return index
        }
        return store.indexContaining(offset: offset, book: book, style: style)
    }

    // MARK: Background

    private func lane(for key: Key) -> Lane {
        if let lane = lanes[key] { return lane }
        let lane = Lane()
        lanes[key] = lane
        return lane
    }

    private func trim(_ lane: Lane, keepingFrom lowest: Int) {
        guard lane.records.count > plan.ahead * 3 else { return }
        let highest = lane.frontier + plan.ahead * 2
        lane.records = lane.records.filter { $0.key >= lowest && $0.key < highest }
    }

    /// One book and plan modes: reads the `count` posts before `index` in the background, so
    /// scrolling back finds them in memory.
    func prepareEarlier(book: FeedBook, style: PostStyle, before index: Int, count: Int) {
        guard candidates.contains(book.id), index > 0, count > 0 else { return }
        let key = Key(bookID: book.id, ordinal: book.ordinal, style: style)
        let lane = lane(for: key)
        guard !lane.loadingEarlier else { return }
        let lowest = max(0, index - count)
        guard let last = (lowest..<index).last(where: { lane.records[$0] == nil }) else { return }
        lane.loadingEarlier = true
        let generation = generation
        let container = container
        queue.async { [weak self] in
            let batch = Self.read(container: container, ordinal: key.ordinal, style: key.style, from: lowest, limit: last - lowest + 1)
            DispatchQueue.main.async {
                guard let self, self.generation == generation, let lane = self.lanes[key] else { return }
                lane.loadingEarlier = false
                for record in batch where lane.records[record.index] == nil {
                    lane.records[record.index] = record
                }
                self.onPrefetched?(batch)
            }
        }
    }

    private func refill(_ lane: Lane, key: Key, after end: Int, total: Int) {
        guard !lane.loading else { return }
        var first = end
        while lane.records[first] != nil { first += 1 }
        guard first < total, first - end < plan.refillBelow else { return }
        lane.loading = true
        let generation = generation
        let container = container
        let count = min(plan.ahead, total - first)
        queue.async { [weak self] in
            let batch = Self.read(container: container, ordinal: key.ordinal, style: key.style, from: first, limit: count)
            DispatchQueue.main.async {
                guard let self, self.generation == generation, let lane = self.lanes[key] else { return }
                lane.loading = false
                for record in batch where lane.records[record.index] == nil {
                    lane.records[record.index] = record
                }
                self.onPrefetched?(batch)
            }
        }
    }

    /// Mixed feeds: reads, for each book, the post before its place (for the chapter line)
    /// and the next posts (the plan's depth), in the background, and hands them over in groups.
    private func warm(_ books: [FeedBook], style: PostStyle) {
        let books = Array(books.prefix(max(0, Self.warmBookLimit - lanes.count)))
        guard !books.isEmpty else { return }
        warming += 1
        let generation = generation
        let container = container
        let depth = plan.refillBelow
        queue.async { [weak self] in
            let context = ModelContext(container)
            var group: [(book: FeedBook, style: PostStyle, start: Int, records: [SegmentRecord])] = []
            func hand(_ items: [(book: FeedBook, style: PostStyle, start: Int, records: [SegmentRecord])], last: Bool) {
                DispatchQueue.main.async {
                    guard let self, self.generation == generation else { return }
                    for item in items where self.candidates.contains(item.book.id) {
                        let lane = self.lane(for: Key(bookID: item.book.id, ordinal: item.book.ordinal, style: item.style))
                        lane.starts[item.book.positionOffset] = item.start
                        for record in item.records where lane.records[record.index] == nil {
                            lane.records[record.index] = record
                        }
                    }
                    if last { self.warming = max(0, self.warming - 1) }
                    self.onPrefetched?(items.flatMap { $0.records })
                }
            }
            for book in books {
                let bookStyle = book.effectiveStyle(style)
                guard let start = SegmentQuery.indexContaining(offset: book.positionOffset, book: book, style: bookStyle, in: context) else { continue }
                let from = max(0, start - 1)
                let records = SegmentQuery.segments(book: book, style: bookStyle, from: from, limit: start - from + depth, in: context)
                group.append((book: book, style: bookStyle, start: start, records: records))
                if group.count >= 25 {
                    hand(group, last: false)
                    group = []
                }
            }
            hand(group, last: true)
        }
    }

    /// Reads posts in a context of its own, off the main thread. The text of each post is
    /// taken out of the book text here too (`SegmentRecord.init`).
    private static func read(container: ModelContainer, ordinal: Int, style: PostStyle, from index: Int, limit: Int) -> [SegmentRecord] {
        let context = ModelContext(container)
        let lower = SegmentKey.make(ordinal: ordinal, style: style, value: index)
        let upper = SegmentKey.upperBound(ordinal: ordinal, style: style)
        var descriptor = FetchDescriptor<Segment>(
            predicate: #Predicate { $0.indexKey >= lower && $0.indexKey < upper },
            sortBy: [SortDescriptor(\.indexKey)]
        )
        descriptor.fetchLimit = limit
        return ((try? context.fetch(descriptor)) ?? []).map(SegmentRecord.init)
    }
}
