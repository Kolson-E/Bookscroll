import Foundation

/// Progress of the reading plan imports (folders made into plans) running now.
struct PlanImportProgress: Equatable {
    var total: Int
    var done = 0
}

extension AppModel {
    /// Imports picked books and folders into the library as one reading plan called `name`,
    /// in the order of their file names read as numbers ("002 Plato's Apology" before
    /// "003 Plato's Republic" before "010 The Odyssey"). The order number is left out of
    /// file-name titles. A book already in the library is used as it is. The plan appears at
    /// once and fills in order as the books are imported. Every file the reader can see is
    /// accounted for: it is in the plan, or in the plan's report with the reason. The import
    /// is saved at each step and goes on after Bookscroll closes (`resumePlanImports`).
    /// Kindle, Word and other files that Bookscroll reads as EPUB are converted when
    /// `converts` is true; nil asks the reader (or follows the setting) first: the plan is then
    /// made after the answer, and nil is returned.
    /// Returns the plan's id (also given to `onCreated`), or nil when there were no book files.
    @discardableResult
    func importReadingPlan(_ picked: [URL], name: String, converts: Bool? = nil, onCreated: ((UUID) -> Void)? = nil) -> UUID? {
        guard !picked.isEmpty else { return nil }
        var accessing: [URL] = []
        for url in picked where url.startAccessingSecurityScopedResource() { accessing.append(url) }
        defer { for url in accessing { url.stopAccessingSecurityScopedResource() } }

        let decided: Bool? = converts ?? {
            switch ConversionChoice.current() {
            case .always: return true
            case .never: return false
            case .ask: return nil
            }
        }()
        // Files that are not books go in the plan's report, with the reason.
        var others: [PlanImportReport.Item] = []
        var folders: [URL] = []
        var convertible: [URL] = []
        let notConverted = { (file: URL) -> String in
            String(localized: "\(EPUBConverter.kind(of: file)?.label ?? file.pathExtension.uppercased()) file, not converted to EPUB, so it was not added. Import the folder again and choose Convert and Import, or set Settings \u{203A} Convert to EPUB to Always Convert.")
        }
        let steps = ReadingListImport.steps(picked: picked) { url in
            let ext = url.pathExtension.lowercased()
            guard ext != "rtfd", ext != "epub",
                  (try? url.resourceValues(forKeys: [.isDirectoryKey]))?.isDirectory == true else {
                // A file chosen on its own.
                if EPUBConverter.needsConversion(url) {
                    convertible.append(url)
                    if decided == false { others.append(PlanImportReport.Item(name: url.lastPathComponent, reason: notConverted(url))) }
                }
                return nil
            }
            folders.append(url)
            let contents = FolderScan.contents(of: url, includingNotDownloaded: true)
            convertible += contents.convertible.map(\.url)
            if decided == false {
                for file in contents.convertible {
                    others.append(PlanImportReport.Item(name: Self.displayPath(of: file.url, picked: url, of: picked.count), reason: notConverted(file.url)))
                }
            }
            for file in contents.others {
                let isFolder = (try? file.resourceValues(forKeys: [.isDirectoryKey]))?.isDirectory == true
                others.append(PlanImportReport.Item(
                    name: Self.displayPath(of: file, picked: url, of: picked.count),
                    reason: PlanImportReport.unsupportedReason(fileName: file.lastPathComponent, isFolder: isFolder)
                ))
            }
            for (folder, error) in contents.unreadable {
                others.append(PlanImportReport.Item(
                    name: Self.displayPath(of: folder, picked: url, of: picked.count),
                    reason: String(localized: "This folder could not be read (\(error)). Its files were not looked at.")
                ))
            }
            guard decided == true, !contents.convertible.isEmpty else { return contents.books.map(\.url) }
            return (contents.books + contents.convertible)
                .sorted { $0.url.path.localizedStandardCompare($1.url.path) == .orderedAscending }
                .map(\.url)
        }

        if decided == nil, !convertible.isEmpty {
            // Asked first; the plan is made with the answer.
            confirmConversion(of: convertible) { [weak self] convert in
                self?.importReadingPlan(picked, name: name, converts: convert, onCreated: onCreated)
            }
            return nil
        }
        let order = ReadingListImport.planOrder(steps).filter { decided == true || !EPUBConverter.needsConversion($0.file) }
        guard !order.isEmpty else {
            planImportNote = others.isEmpty
                ? String(localized: "No EPUB, PDF, text, Markdown, HTML or RTF files were found there.")
                : String(localized: "No EPUB, PDF, text, Markdown, HTML or RTF files were found there: its \(others.count) files are in other formats.")
            return nil
        }
        planImportNote = nil

        // Bookmarks open the folders again if Bookscroll closes before the import ends.
        let folderIndex = Dictionary(folders.enumerated().map { ($1, $0) }, uniquingKeysWith: { first, _ in first })
        let files = order.map { item -> PlanImportJob.File in
            if let scope = item.scope, let index = folderIndex[scope] {
                return PlanImportJob.File(
                    name: Self.displayPath(of: item.file, picked: scope, of: picked.count),
                    folder: index,
                    path: FolderScan.relativePath(of: item.file, in: scope)
                )
            }
            return PlanImportJob.File(
                name: item.file.lastPathComponent,
                folder: nil,
                path: item.file.path,
                bookmark: try? item.file.bookmarkData(options: [], includingResourceValuesForKeys: nil, relativeTo: nil)
            )
        }
        let planID = readingPlans.add(name: name)
        readingPlans.setImportReport(PlanImportReport(found: order.count + others.count, notAdded: others), of: planID)
        let job = PlanImportJob(
            planID: planID,
            folders: folders.map { try? $0.bookmarkData(options: [], includingResourceValuesForKeys: nil, relativeTo: nil) },
            files: files
        )
        readingPlans.saveImportJob(job)
        planImportFolders[job.id] = folders
        runPlanImport(job.id)
        onCreated?(planID)
        return planID
    }

