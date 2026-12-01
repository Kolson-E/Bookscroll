import Foundation
import Observation

/// A reading plan: books read one after another, in order, in one feed. When a book is
/// finished, the feed goes on with the next book of the plan, in the same timeline. A plan
/// is made from a folder whose files are numbered ("002 Plato's Apology", "003 Plato's
/// Republic"): the numbers give the order.
struct ReadingPlan: Codable, Identifiable, Equatable, Sendable {
    var id: UUID
    var name: String
    var bookIDs: [UUID]

    init(id: UUID = UUID(), name: String, bookIDs: [UUID] = []) {
        self.id = id
        self.name = name
        self.bookIDs = bookIDs
    }
}

/// Where a plan's reader is.
struct ReadingPlanProgress: Equatable, Sendable {
    /// The book the feed reads now: the first book of the plan, in the library, that is not
    /// finished. Nil when every book is finished (or none is in the library).
    var currentID: UUID?
    /// 1-based place of the current book among the plan's books in the library.
    var currentNumber: Int?
    /// The plan's books in the library.
    var count: Int
    var finished: Int
}

/// The reading plans, in the reader's order. A book can be in several plans, once in each.
/// Kept as JSON in UserDefaults, and in backups.
@MainActor
@Observable
final class ReadingPlanStore {
    static let key = "readingPlans"

    private(set) var plans: [ReadingPlan] = []
    @ObservationIgnored private let defaults: UserDefaults

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        plans = Self.decode(defaults.data(forKey: Self.key))
    }

    nonisolated static func decode(_ data: Data?) -> [ReadingPlan] {
        guard let data, let plans = try? JSONDecoder().decode([ReadingPlan].self, from: data) else { return [] }
        return plans.map(normalized)
    }

    func plan(id: UUID) -> ReadingPlan? {
        plans.first { $0.id == id }
    }

    /// Adds a plan at the end. An empty name becomes "Reading Plan". It may start with no
    /// books (an import fills it). Returns its id.
    @discardableResult
    func add(name: String, bookIDs: [UUID] = []) -> UUID {
        let plan = Self.normalized(ReadingPlan(name: Self.planName(name), bookIDs: bookIDs))
        save(plans + [plan])
        return plan.id
    }

    /// Makes the plan hold exactly `bookIDs`, in that order.
    func setBooks(_ bookIDs: [UUID], of planID: UUID) {
        change(planID) { $0.bookIDs = bookIDs }
    }

    func rename(_ planID: UUID, to name: String) {
        change(planID) { $0.name = Self.planName(name) }
    }

    func delete(_ planID: UUID) {
        save(plans.filter { $0.id != planID })
    }

    /// Reorders the plans, as `List.onMove` gives it.
    func move(fromOffsets source: IndexSet, toOffset destination: Int) {
        var all = plans
        all.move(fromOffsets: source, toOffset: destination)
        save(all)
    }

    /// Reorders the books of one plan, as `List.onMove` gives it.
    func moveBooks(in planID: UUID, fromOffsets source: IndexSet, toOffset destination: Int) {
        change(planID) { $0.bookIDs.move(fromOffsets: source, toOffset: destination) }
    }

    func remove(_ bookIDs: Set<UUID>, from planID: UUID) {
        change(planID) { $0.bookIDs.removeAll { bookIDs.contains($0) } }
    }

    /// Takes a deleted book out of every plan.
    func removeEverywhere(_ bookID: UUID) {
        guard plans.contains(where: { $0.bookIDs.contains(bookID) }) else { return }
        save(plans.map { plan in
            var copy = plan
            copy.bookIDs.removeAll { $0 == bookID }
            return copy
        })
    }

    /// Puts `new` in the place of `old` (a replaced file).
    func replaceEverywhere(_ old: UUID, with new: UUID) {
        guard plans.contains(where: { $0.bookIDs.contains(old) }) else { return }
        save(plans.map { plan in
            var copy = plan
            copy.bookIDs = plan.bookIDs.map { $0 == old ? new : $0 }
            return copy
        })
    }

    /// The current book and how far the reader is in the plan.
    nonisolated static func progress(of plan: ReadingPlan, finished: Set<UUID>, library: Set<UUID>) -> ReadingPlanProgress {
        let books = plan.bookIDs.filter { library.contains($0) }
        let index = books.firstIndex { !finished.contains($0) }
        return ReadingPlanProgress(
            currentID: index.map { books[$0] },
            currentNumber: index.map { $0 + 1 },
            count: books.count,
            finished: books.filter { finished.contains($0) }.count
        )
    }

    /// "Reading Plan" for an empty name.
    nonisolated static func planName(_ name: String) -> String {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? String(localized: "Reading Plan") : trimmed
    }

    // MARK: Private

    private func change(_ planID: UUID, _ edit: (inout ReadingPlan) -> Void) {
        guard plans.contains(where: { $0.id == planID }) else { return }
        save(plans.map { plan in
            guard plan.id == planID else { return plan }
            var copy = plan
            edit(&copy)
            return copy
        })
    }

    private func save(_ all: [ReadingPlan]) {
        let normalized = all.map(Self.normalized)
        guard normalized != plans else { return }
        plans = normalized
        if let data = try? JSONEncoder().encode(plans) {
            defaults.set(data, forKey: Self.key)
        }
    }

    /// Each book once, at its first place.
    nonisolated private static func normalized(_ plan: ReadingPlan) -> ReadingPlan {
        var seen = Set<UUID>()
        var copy = plan
        copy.bookIDs = plan.bookIDs.filter { seen.insert($0).inserted }
        return copy
    }
}
