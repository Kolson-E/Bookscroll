import Foundation
import SwiftData

/// The segment reads, for any model context: the main context (`LibraryStore`) or a context
/// of its own off the main thread (`LibraryReader`). Every query uses the indexed segment keys
/// and a fetch limit.
enum SegmentQuery {
    /// Segment reads made on the main thread. The tests check that scrolling the feed, the
    /// Saved tab, search and the reader make none (`MainThreadWorkTests`), so a change that
    /// moves a read back onto the main thread fails CI.
    static var mainThreadReads = 0

    private static func countRead() {
        if Thread.isMainThread { mainThreadReads += 1 }
    }

    /// Up to `limit` segments of a book and style, starting at `index`, in order.
    static func segments(book: FeedBook, style: PostStyle, from index: Int, limit: Int, in context: ModelContext) -> [SegmentRecord] {
        guard index >= 0, limit > 0 else { return [] }
        countRead()
        let lower = SegmentKey.make(ordinal: book.ordinal, style: style, value: index)
        let upper = SegmentKey.upperBound(ordinal: book.ordinal, style: style)
        var descriptor = FetchDescriptor<Segment>(
            predicate: #Predicate { $0.indexKey >= lower && $0.indexKey < upper },
            sortBy: [SortDescriptor(\.indexKey)]
        )
        descriptor.fetchLimit = limit
        return ((try? context.fetch(descriptor)) ?? []).map(SegmentRecord.init)
    }

    /// The segments with these keys (`Segment.indexKey`), in one read.
    static func segments(at keys: [Int64], in context: ModelContext) -> [Int64: SegmentRecord] {
        guard !keys.isEmpty else { return [:] }
        countRead()
        let descriptor = FetchDescriptor<Segment>(predicate: #Predicate { keys.contains($0.indexKey) })
        let found = (try? context.fetch(descriptor)) ?? []
        return Dictionary(found.map { ($0.indexKey, SegmentRecord($0)) }, uniquingKeysWith: { first, _ in first })
    }

    /// Segments before `index` (exclusive), oldest first.
    static func segments(book: FeedBook, style: PostStyle, before index: Int, limit: Int, in context: ModelContext) -> [SegmentRecord] {
        guard index > 0, limit > 0 else { return [] }
        countRead()
        let lower = SegmentKey.lowerBound(ordinal: book.ordinal, style: style)
        let upper = SegmentKey.make(ordinal: book.ordinal, style: style, value: index)
        var descriptor = FetchDescriptor<Segment>(
            predicate: #Predicate { $0.indexKey >= lower && $0.indexKey < upper },
            sortBy: [SortDescriptor(\.indexKey, order: .reverse)]
        )
        descriptor.fetchLimit = limit
        return ((try? context.fetch(descriptor)) ?? []).map(SegmentRecord.init).reversed()
    }

    /// Index of the segment whose range contains `offset`.
    static func indexContaining(offset: Int, book: FeedBook, style: PostStyle, in context: ModelContext) -> Int? {
        countRead()
        let lower = SegmentKey.lowerBound(ordinal: book.ordinal, style: style)
        let target = SegmentKey.make(ordinal: book.ordinal, style: style, value: max(0, offset))
        var descriptor = FetchDescriptor<Segment>(
            predicate: #Predicate { $0.offsetKey >= lower && $0.offsetKey <= target },
            sortBy: [SortDescriptor(\.offsetKey, order: .reverse)]
        )
        descriptor.fetchLimit = 1
        return (try? context.fetch(descriptor).first)?.index
    }

    /// Segments whose ranges overlap `start..<end`, in order. Only those rows are read (and
    /// their text taken out of the book text), not a fixed number after the first.
    static func segmentsOverlapping(start: Int, end: Int, book: FeedBook, style: PostStyle, limit: Int = 64, in context: ModelContext) -> [SegmentRecord] {
        guard let first = indexContaining(offset: start, book: book, style: style, in: context), limit > 0 else { return [] }
        let lower = SegmentKey.make(ordinal: book.ordinal, style: style, value: first)
        let upper = SegmentKey.upperBound(ordinal: book.ordinal, style: style)
        var descriptor = FetchDescriptor<Segment>(
            predicate: #Predicate { $0.indexKey >= lower && $0.indexKey < upper && $0.charStart < end },
            sortBy: [SortDescriptor(\.indexKey)]
        )
        descriptor.fetchLimit = limit
        return ((try? context.fetch(descriptor)) ?? []).map(SegmentRecord.init)
            .filter { $0.charStart < end && start < $0.charEnd }
    }
}

/// Reads the library off the main thread. Each read makes a model context of its own, so it
/// is safe on any thread; the results are plain values. The text of each segment is taken out
/// of the book text in the same place (`SegmentRecord.init`), so the main thread gets posts
/// that are ready to draw.
struct LibraryReader: Sendable {
    let container: ModelContainer

    func context() -> ModelContext {
        let context = ModelContext(container)
        context.autosaveEnabled = false
        return context
    }

    /// Books in the library, newest first, without books being deleted.
    func feedBooks(in context: ModelContext) -> [FeedBook] {
        let descriptor = FetchDescriptor<Book>(
            predicate: #Predicate { $0.deletionPending == false },
            sortBy: [SortDescriptor(\.addedAt, order: .reverse)]
        )
        return ((try? context.fetch(descriptor)) ?? []).map(FeedBook.init)
    }

    /// Runs `work` on a background queue with a new context and returns its result.
    func run<T: Sendable>(priority: TaskPriority = .userInitiated, _ work: @escaping @Sendable (ModelContext) -> T) async -> T {
        let reader = self
        return await Task.detached(priority: priority) {
            work(reader.context())
        }.value
    }
}