    /// Goes on with the plan imports that Bookscroll closed during. A file that was being
    /// imported when Bookscroll closed is tried once more; if Bookscroll closes during it again,
    /// it is reported instead of tried a third time.
    func resumePlanImports() {
        for job in readingPlans.importJobs { runPlanImport(job.id) }
    }

    /// Queues the files of a saved import that are not imported yet.
    private func runPlanImport(_ jobID: UUID) {
        guard !runningPlanImports.contains(jobID), let job = readingPlans.importJob(id: jobID) else { return }
        guard readingPlans.plan(id: job.planID) != nil else {
            // The plan was deleted: nothing to fill.
            readingPlans.saveImportJob(PlanImportJob(id: job.id, planID: job.planID, folders: [], files: []))
            return
        }
        let folders: [URL?]
        if let picked = planImportFolders[jobID] {
            folders = picked
        } else {
            folders = job.folders.map { $0.flatMap(Self.resolveBookmark) }
        }
        var queue: [(index: Int, url: URL, scope: URL?)] = []
        var lost: [(index: Int, reason: String)] = []
        for (index, file) in job.files.enumerated() where file.state == .waiting || file.state == .started {
            if file.state == .started && file.starts >= 2 {
                lost.append((index, String(localized: "Bookscroll closed twice while importing this file. It may be too large or damaged; check that it opens in another app.")))
                continue
            }
            if let folderIndex = file.folder {
                guard folderIndex < folders.count, let folder = folders[folderIndex] else {
                    lost.append((index, String(localized: "Bookscroll closed before this file was imported, and its folder could not be opened again. Import the folder again: books already in your library are used as they are.")))
                    continue
                }
                queue.append((index, folder.appendingPathComponent(file.path), folder))
            } else {
                let url = file.bookmark.flatMap(Self.resolveBookmark) ?? URL(fileURLWithPath: file.path)
                queue.append((index, url, nil))
            }
        }
        runningPlanImports.insert(jobID)
        for (index, reason) in lost {
            planFileDone(jobID: jobID, index: index, bookID: nil, reason: reason, countsInProgress: false)
        }
        guard !queue.isEmpty else {
            runningPlanImports.remove(jobID)
            return
        }
        var progress = planImport ?? PlanImportProgress(total: 0)
        progress.total += queue.count
        planImport = progress
        // One job per file, in plan order. Each book takes its own place in the plan when it
        // arrives, so the order holds whatever order the jobs end in.
        for item in queue {
            let index = item.index
            importer.enqueue(
                [item.url], scope: item.scope, skipsDuplicates: true, stripsOrderNumber: true,
                started: { [weak self] _ in
                    _ = self?.readingPlans.updateImportJob(jobID) { job in
                        job.files[index].state = .started
                        job.files[index].starts += 1
                    }
                },
                completion: { [weak self] _, bookID in
                    guard let self else { return }
                    let reason = self.planImportReasons.removeValue(forKey: PlanFileKey(job: jobID, index: index))
                    self.planFileDone(jobID: jobID, index: index, bookID: bookID, reason: reason, countsInProgress: true)
                },
                failure: { [weak self] _, reason in
                    self?.planImportReasons[PlanFileKey(job: jobID, index: index)] = reason
                }
            )
        }
    }

