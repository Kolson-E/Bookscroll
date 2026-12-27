import Foundation
import SQLite3
import SwiftData

/// Full-text index of every book's paragraphs, in its own SQLite file beside the library.
/// SwiftData has no full-text search; this index answers "where does this word appear"
/// without loading segments. It can always be rebuilt from the library (`indexMissingBooks`).
///
/// With SQLite 3.43 or later (iOS 18) the index is contentless: it holds only the word list
/// (which words occur in which paragraphs), not a copy of the text. Each entry's row id is
/// the paragraph's segment key (book ordinal and paragraph index), and the line shown under a
/// result is made from the book's own text (`SearchSnippet`). Older SQLite keeps the text in
/// the index, as before, and makes the line itself.
final class SearchIndex: @unchecked Sendable {
    struct Hit: Equatable, Sendable {
        let bookID: UUID
        /// Paragraph index (Paragraphs style).
        let index: Int
        /// Text around the match, with matched words wrapped in `markStart` / `markEnd`.
        /// Empty in a contentless index: the caller makes it from the paragraph's text.
        let snippet: String
    }

    static let markStart: Character = "\u{E000}"
    static let markEnd: Character = "\u{E001}"

    private var db: OpaquePointer?
    private let lock = NSLock()
    /// FTS5 when the system SQLite has it, otherwise FTS4.
    private(set) var usesFTS5 = true
    /// True when the index holds only the word list, not the text (SQLite 3.43+).
    private(set) var isContentless = false
    /// The index file; nil for an index in memory.
    private(set) var fileURL: URL?

    /// SQLite 3.43 added deleting from a contentless index (`contentless_delete`).
    static var supportsContentless: Bool { sqlite3_libversion_number() >= 3_043_000 }

    /// The index file. A contentless index has its own file name, so an older index file is
    /// never opened with the new layout; the older file is deleted (`removeOlderFiles`).
    static var defaultURL: URL {
        URL.applicationSupportDirectory.appendingPathComponent(supportsContentless ? contentlessFileName : legacyFileName)
    }

    /// Version 2 indexes Japanese and Chinese character by character: a new file name makes
    /// the index rebuild from the library once.
    private static let contentlessFileName = "SearchWords2.sqlite"
    private static let legacyFileName = "Search2.sqlite"

    /// Deletes index files of older versions, and of the layout that held the text once the
    /// contentless index is in use. The index is rebuilt from the library, so nothing is lost.
    static func removeOlderFiles(in folder: URL = .applicationSupportDirectory) {
        var names = ["Search.sqlite", "SearchWords.sqlite"]
        if supportsContentless { names.append(legacyFileName) }
        for name in names {
            for suffix in ["", "-wal", "-shm"] {
                try? FileManager.default.removeItem(at: folder.appendingPathComponent(name + suffix))
            }
        }
    }

    /// Opens or creates the index file at `url`. The file is excluded from device backups:
    /// it is rebuilt from the library.
    convenience init(url: URL, contentless: Bool = SearchIndex.supportsContentless) throws {
        try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try self.init(path: url.path, contentless: contentless)
        self.fileURL = url
        var fileURL = url
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        try? fileURL.setResourceValues(values)
    }

    /// The index at `url`. A file that does not open (damaged) is deleted and made again: it is
    /// filled from the library (`indexMissingBooks`), so nothing is lost but time.
    static func openOrRebuild(url: URL, contentless: Bool = SearchIndex.supportsContentless) throws -> SearchIndex {
        do {
            return try SearchIndex(url: url, contentless: contentless)
        } catch {
            for suffix in ["", "-wal", "-shm"] {
                try? FileManager.default.removeItem(atPath: url.path + suffix)
            }
            return try SearchIndex(url: url, contentless: contentless)
        }
    }

    /// An index that lives only in memory (tests, UI tests).
    static func inMemory(contentless: Bool = SearchIndex.supportsContentless) throws -> SearchIndex {
        try SearchIndex(path: ":memory:", contentless: contentless)
    }

