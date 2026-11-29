import Foundation
import SwiftData

/// The lists the Saved tab, the Library search, the widgets and Spotlight show, built from
/// plain values and a model context. The app builds them off the main thread
/// (`LibraryReader`), so a long list of marks or many search results never holds up drawing;
/// the tests build them on the main context.
enum LibraryLists {
    /// Posts for the Saved tab, newest mark first, in `style`. With `color`, only bookmarks of
    /// that colour.
    static func savedPosts(
        marks: [MarkRecord], books: [UUID: FeedBook], filter: SavedFilter, style: PostStyle, color: MarkColor?, in context: ModelContext
    ) -> [FeedPost] {
        var seen = Set<String>()
        var result: [FeedPost] = []
        for mark in marks where mark.kind == filter.kind && (color == nil || mark.color == color) {
            guard let book = books[mark.bookID] else { continue }
            let segments = SegmentQuery.segmentsOverlapping(
                start: mark.charStart, end: mark.charEnd, book: book, style: book.effectiveStyle(style), in: context
            )
            for segment in segments {
                let post = FeedPost(segment: segment, book: book, showsThreadButton: true)
                if seen.insert(post.id).inserted {
                    result.append(post)
                }
            }
        }
        return result
    }

    /// Number of bookmarks of each colour (books being deleted are left out).
    static func bookmarkCounts(marks: [MarkRecord], bookIDs: Set<UUID>) -> [MarkColor: Int] {
        var counts: [MarkColor: Int] = [:]
        for mark in marks where mark.kind == .bookmark && bookIDs.contains(mark.bookID) {
            counts[mark.color, default: 0] += 1
        }
        return counts
    }

    /// Highlights, newest first, with the exact highlighted text. `limit` stops after that many.
    static func highlights(marks: [MarkRecord], books: [UUID: FeedBook], limit: Int = .max, in context: ModelContext) -> [HighlightItem] {
        var result: [HighlightItem] = []
        for mark in marks where mark.kind == .highlight {
            guard result.count < limit else { break }
            guard let book = books[mark.bookID] else { continue }
            let paragraphs = SegmentQuery.segmentsOverlapping(start: mark.charStart, end: mark.charEnd, book: book, style: .paragraph, in: context)
            let pieces = paragraphs.compactMap { paragraph -> String? in
                let text = paragraph.text as NSString
                let lower = max(mark.charStart, paragraph.charStart) - paragraph.charStart
                let upper = min(mark.charEnd, paragraph.textEnd) - paragraph.charStart
                guard lower < upper else { return nil }
                let piece = text.substring(with: NSRange(location: lower, length: upper - lower))
                    .trimmingCharacters(in: .whitespacesAndNewlines)
                return piece.isEmpty ? nil : piece
            }
            guard !pieces.isEmpty else { continue }
            result.append(HighlightItem(
                mark: mark,
                bookTitle: book.title,
                bookAuthor: book.author,
                chapter: paragraphs.first?.chapter ?? "",
                percent: TextUtils.percent(mark.charStart, of: book.totalCharacters),
                text: pieces.joined(separator: "\n\n")
            ))
        }
        return result
    }

    /// Library search: books whose title or author contain the words.
    static func matchingBooks(_ query: String, in books: [FeedBook]) -> [FeedBook] {
        books.filter { $0.title.localizedStandardContains(query) || $0.author.localizedStandardContains(query) }
    }

    /// Library search: paragraphs in any book that contain every word, best matches first.
    static func searchResults(_ query: String, index: SearchIndex?, books: [UUID: FeedBook], limit: Int = 50, in context: ModelContext) -> [TextSearchResult] {
        guard let index else { return [] }
        let hits = index.search(query, limit: limit)
        return hits.compactMap { hit in
            guard let book = books[hit.bookID],
                  let paragraph = SegmentQuery.segments(book: book, style: .paragraph, from: hit.index, limit: 1, in: context).first,
                  paragraph.index == hit.index else { return nil }
            return TextSearchResult(
                bookID: book.id,
                bookTitle: book.title,
                index: hit.index,
                charStart: paragraph.charStart,
                charEnd: paragraph.charEnd,
                chapter: paragraph.chapter,
                percent: TextUtils.percent(paragraph.charStart, of: book.totalCharacters),
                // A contentless index holds no text: the line comes from the paragraph itself.
                snippet: hit.snippet.isEmpty ? SearchSnippet.make(text: paragraph.text, query: query) : hit.snippet
            )
        }
    }

    /// The widgets' "up next": the text at the reader's place in the book.
    static func upNext(book: FeedBook, offset: Int, in context: ModelContext) -> String {
        let style: PostStyle = book.passagesOnly ? .passage : .paragraph
        return SegmentQuery.segmentsOverlapping(start: offset, end: offset + 1, book: book, style: style, limit: 1, in: context).first?.text ?? ""
    }
}
