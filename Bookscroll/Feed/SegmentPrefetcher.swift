import Foundation
import SwiftData

/// One book mode: keeps the next posts of the book in memory, so scrolling never waits for
/// the library.
///
/// The posts ahead are read in the background, in their own model context, with their text
/// already taken out of the compressed book text (`BookTextStore`). The feed then takes its
/// next posts from memory, on the main thread, without a fetch. When fewer than
/// `refillBelow` posts are left ahead, the next `ahead` posts are read.
///
/// Other modes, and any book that is not the focus, read from the library as before, so a
/// large library costs no memory here.
final class SegmentPrefetcher: SegmentSource {
    /// Posts read in one background batch.
    static let ahead = 300
    /// Fewer posts than this left ahead starts the next batch.
    static let refillBelow = 150
    /// Posts kept behind the place the feed reads, for scrolling back.
    static let keepBehind = 100

    private struct Key: Equatable {
        let bookID: UUID
        let ordinal: Int
        let style: PostStyle
    }

    private let store: LibraryStore
    private let container: ModelContainer
    private let queue = DispatchQueue(label: "Bookscroll.SegmentPrefetcher", qos: .userInitiated)

    /// The book whose posts are kept ahead; nil outside One book mode.
    private(set) var focusID: UUID?
    private var key: Key?
    private var records: [Int: SegmentRecord] = [:]
    /// The end of the furthest request, so a look back (an earlier post, a chapter check)
    /// does not start a batch behind the reader.
    private var frontier = 0
    private var loading = false
    /// Changes when the cache is cleared, so a batch for an old book or style is dropped.
    private var generation = 0

    /// Called on the main thread with the posts of each background batch.
    var onPrefetched: (([SegmentRecord]) -> Void)?
    /// Requests answered from memory, and requests that needed the library (tests, logs).
    private(set) var hits = 0
    private(set) var misses = 0

    init(store: LibraryStore) {
        self.store = store
        self.container = store.context.container
    }

    /// Sets the book to keep ahead. Another book (or nil) clears what is kept.
    func focus(on bookID: UUID?) {
        guard bookID != focusID else { return }
        focusID = bookID
        clear()
    }

    func clear() {
        generation += 1
        key = nil
        records = [:]
        frontier = 0
        loading = false
    }

    /// True while a background batch is being read.
    var isLoading: Bool { loading }

    /// Posts kept in memory now.
    var keptCount: Int { records.count }

    // MARK: SegmentSource

    func segments(book: FeedBook, style: PostStyle, from index: Int, limit: Int) -> [SegmentRecord] {
        guard book.id == focusID, index >= 0, limit > 0 else {
            return store.segments(book: book, style: style, from: index, limit: limit)
        }
        let current = Key(bookID: book.id, ordinal: book.ordinal, style: style)
        if current != key {
            clear()
            key = current
        }
        var result: [SegmentRecord] = []
        var next = index
        while result.count < limit, let record = records[next] {
            result.append(record)
            next += 1
        }
        if result.count < limit {
            misses += 1
            let rest = store.segments(book: book, style: style, from: next, limit: limit - result.count)
            for record in rest { records[record.index] = record }
            result += rest
        } else {
            hits += 1
        }
        let end = (result.last?.index ?? index - 1) + 1
        let readsAhead = end >= frontier - Self.keepBehind
        if readsAhead {
            frontier = max(frontier, end)
            trim(keepingFrom: index - Self.keepBehind)
            prefetch(after: end, book: book, style: style)
        }
        return result
    }

    func indexContaining(offset: Int, book: FeedBook, style: PostStyle) -> Int? {
        store.indexContaining(offset: offset, book: book, style: style)
    }

    // MARK: Background

    private func trim(keepingFrom lowest: Int) {
        guard records.count > Self.ahead * 3 else { return }
        let highest = frontier + Self.ahead * 2
        records = records.filter { $0.key >= lowest && $0.key < highest }
    }

    private func prefetch(after end: Int, book: FeedBook, style: PostStyle) {
        guard !loading else { return }
        var first = end
        while records[first] != nil { first += 1 }
        let total = book.segmentCount(style)
        guard first < total, first - end < Self.refillBelow else { return }
        loading = true
        let generation = generation
        let container = container
        let ordinal = book.ordinal
        let count = min(Self.ahead, total - first)
        queue.async { [weak self] in
            let batch = Self.read(container: container, ordinal: ordinal, style: style, from: first, limit: count)
            DispatchQueue.main.async {
                guard let self, self.generation == generation else { return }
                self.loading = false
                for record in batch where self.records[record.index] == nil {
                    self.records[record.index] = record
                }
                self.onPrefetched?(batch)
            }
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