    private init(path: String, contentless: Bool) throws {
        let flags = SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE | SQLITE_OPEN_FULLMUTEX
        guard sqlite3_open_v2(path, &db, flags, nil) == SQLITE_OK else {
            let message = db.map { String(cString: sqlite3_errmsg($0)) } ?? "unknown error"
            sqlite3_close(db)
            db = nil
            throw SearchIndexError.sqlite(message)
        }
        sqlite3_busy_timeout(db, 5000)
        // Pages freed by a deleted book can be given back to the phone (`compact`). This takes
        // effect only in a new file, before its first table.
        try execute("PRAGMA auto_vacuum=INCREMENTAL")
        try execute("PRAGMA journal_mode=WAL")
        if contentless && Self.supportsContentless {
            isContentless = true
            try execute("CREATE TABLE IF NOT EXISTS books (book TEXT PRIMARY KEY, ordinal INTEGER NOT NULL, complete INTEGER NOT NULL DEFAULT 0)")
            try execute("CREATE VIRTUAL TABLE IF NOT EXISTS words USING fts5(body, content='', contentless_delete=1, tokenize = 'unicode61 remove_diacritics 2')")
            try execute("CREATE INDEX IF NOT EXISTS books_ordinal ON books (ordinal)")
            return
        }
        try execute("CREATE TABLE IF NOT EXISTS indexed_books (book TEXT PRIMARY KEY)")
        do {
            try execute("CREATE VIRTUAL TABLE IF NOT EXISTS paragraphs USING fts5(book UNINDEXED, idx UNINDEXED, body, tokenize = 'unicode61 remove_diacritics 2')")
        } catch {
            usesFTS5 = false
            try execute("CREATE VIRTUAL TABLE IF NOT EXISTS paragraphs USING fts4(book, idx, body, notindexed=book, notindexed=idx, tokenize=unicode61)")
        }
    }

    deinit {
        sqlite3_close(db)
    }

    /// Row ids of one book's paragraphs in a contentless index.
    private static func rowRange(ordinal: Int) -> (lower: Int64, upper: Int64) {
        (SegmentKey.lowerBound(ordinal: ordinal, style: .paragraph), SegmentKey.upperBound(ordinal: ordinal, style: .paragraph) - 1)
    }

    // MARK: Writing

    /// Replaces the index entries of one book.
    func add(bookID: UUID, ordinal: Int, paragraphs: [SegmentRecord]) throws {
        try addBatch(bookID: bookID, ordinal: ordinal, paragraphs: paragraphs, first: true, last: true)
    }

    /// Adds paragraphs in parts. `first` clears the book's old entries; `last` marks it indexed.
    func addBatch(bookID: UUID, ordinal: Int, paragraphs: [SegmentRecord], first: Bool, last: Bool) throws {
        lock.lock()
        defer { lock.unlock() }
        try execute("BEGIN IMMEDIATE")
        do {
            let book = bookID.uuidString
            if isContentless {
                if first {
                    try deleteEntries(book: book)
                    try run("INSERT OR REPLACE INTO books (book, ordinal, complete) VALUES (?, ?, 0)", [.text(book), .int(ordinal)])
                }
                let statement = try prepare("INSERT OR REPLACE INTO words (rowid, body) VALUES (?, ?)")
                defer { sqlite3_finalize(statement) }
                for paragraph in paragraphs where paragraph.style == .paragraph {
                    sqlite3_reset(statement)
                    let key = SegmentKey.make(ordinal: ordinal, style: .paragraph, value: paragraph.index)
                    bind(statement, [.int64(key), .text(SearchText.indexable(paragraph.text))])
                    guard sqlite3_step(statement) == SQLITE_DONE else { throw lastError() }
                }
                if last {
                    try run("UPDATE books SET complete = 1 WHERE book = ?", [.text(book)])
                }
            } else {
                if first {
                    try run("DELETE FROM paragraphs WHERE book = ?", [.text(book)])
                    try run("DELETE FROM indexed_books WHERE book = ?", [.text(book)])
                }
                let statement = try prepare("INSERT INTO paragraphs (book, idx, body) VALUES (?, ?, ?)")
                defer { sqlite3_finalize(statement) }
                for paragraph in paragraphs where paragraph.style == .paragraph {
                    sqlite3_reset(statement)
                    bind(statement, [.text(book), .int(paragraph.index), .text(SearchText.indexable(paragraph.text))])
                    guard sqlite3_step(statement) == SQLITE_DONE else { throw lastError() }
                }
                if last {
                    try run("INSERT OR REPLACE INTO indexed_books (book) VALUES (?)", [.text(book)])
                }
            }
            try execute("COMMIT")
        } catch {
            try? execute("ROLLBACK")
            throw error
        }
    }

