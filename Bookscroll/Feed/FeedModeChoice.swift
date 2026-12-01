import Foundation

/// The feed's mode from the stored choices. A Focus filter's shelf comes first; a choice
/// that points at a book or shelf that is gone falls back to Mix.
enum FeedModeChoice {
    /// The books chosen with "Choose Books" in the feed menu, as comma-separated ids.
    static let chosenBooksKey = "feedBookIDs"
    /// The id of the chosen books in shelf mode. It is no real shelf's id.
    static let chosenBooksID = UUID(uuidString: "00000000-0000-0000-0000-0000B00C5E1F")!

    /// A library larger than this lists only some books under One book in the feed menu: a
    /// menu of every book takes about a second to open with 200 books.
    static let oneBookMenuLimit = 10

    /// The books listed under One book: every book in a small library; otherwise the current
    /// book, the books read most recently (half the list), then the newest. The rest are
    /// under "All Books…". `books` is in library order (newest first).
    static func oneBookChoices(_ books: [FeedBook], current: UUID?) -> [FeedBook] {
        let limit = oneBookMenuLimit
        guard books.count > limit + 2 else { return books }
        var chosen: [FeedBook] = []
        var ids: Set<UUID> = []
        func add(_ book: FeedBook) {
            guard chosen.count < limit, ids.insert(book.id).inserted else { return }
            chosen.append(book)
        }
        if let current, let book = books.first(where: { $0.id == current }) { add(book) }
        let recent = books.filter { $0.lastReadAt != nil }.sorted { $0.lastReadAt! > $1.lastReadAt! }
        for book in recent.prefix(limit / 2) { add(book) }
        for book in books { add(book) }
        return chosen
    }

    static func resolve(
        modeRaw: String,
        singleBookID: String,
        feedShelfID: String,
        focusShelfID: String,
        shelves: [ShelfRecord],
        chosenBookIDs: String = "",
        readingSets: [ReadingSet] = [],
        planID: String = "",
        plans: [ReadingPlan] = []
    ) -> FeedMode {
        if let id = UUID(uuidString: focusShelfID), let shelf = shelves.first(where: { $0.id == id }) {
            return .shelf(ShelfSelection(id: shelf.id, name: shelf.name, bookIDs: shelf.bookIDs))
        }
        if modeRaw == "single", let id = UUID(uuidString: singleBookID) {
            return .single(id)
        }
        if modeRaw == "shelf", let id = UUID(uuidString: feedShelfID), let shelf = shelves.first(where: { $0.id == id }) {
            return .shelf(ShelfSelection(id: shelf.id, name: shelf.name, bookIDs: shelf.bookIDs))
        }
        if modeRaw == "books" {
            let ids = bookIDs(from: chosenBookIDs)
            if ids.count == 1 { return .single(ids[0]) }
            if ids.count > 1 { return .shelf(chosenBooks(ids)) }
        }
        if modeRaw == readingListTag, !readingSets.isEmpty {
            return .readingList(readingList(readingSets))
        }
        if modeRaw == planTag, let id = UUID(uuidString: planID), let plan = plans.first(where: { $0.id == id }) {
            return .plan(selection(plan))
        }
        return .mix
    }

    /// The stored mode of a reading plan; `planIDKey` holds which plan.
    static let planTag = "plan"
    static let planIDKey = "feedPlanID"

    static func selection(_ plan: ReadingPlan) -> PlanSelection {
        PlanSelection(id: plan.id, name: plan.name, bookIDs: plan.bookIDs)
    }

    /// The stored mode of the reading list.
    static let readingListTag = "readingList"

    static func readingList(_ sets: [ReadingSet]) -> ReadingListSelection {
        ReadingListSelection(
            sets: sets.map(\.bookIDs),
            names: sets.map { ReadingListStore.displayName(of: $0, in: sets) }
        )
    }

    /// The chosen books as a shelf-mode selection, named by how many there are.
    static func chosenBooks(_ ids: [UUID]) -> ShelfSelection {
        ShelfSelection(id: chosenBooksID, name: String(localized: "\(ids.count) books"), bookIDs: ids)
    }

    /// Ids from storage, in order, without repeats or invalid entries.
    static func bookIDs(from storage: String) -> [UUID] {
        var seen = Set<UUID>()
        return storage.split(separator: ",").compactMap { UUID(uuidString: String($0)) }.filter { seen.insert($0).inserted }
    }

    static func storage(_ ids: [UUID]) -> String {
        ids.map(\.uuidString).joined(separator: ",")
    }
}
