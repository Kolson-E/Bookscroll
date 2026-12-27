/// How much work the lists do, for the tests (`OpeningCostTests`): a count is the same on every
/// machine, a time is not. Each count is one addition, so release builds keep them.
@MainActor
enum WorkCount {
    /// Rows of the reading list that were made.
    static var readingListRows = 0
    static func countReadingListRow() { readingListRows += 1 }
    /// Times a sheet sorted the library (`SortedLibrary`).
    static var librarySorts = 0
}
