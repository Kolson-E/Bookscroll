/// How much work the lists do, for the tests (`OpeningCostTests`): a count is the same on every
/// machine, a time is not. Each count is one addition, so release builds keep them.
enum WorkCount {
    /// Rows of the reading list that were made.
    static var readingListRows = 0
    /// Times the library was sorted (`LibraryArrangement.arrange`).
    static var arrangements = 0
}
