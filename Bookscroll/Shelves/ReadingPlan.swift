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
    /// What the folder import that made the plan found and could not add. Nil for a plan
    /// made by hand, or when the reader cleared it.
    var importReport: PlanImportReport?

    init(id: UUID = UUID(), name: String, bookIDs: [UUID] = [], importReport: PlanImportReport? = nil) {
        self.id = id
        self.name = name
        self.bookIDs = bookIDs
        self.importReport = importReport
    }
}

/// A folder import into a plan that has not finished. It is saved at each step, so an import
/// cut short (Bookscroll closed, or iOS stopped it in the background) goes on at the next
/// launch, and no file is lost.
struct PlanImportJob: Codable, Equatable, Identifiable, Sendable {
    enum FileState: String, Codable, Sendable {
        case waiting, started, added, notAdded
    }

    struct File: Codable, Equatable, Sendable {
        /// The file's path in the picked folder, for the report.
        var name: String
        /// Index in `folders`; nil for a file picked by itself.
        var folder: Int?
        /// The path in the folder ("Volume 2/Republic.epub"), or the whole path of a file
        /// picked by itself.
        var path: String
        /// A bookmark of a file picked by itself, to open it again.
        var bookmark: Data?
        var state: FileState = .waiting
        var bookID: UUID?
        /// How many times its import started. More than one: Bookscroll closed during it.
        var starts = 0
    }

    var id = UUID()
    var planID: UUID
    /// Bookmarks of the picked folders, to open them again after Bookscroll closed.
    var folders: [Data?]
    var files: [File]

    /// No file waits or is being imported.
    var isFinished: Bool { !files.contains { $0.state == .waiting || $0.state == .started } }
}

/// The files of a folder import that are not in the plan, and why.
struct PlanImportReport: Codable, Equatable, Sendable {
    struct Item: Codable, Equatable, Sendable {
        /// The file's path in the picked folder ("Volume 2/Republic.mobi").
        var name: String
        var reason: String
    }

    /// Every file the reader can see in the picked folders and subfolders.
    var found: Int
    var notAdded: [Item] = []

    /// Why a file of this kind is not a book Bookscroll can read.
    static func unsupportedReason(fileName: String, isFolder: Bool = false) -> String {
        let ext = (fileName as NSString).pathExtension.lowercased()
        switch ext {
        case "mobi", "azw", "azw3", "azw4", "kfx", "prc", "kf8":
            return String(localized: "Kindle file. Bookscroll converts MOBI, AZW and AZW3 files without DRM to EPUB; KFX and AZW4 files, and books with DRM, cannot be converted.")
        case "doc", "docx", "odt", "pages", "wpd":
            return String(localized: "Word processor document. Bookscroll converts .docx and .odt files to EPUB; save a .doc or .pages file as .docx, or export it as PDF, then add that file.")
        case "rtfd":
            return String(localized: "RTF with attachments (RTFD). Bookscroll converts it to EPUB.")
        case "djvu", "djv":
            return String(localized: "DjVu file. Convert it to PDF, then add the PDF.")
        case "cbz", "cbr", "cb7", "cbt":
            return String(localized: "Comic book archive. Bookscroll reads text, not comic pages.")
        case "fb2", "fbz", "pdb":
            return String(localized: "\(ext.uppercased()) e-book. Bookscroll converts it to EPUB.")
        case "lit", "lrf", "ibooks", "kepub":
            return String(localized: "\(ext.uppercased()) e-book. Convert it to EPUB (Calibre does this) and add the EPUB.")
        case "mp3", "m4a", "m4b", "aac", "wav", "flac", "ogg", "opus":
            return String(localized: "Audio file. Bookscroll reads text, not audiobooks.")
        case "jpg", "jpeg", "png", "gif", "heic", "webp", "tif", "tiff", "bmp":
            return String(localized: "Image, not a book.")
        case "zip", "rar", "7z", "tar", "gz":
            return String(localized: "Compressed archive. Unzip it in the Files app; the books inside can then be added.")
        case "":
            return isFolder
                ? String(localized: "A document saved as a folder. Bookscroll cannot read it.")
                : String(localized: "No file extension, so Bookscroll cannot tell what kind of file it is. Add .epub, .pdf or .txt to its name if it is one of those.")
        default:
            return String(localized: ".\(ext) files are not a format Bookscroll reads (EPUB, PDF, text, Markdown, HTML, RTF).")
        }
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
    static let importsKey = "readingPlanImports"

    private(set) var plans: [ReadingPlan] = []
    /// Folder imports that have not finished.
    private(set) var importJobs: [PlanImportJob] = []
    @ObservationIgnored private let defaults: UserDefaults

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        plans = Self.decode(defaults.data(forKey: Self.key))
        if let data = defaults.data(forKey: Self.importsKey) {
            importJobs = (try? JSONDecoder().decode([PlanImportJob].self, from: data)) ?? []
        }
    }

    func importJob(id: UUID) -> PlanImportJob? {
        importJobs.first { $0.id == id }
    }

    /// Saves an import's state; a finished import is removed.
    func saveImportJob(_ job: PlanImportJob) {
        var all = importJobs.filter { $0.id != job.id }
        if !job.isFinished {
            if let index = importJobs.firstIndex(where: { $0.id == job.id }) {
                all.insert(job, at: min(index, all.count))
            } else {
                all.append(job)
            }
        }
        importJobs = all
        if all.isEmpty {
            defaults.removeObject(forKey: Self.importsKey)
        } else if let data = try? JSONEncoder().encode(all) {
            defaults.set(data, forKey: Self.importsKey)
        }
    }

    /// Changes a saved import and returns it as it is now.
    @discardableResult
    func updateImportJob(_ id: UUID, _ edit: (inout PlanImportJob) -> Void) -> PlanImportJob? {
        guard var job = importJob(id: id) else { return nil }
        edit(&job)
        saveImportJob(job)
        return job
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

    /// Sets or clears (nil) what the plan's folder import could not add.
    func setImportReport(_ report: PlanImportReport?, of planID: UUID) {
        change(planID) { $0.importReport = report }
    }

    /// Adds files the plan's folder import could not add to its report.
    func addNotAdded(_ items: [PlanImportReport.Item], to planID: UUID) {
        guard !items.isEmpty else { return }
        change(planID) { plan in
            var report = plan.importReport ?? PlanImportReport(found: 0)
            report.notAdded += items
            plan.importReport = report
        }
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