    /// Contentless index: removes a book's words and its row. Call inside a transaction.
    private func deleteEntries(book: String) throws {
        guard let ordinal = ordinal(book: book) else { return }
        let range = Self.rowRange(ordinal: ordinal)
        try run("DELETE FROM words WHERE rowid BETWEEN ? AND ?", [.int64(range.lower), .int64(range.upper)])
        try run("DELETE FROM books WHERE book = ?", [.text(book)])
    }

    private func ordinal(book: String) -> Int? {
        guard let statement = try? prepare("SELECT ordinal FROM books WHERE book = ?") else { return nil }
        defer { sqlite3_finalize(statement) }
        bind(statement, [.text(book)])
        guard sqlite3_step(statement) == SQLITE_ROW else { return nil }
        return Int(sqlite3_column_int64(statement, 0))
    }

    func remove(bookID: UUID) throws {
        lock.lock()
        defer { lock.unlock() }
        try execute("BEGIN IMMEDIATE")
        do {
            if isContentless {
                try deleteEntries(book: bookID.uuidString)
            } else {
                try run("DELETE FROM paragraphs WHERE book = ?", [.text(bookID.uuidString)])
                try run("DELETE FROM indexed_books WHERE book = ?", [.text(bookID.uuidString)])
            }
            try execute("COMMIT")
        } catch {
            try? execute("ROLLBACK")
            throw error
        }
    }

    /// Gives the space of removed books back to the phone: merges the index's parts (dropping
    /// deleted entries) and returns free pages to the file system.
    func compact() {
        lock.lock()
        defer { lock.unlock() }
        let table = isContentless ? "words" : "paragraphs"
        if usesFTS5 { try? execute("INSERT INTO \(table)(\(table)) VALUES('optimize')") }
        try? execute("PRAGMA incremental_vacuum")
        try? execute("PRAGMA wal_checkpoint(TRUNCATE)")
    }

    func indexedBookIDs() -> Set<UUID> {
        lock.lock()
        defer { lock.unlock() }
        let sql = isContentless ? "SELECT book FROM books WHERE complete = 1" : "SELECT book FROM indexed_books"
        guard let statement = try? prepare(sql) else { return [] }
        defer { sqlite3_finalize(statement) }
        var result = Set<UUID>()
        while sqlite3_step(statement) == SQLITE_ROW {
            if let text = sqlite3_column_text(statement, 0), let id = UUID(uuidString: String(cString: text)) {
                result.insert(id)
            }
        }
        return result
    }

    /// Number of paragraphs held for a book.
    func entryCount(bookID: UUID) -> Int {
        lock.lock()
        defer { lock.unlock() }
        let statement: OpaquePointer?
        if isContentless {
            guard let ordinal = ordinal(book: bookID.uuidString),
                  let prepared = try? prepare("SELECT count(*) FROM words WHERE rowid BETWEEN ? AND ?") else { return 0 }
            let range = Self.rowRange(ordinal: ordinal)
            bind(prepared, [.int64(range.lower), .int64(range.upper)])
            statement = prepared
        } else {
            guard let prepared = try? prepare("SELECT count(*) FROM paragraphs WHERE book = ?") else { return 0 }
            bind(prepared, [.text(bookID.uuidString)])
            statement = prepared
        }
        defer { sqlite3_finalize(statement) }
        guard sqlite3_step(statement) == SQLITE_ROW else { return 0 }
        return Int(sqlite3_column_int64(statement, 0))
    }

    // MARK: Searching

    /// Turns what the user typed into a safe match expression: words only, lowercased (so
    /// AND, OR, NOT and NEAR are never operators), the last word as a prefix. Japanese and
    /// Chinese characters are indexed one by one, so a run of them is a phrase: its
    /// characters next to each other ("東京" finds 東京, not 東 and 京 apart).
    static func matchExpression(for query: String) -> String? {
        let tokens = SearchText.indexable(query.lowercased())
            .components(separatedBy: CharacterSet.alphanumerics.inverted)
            .filter { !$0.isEmpty }
        var parts: [String] = []
        var run: [String] = []
        var lastIsWord = false
        func flushRun() {
            guard !run.isEmpty else { return }
            parts.append("\"" + run.joined(separator: " ") + "\"")
            run = []
        }
        for token in tokens {
            if SearchText.isCharacterToken(token) {
                run.append(token)
                lastIsWord = false
            } else {
                flushRun()
                parts.append(token)
                lastIsWord = true
            }
        }
        flushRun()
        guard !parts.isEmpty else { return nil }
        return parts.joined(separator: " ") + (lastIsWord ? "*" : "")
    }