    /// "Republic.mobi" or "Volume 2/Republic.mobi" inside the one picked folder; with several
    /// picked items, the picked folder's name comes first.
    private static func displayPath(of file: URL, picked folder: URL, of pickedCount: Int) -> String {
        let path = FolderScan.relativePath(of: file, in: folder)
        return pickedCount > 1 ? folder.lastPathComponent + "/" + path : path
    }

    private static func resolveBookmark(_ data: Data) -> URL? {
        var isStale = false
        return try? URL(resolvingBookmarkData: data, options: [], relativeTo: nil, bookmarkDataIsStale: &isStale)
    }

    /// A file of an import is done: in the plan (`bookID`), or in the report with `reason`.
    private func planFileDone(jobID: UUID, index: Int, bookID: UUID?, reason: String?, countsInProgress: Bool) {
        guard let job = readingPlans.importJob(id: jobID), index < job.files.count else { return }
        let file = job.files[index]
        var notAdded: PlanImportReport.Item?
        var added: UUID?
        if let bookID {
            if let other = job.files.firstIndex(where: { $0.state == .added && $0.bookID == bookID }), other != index {
                // Two files of the folder are the same book: the plan holds it once.
                notAdded = PlanImportReport.Item(
                    name: file.name,
                    reason: String(localized: "Its text is the same as \u{201C}\(job.files[other].name)\u{201D}, which is in the plan already. The whole text was compared, character for character, not only the title.")
                )
            } else {
                added = bookID
            }
        } else {
            notAdded = PlanImportReport.Item(name: file.name, reason: reason ?? String(localized: "The file could not be imported."))
        }
        let updated = readingPlans.updateImportJob(jobID) { job in
            job.files[index].state = added == nil ? .notAdded : .added
            job.files[index].bookID = added
        } ?? job
        if readingPlans.plan(id: job.planID) != nil {
            if added != nil {
                // Books the reader added to the plan meanwhile stay, after the imported ones.
                let imported = updated.files.compactMap { $0.state == .added ? $0.bookID : nil }
                let importedSet = Set(imported)
                let others = (readingPlans.plan(id: job.planID)?.bookIDs ?? []).filter { !importedSet.contains($0) }
                readingPlans.setBooks(imported + others, of: job.planID)
            }
            if let notAdded { readingPlans.addNotAdded([notAdded], to: job.planID) }
        }
        if countsInProgress, var progress = planImport {
            progress.done += 1
            planImport = progress.done < progress.total ? progress : nil
        }
        guard updated.isFinished else { return }
        runningPlanImports.remove(jobID)
        planImportFolders[jobID] = nil
        if let plan = readingPlans.plan(id: job.planID), let report = plan.importReport, !report.notAdded.isEmpty {
            let skipped = report.notAdded.count
            planImportNote = String(localized: "\u{201C}\(plan.name)\u{201D}: \(report.found - skipped) of \(report.found) files added. Open the plan to see the \(skipped) not added, and why.")
        }
    }
}

/// A file of a plan import, while it runs.
struct PlanFileKey: Hashable {
    let job: UUID
    let index: Int
}
