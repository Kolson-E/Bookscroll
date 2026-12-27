import Foundation
import SQLite3

/// Gives the space of deleted books back to the phone. SQLite keeps a deleted book's pages in
/// the library file to reuse them, so without this the file never shrinks.
///
/// The library file is switched once to incremental vacuum, which lets SQLite return free
/// pages at the end of the file while the library is open. The switch needs a full rewrite of
/// the file (VACUUM), done before the library opens, at the first launch after a deletion.
/// From then on each deletion returns its pages at once. Compaction only moves pages inside
/// the file and returns empty ones; no row changes, so it cannot alter a book.
enum LibraryCompactor {
    /// Set when a deletion freed space that only a full rewrite can return.
    static let pendingKey = "libraryCompactionPending"

    /// Before the library opens: the one-time switch to incremental vacuum, when a deletion
    /// asked for it. Safe to call on every launch; it does nothing otherwise. It tries once: a
    /// rewrite that fails, or that iOS stops because the launch takes too long, does not hold up
    /// each launch after it. The next deletion asks again.
    static func compactBeforeOpening(storeURL: URL, defaults: UserDefaults = .standard) {
        guard defaults.bool(forKey: pendingKey), FileManager.default.fileExists(atPath: storeURL.path) else { return }
        defaults.set(false, forKey: pendingKey)
        guard let db = open(storeURL) else { return }
        defer { sqlite3_close(db) }
        if integer(db, "PRAGMA auto_vacuum") != 2 {
            _ = execute(db, "PRAGMA wal_checkpoint(TRUNCATE)")
            _ = execute(db, "PRAGMA auto_vacuum=INCREMENTAL")
            guard execute(db, "VACUUM") else { return }
        } else {
            _ = execute(db, "PRAGMA incremental_vacuum")
        }
        _ = execute(db, "PRAGMA wal_checkpoint(TRUNCATE)")
    }

    /// After a deletion, with the library open: returns the freed pages now when the file
    /// allows it, else asks for the switch at the next launch. Returns the bytes given back.
    @discardableResult
    static func releaseFreePages(storeURL: URL, defaults: UserDefaults = .standard) -> Int64 {
        guard FileManager.default.fileExists(atPath: storeURL.path), let db = open(storeURL) else { return 0 }
        defer { sqlite3_close(db) }
        let pageSize = Int64(integer(db, "PRAGMA page_size") ?? 4096)
        let free = Int64(integer(db, "PRAGMA freelist_count") ?? 0)
        guard free > 0 else { return 0 }
        guard integer(db, "PRAGMA auto_vacuum") == 2 else {
            defaults.set(true, forKey: pendingKey)
            return 0
        }
        guard execute(db, "PRAGMA incremental_vacuum") else {
            defaults.set(true, forKey: pendingKey)
            return 0
        }
        _ = execute(db, "PRAGMA wal_checkpoint(PASSIVE)")
        let left = Int64(integer(db, "PRAGMA freelist_count") ?? 0)
        return max(0, free - left) * pageSize
    }

    private static func open(_ url: URL) -> OpaquePointer? {
        var db: OpaquePointer?
        guard sqlite3_open_v2(url.path, &db, SQLITE_OPEN_READWRITE | SQLITE_OPEN_FULLMUTEX, nil) == SQLITE_OK else {
            sqlite3_close(db)
            return nil
        }
        // The library's own connection may be writing: wait for it rather than fail.
        sqlite3_busy_timeout(db, 5000)
        return db
    }

    private static func execute(_ db: OpaquePointer, _ sql: String) -> Bool {
        var statement: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &statement, nil) == SQLITE_OK else { return false }
        defer { sqlite3_finalize(statement) }
        var result = sqlite3_step(statement)
        // PRAGMA incremental_vacuum and wal_checkpoint return rows; step through them.
        while result == SQLITE_ROW { result = sqlite3_step(statement) }
        return result == SQLITE_DONE
    }

    private static func integer(_ db: OpaquePointer, _ sql: String) -> Int? {
        var statement: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &statement, nil) == SQLITE_OK else { return nil }
        defer { sqlite3_finalize(statement) }
        guard sqlite3_step(statement) == SQLITE_ROW else { return nil }
        return Int(sqlite3_column_int64(statement, 0))
    }
}
