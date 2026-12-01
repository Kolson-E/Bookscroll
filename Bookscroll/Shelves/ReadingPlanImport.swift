import Foundation

/// Progress of a reading plan import (a folder made into a plan).
struct PlanImportProgress: Equatable {
    var total: Int
    var done = 0
    /// File names that could not be imported.
    var failed: [String] = []
}

extension AppModel {
    /// Imports picked books and folders into the library as one reading plan called `name`,
    /// in the order of their file names read as numbers ("002 Plato's Apology" before
    /// "003 Plato's Republic" before "010 The Odyssey"). The order number is left out of
    /// file-name titles. A book already in the library is used as it is. The plan appears at
    /// once and fills in order as the books are imported. Returns the plan's id, or nil when
    /// there were no book files.
    @discardableResult
    func importReadingPlan(_ picked: [URL], name: String) -> UUID? {
        guard !picked.isEmpty else { return nil }
        var accessing: [URL] = []
        for url in picked where url.startAccessingSecurityScopedResource() { accessing.append(url) }
        let steps = ReadingListImport.steps(picked: picked) { url in
            guard (try? url.resourceValues(forKeys: [.isDirectoryKey]))?.isDirectory == true else { return nil }
            return FolderScan.bookFiles(in: url, includingNotDownloaded: true).map(\.url)
        }
        for url in accessing { url.stopAccessingSecurityScopedResource() }

        let order = ReadingListImport.planOrder(steps)
        guard !order.isEmpty else {
            planImportNote = String(localized: "No EPUB, PDF, text, Markdown, HTML or RTF files were found there.")
            return nil
        }
        planImportNote = nil
        let planID = readingPlans.add(name: name)
        let target = PlanImportTarget(planID: planID, count: order.count)
        var progress = planImport ?? PlanImportProgress(total: 0)
        progress.total += order.count
        planImport = progress
        // One job per file, in plan order. Each book takes its own place in the plan when it
        // arrives, so the order holds whatever order the jobs end in.
        for (slot, item) in order.enumerated() {
            importer.enqueue([item.file], scope: item.scope, skipsDuplicates: true, stripsOrderNumber: true) { [weak self] _, bookID in
                self?.planBookArrived(bookID, slot: slot, fileName: item.file.lastPathComponent, target: target)
            }
        }
        return planID
    }

    private func planBookArrived(_ bookID: UUID?, slot: Int, fileName: String, target: PlanImportTarget) {
        if let bookID {
            target.slots[slot] = bookID
            // Books the reader added to the plan meanwhile stay, after the imported ones.
            let imported = target.slots.compactMap { $0 }
            let others = (readingPlans.plan(id: target.planID)?.bookIDs ?? []).filter { !target.slots.contains($0) }
            if readingPlans.plan(id: target.planID) != nil {
                readingPlans.setBooks(imported + others, of: target.planID)
            }
        }
        guard var progress = planImport else { return }
        progress.done += 1
        if bookID == nil { progress.failed.append(fileName) }
        if progress.done < progress.total {
            planImport = progress
            return
        }
        planImport = nil
        if !progress.failed.isEmpty {
            let names = progress.failed.prefix(5).joined(separator: ", ")
            let more = progress.failed.count > 5 ? String(localized: " and \(progress.failed.count - 5) more") : ""
            planImportNote = String(localized: "Not added (the Library tab says why): \(names)\(more).")
        }
    }
}

/// The plan one import fills: one slot per file, in plan order.
@MainActor
final class PlanImportTarget {
    let planID: UUID
    var slots: [UUID?]

    init(planID: UUID, count: Int) {
        self.planID = planID
        slots = Array(repeating: nil, count: count)
    }
}