    /// Paragraphs that contain every word of `query` (the last word may be the start of a
    /// word). Best matches first with FTS5; book order with FTS4.
    func search(_ query: String, bookID: UUID? = nil, limit: Int = 50) -> [Hit] {
        guard let expression = Self.matchExpression(for: query), limit > 0 else { return [] }
        lock.lock()
        defer { lock.unlock() }
        if isContentless { return contentlessSearch(expression, bookID: bookID, limit: limit) }
        let start = String(Self.markStart)
        let end = String(Self.markEnd)
        let snippet = usesFTS5
            ? "snippet(paragraphs, 2, '\(start)', '\(end)', '\u{2026}', 16)"
            : "snippet(paragraphs, '\(start)', '\(end)', '\u{2026}', 2, 16)"
        var sql = "SELECT book, idx, \(snippet) FROM paragraphs WHERE paragraphs MATCH ?"
        var values: [Value] = [.text(expression)]
        if let bookID {
            sql += " AND book = ?"
            values.append(.text(bookID.uuidString))
        }
        sql += usesFTS5 ? " ORDER BY rank" : " ORDER BY book, CAST(idx AS INTEGER)"
        sql += " LIMIT \(limit)"
        guard let statement = try? prepare(sql) else { return [] }
        defer { sqlite3_finalize(statement) }
        bind(statement, values)
        var hits: [Hit] = []
        while sqlite3_step(statement) == SQLITE_ROW {
            guard let bookText = sqlite3_column_text(statement, 0),
                  let id = UUID(uuidString: String(cString: bookText)) else { continue }
            let index = Int(sqlite3_column_int64(statement, 1))
            let text = sqlite3_column_text(statement, 2).map { String(cString: $0) } ?? ""
            hits.append(Hit(bookID: id, index: index, snippet: SearchText.unspaced(text)))
        }
        return hits
    }

    /// Best matches first. The row id gives the book (through its ordinal) and the paragraph.
    private func contentlessSearch(_ expression: String, bookID: UUID?, limit: Int) -> [Hit] {
        var sql = "SELECT words.rowid, books.book FROM words JOIN books ON books.ordinal = (words.rowid >> 33) WHERE words MATCH ?"
        var values: [Value] = [.text(expression)]
        if let bookID {
            guard let ordinal = ordinal(book: bookID.uuidString) else { return [] }
            let range = Self.rowRange(ordinal: ordinal)
            sql += " AND words.rowid BETWEEN ? AND ?"
            values += [.int64(range.lower), .int64(range.upper)]
        }
        sql += " ORDER BY rank LIMIT \(limit)"
        guard let statement = try? prepare(sql) else { return [] }
        defer { sqlite3_finalize(statement) }
        bind(statement, values)
        var hits: [Hit] = []
        while sqlite3_step(statement) == SQLITE_ROW {
            guard let bookText = sqlite3_column_text(statement, 1),
                  let id = UUID(uuidString: String(cString: bookText)) else { continue }
            let key = sqlite3_column_int64(statement, 0)
            hits.append(Hit(bookID: id, index: Int(key & (SegmentKey.valueLimit - 1)), snippet: ""))
        }
        return hits
    }

    // MARK: Rebuilding

