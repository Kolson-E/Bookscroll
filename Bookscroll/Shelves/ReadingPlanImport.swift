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
        // Files that are not books are listed in the plan's report, with the reason.
        var others: [PlanImportReport.Item] = []
        let steps = ReadingListImport.steps(picked: picked) { url in
            guard (try? url.resourceValues(forKeys: [.isDirectoryKey]))?.isDirectory == true else { return nil }
            let contents = FolderScan.contents(of: url, includingNotDownloaded: true)
            for file in contents.others {
                let isFolder = (try? file.resourceValues(forKeys: [.isDirectoryKey]))?.isDirectory == true
                others.append(PlanImportReport.Item(
                    name: Self.displayPath(of: file, picked: url, of: picked.count),
                    reason: PlanImportReport.unsupportedReason(fileName: file.lastPathComponent, isFolder: isFolder)
                ))
            }
            return contents.books.map(\.url)
        }
        for url in accessing { url.stopAccessingSecurityScopedResource() }

        let order = ReadingListImport.planOrder(steps)
        guard !order.isEmpty else {
            planImportNote = others.isEmpty
                ? String(localized: "No EPUB, PDF, text, Markdown, HTML or RTF files were found there.")
                : String(localized: "No EPUB, PDF, text, Markdown, HTML or RTF files were found there: its \(others.count) files are in other formats.")
            return nil
        }
        planImportNote = nil
        let report = PlanImportReport(found: order.count + others.count, notAdded: others)
        let planID = readingPlans.add(name: name)
        readingPlans.setImportReport(report, of: planID)
        let names = order.map { item in
            item.scope.map { Self.displayPath(of: item.file, picked: $0, of: picked.count) } ?? item.file.lastPathComponent
        }
        let target = PlanImportTarget(planID: planID, names: names)
        var progress = planImport ?? PlanImportProgress(total: 0)
        progress.total += order.count
        planImport = progress
        // One job per file, in plan order. Each book takes its own place in the plan when it
        // arrives, so the order holds whatever order the jobs end in.
        for (slot, item) in order.enumerated() {
            importer.enqueue(
                [item.file], scope: item.scope, skipsDuplicates: true, stripsOrderNumber: true,
                completion: { [weak self] _, bookID in self?.planBookArrived(bookID, slot: slot, target: target) },
                failure: { [weak self] _, reason in self?.planBookFailed(slot: slot, reason: reason, target: target) }
            )
        }
        return planID
    }

    /// "Republic.mobi" or "Volume 2/Republic.mobi" inside the one picked folder; with several
    /// picked items, the picked folder's name comes first.
    private static func displayPath(of file: URL, picked folder: URL, of pickedCount: Int) -> String {
        let path = FolderScan.relativePath(of: file, in: folder)
        return pickedCount > 1 ? folder.lastPathComponent + "/" + path : path
    }

    private func planBookFailed(slot: Int, reason: String, target: PlanImportTarget) {
        target.reasons[slot] = reason
    }

    private func planBookArrived(_ bookID: UUID?, slot: Int, target: PlanImportTarget) {
        let name = target.names[slot]
        var notAdded: PlanImportReport.Item?
        if let bookID {
            if let other = target.slots.firstIndex(where: { $0 == bookID }), other != slot {
                // Two files of the folder are the same book: the plan holds it once.
                notAdded = PlanImportReport.Item(
                    name: name,
                    reason: String(localized: "The same book as \u{201C}\(target.names[other])\u{201D}, which is in the plan already.")
                )
            } else {
                target.slots[slot] = bookID
                // Books the reader added to the plan meanwhile stay, after the imported ones.
                let imported = target.slots.compactMap { $0 }
                let others = (readingPlans.plan(id: target.planID)?.bookIDs ?? []).filter { !target.slots.contains($0) }
                if readingPlans.plan(id: target.planID) != nil {
                    readingPlans.setBooks(imported + others, of: target.planID)
                }
            }
        } else {
            notAdded = PlanImportReport.Item(
                name: name,
                reason: target.reasons[slot] ?? String(localized: "The file could not be imported.")
            )
        }
        if let notAdded {
            readingPlans.addNotAdded([notAdded], to: target.planID)
        }
        target.done += 1
        if target.done == target.names.count, let plan = readingPlans.plan(id: target.planID) {
            let skipped = plan.importReport?.notAdded.count ?? 0
            if skipped > 0 {
                let found = plan.importReport?.found ?? target.names.count
                planImportNote = String(localized: "\u{201C}\(plan.name)\u{201D}: \(found - skipped) of \(found) files added. Open the plan to see the \(skipped) not added, and why.")
            }
        }
        guard var progress = planImport else { return }
        progress.done += 1
        if bookID == nil { progress.failed.append(name) }
        if progress.done < progress.total {
            planImport = progress
        } else {
            planImport = nil
        }
    }
}

/// The plan one import fills: one slot per file, in plan order.
@MainActor
final class PlanImportTarget {
    let planID: UUID
    /// Each file's path in the picked folder, for the report.
    let names: [String]
    var slots: [UUID?]
    /// Why a file could not be imported, by slot.
    var reasons: [Int: String] = [:]
    var done = 0

    init(planID: UUID, names: [String]) {
        self.planID = planID
        self.names = names
        slots = Array(repeating: nil, count: names.count)
    }
}