    /// Indexes every book in the library that the index does not hold yet (libraries from
    /// before the index existed, or an index file that was lost), and drops entries of books
    /// that are gone. Reads segments in bounded batches. A book that fails does not stop the
    /// others; it is tried again at the next run. Throws the first failure at the end.
    func indexMissingBooks(container: ModelContainer, batchSize: Int = 2000) throws {
        let context = ModelContext(container)
        let books = try context.fetch(FetchDescriptor<Book>(predicate: #Predicate { $0.deletionPending == false }))
        let indexed = indexedBookIDs()
        let current = Set(books.map(\.id))
        let stale = indexed.subtracting(current)
        for id in stale {
            try remove(bookID: id)
        }
        if !stale.isEmpty { compact() }
        var failure: Error?
        for book in books where !indexed.contains(book.id) {
            do {
                try index(FeedBook(book), in: context, batchSize: batchSize)
            } catch {
                failure = failure ?? error
            }
        }
        if let failure { throw failure }
    }

    private func index(_ book: FeedBook, in context: ModelContext, batchSize: Int) throws {
        var next = 0
        var first = true
        repeat {
            let lower = SegmentKey.make(ordinal: book.ordinal, style: .paragraph, value: next)
            let upper = SegmentKey.upperBound(ordinal: book.ordinal, style: .paragraph)
            var descriptor = FetchDescriptor<Segment>(
                predicate: #Predicate { $0.indexKey >= lower && $0.indexKey < upper },
                sortBy: [SortDescriptor(\.indexKey)]
            )
            descriptor.fetchLimit = batchSize
            let batch = try context.fetch(descriptor).map(SegmentRecord.init)
            // Words of a book whose text is missing: not indexed as empty, so the book is
            // indexed once its text is back.
            if !batch.isEmpty, batch.allSatisfy(\.text.isEmpty) { throw BookImportError.textMissing(book.title) }
            let isLast = batch.count < batchSize
            try addBatch(bookID: book.id, ordinal: book.ordinal, paragraphs: batch, first: first, last: isLast)
            first = false
            next = (batch.last?.index ?? next) + 1
            if isLast { break }
        } while true
    }

    // MARK: SQLite helpers

    private enum Value {
        case text(String)
        case int(Int)
        case int64(Int64)
    }

    private func execute(_ sql: String) throws {
        guard sqlite3_exec(db, sql, nil, nil, nil) == SQLITE_OK else { throw lastError() }
    }

    private func prepare(_ sql: String) throws -> OpaquePointer? {
        var statement: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &statement, nil) == SQLITE_OK else { throw lastError() }
        return statement
    }

    private func run(_ sql: String, _ values: [Value]) throws {
        let statement = try prepare(sql)
        defer { sqlite3_finalize(statement) }
        bind(statement, values)
        guard sqlite3_step(statement) == SQLITE_DONE else { throw lastError() }
    }

    private static let transient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)

    private func bind(_ statement: OpaquePointer?, _ values: [Value]) {
        for (offset, value) in values.enumerated() {
            let position = Int32(offset + 1)
            switch value {
            case let .text(text):
                sqlite3_bind_text(statement, position, text, -1, Self.transient)
            case let .int(number):
                sqlite3_bind_int64(statement, position, Int64(number))
            case let .int64(number):
                sqlite3_bind_int64(statement, position, number)
            }
        }
    }

    private func lastError() -> SearchIndexError {
        .sqlite(db.map { String(cString: sqlite3_errmsg($0)) } ?? "unknown error")
    }
}

enum SearchIndexError: Error, Equatable {
    case sqlite(String)
}

/// Japanese and Chinese have no spaces between words, so the index holds their text one
/// character per word.
enum SearchText {
    /// The text as the index reads it: a space on each side of every Japanese or Chinese
    /// character.
    static func indexable(_ text: String) -> String {
        guard text.unicodeScalars.contains(where: TextUtils.isCJK) else { return text }
        var output = String.UnicodeScalarView()
        for scalar in text.unicodeScalars {
            if TextUtils.isCJK(scalar) {
                output.append(" ")
                output.append(scalar)
                output.append(" ")
            } else {
                output.append(scalar)
            }
        }
        return String(output)
    }

    /// One Japanese or Chinese character.
    static func isCharacterToken(_ token: String) -> Bool {
        let scalars = token.unicodeScalars
        return scalars.count == 1 && scalars.first.map(TextUtils.isCJK) == true
    }

    /// Removes the spaces `indexable` put around Japanese and Chinese characters (in a snippet
    /// of the index's text).
    static func unspaced(_ text: String) -> String {
        guard text.unicodeScalars.contains(where: TextUtils.isCJK) else { return text }
        let scalars = Array(text.unicodeScalars)
        var output = String.UnicodeScalarView()
        for (offset, scalar) in scalars.enumerated() {
            if scalar == " " {
                let before = scalars[..<offset].last { $0 != " " && !SearchText.isMark($0) }
                let after = scalars[(offset + 1)...].first { $0 != " " && !SearchText.isMark($0) }
                if before.map(TextUtils.isCJK) == true || after.map(TextUtils.isCJK) == true { continue }
            }
            output.append(scalar)
        }
        return String(output)
    }

    /// The marks the snippet puts around a matched word.
    private static func isMark(_ scalar: Unicode.Scalar) -> Bool {
        scalar == SearchIndex.markStart.unicodeScalars.first || scalar == SearchIndex.markEnd.unicodeScalars.first
    }
}
