import Foundation
import Observation
import SwiftData
import UIKit

struct ReaderRequest: Identifiable {
    let id = UUID()
    let model: ContextReaderModel
}

struct ShareRequest: Identifiable {
    let id = UUID()
    let items: [Any]
}

struct ShareCardRequest: Identifiable {
    let id = UUID()
    let content: ShareCardContent
}

@MainActor
@Observable
final class MarkStore {
    private let store: LibraryStore
    private(set) var index = MarkIndex()
    private(set) var version = 0

    init(store: LibraryStore) {
        self.store = store
        store.convertLikesToBookmarks()
        reload()
    }

    func reload() {
        index = MarkIndex(store.allMarks())
        version += 1
    }

    func isMarked(_ kind: MarkKind, _ post: FeedPost) -> Bool {
        index.isMarked(kind, bookID: post.bookID, start: post.segment.charStart, end: post.segment.charEnd)
    }

    // MARK: Bookmarks

    /// The colour of the bookmark on the post (the newest when several overlap), or nil when
    /// the post has no bookmark.
    func bookmarkColor(_ post: FeedPost) -> MarkColor? {
        index.overlapping(.bookmark, bookID: post.bookID, start: post.segment.charStart, end: post.segment.charEnd)
            .max { $0.createdAt < $1.createdAt }?
            .color
    }

    /// Bookmarks the post without a highlight. Does nothing when it has a bookmark.
    func addBookmark(_ post: FeedPost) {
        guard !isMarked(.bookmark, post) else { return }
        toggle(.bookmark, post)
    }

    /// Gives the post's bookmarks `color`, bookmarking the post first when needed.
    func setBookmarkColor(_ color: MarkColor, _ post: FeedPost) {
        addBookmark(post)
        let ids = index.overlapping(.bookmark, bookID: post.bookID, start: post.segment.charStart, end: post.segment.charEnd).map(\.id)
        guard !ids.isEmpty else { return }
        store.setMarkColor(ids: ids, color: color)
        index.setColor(color, ids: Set(ids))
        version += 1
        UIImpactFeedbackGenerator(style: .light).impactOccurred()
    }

    /// Coloured bookmarks inside `start..<end`, as UTF-16 ranges relative to `start`, clipped
    /// to it. Bookmarks without a highlight are left out.
    func bookmarkHighlights(bookID: UUID, start: Int, end: Int) -> [MarkerRange] {
        index.overlapping(.bookmark, bookID: bookID, start: start, end: end)
            .filter { $0.color.highlightsText }
            .sorted { $0.createdAt < $1.createdAt }
            .map { mark in
                let lower = max(mark.charStart, start)
                let upper = min(mark.charEnd, end)
                return MarkerRange(range: NSRange(location: lower - start, length: upper - lower), color: mark.color)
            }
    }

    func bookmarkHighlights(for post: FeedPost) -> [MarkerRange] {
        bookmarkHighlights(bookID: post.bookID, start: post.segment.charStart, end: post.textEnd)
    }

    /// Adds a mark for the post's range, or removes every mark of that kind that overlaps it.
    func toggle(_ kind: MarkKind, _ post: FeedPost) {
        let existing = index.overlapping(kind, bookID: post.bookID, start: post.segment.charStart, end: post.segment.charEnd)
        if existing.isEmpty {
            if let mark = store.addMark(kind: kind, bookID: post.bookID, charStart: post.segment.charStart, charEnd: post.segment.charEnd) {
                index.insert(mark)
            }
        } else {
            let ids = existing.map(\.id)
            store.deleteMarks(ids: ids)
            index.remove(ids: Set(ids))
        }
        version += 1
        UIImpactFeedbackGenerator(style: .medium).impactOccurred()
    }

    // MARK: Highlights

    /// Highlights `start..<end`. Highlights it overlaps or touches are merged into one, so a
    /// range is never highlighted twice.
    @discardableResult
    func addHighlight(bookID: UUID, start: Int, end: Int) -> MarkRecord? {
        guard start < end else { return nil }
        let touching = index.overlapping(.highlight, bookID: bookID, start: start - 1, end: end + 1)
        let lower = touching.map(\.charStart).reduce(start, min)
        let upper = touching.map(\.charEnd).reduce(end, max)
        let ids = touching.map(\.id)
        guard let mark = store.addMark(kind: .highlight, bookID: bookID, charStart: lower, charEnd: upper, replacing: ids) else { return nil }
        index.remove(ids: Set(ids))
        index.insert(mark)
        version += 1
        UIImpactFeedbackGenerator(style: .light).impactOccurred()
        return mark
    }

    /// Removes every highlight that overlaps `start..<end`.
    func removeHighlights(bookID: UUID, start: Int, end: Int) {
        let ids = index.overlapping(.highlight, bookID: bookID, start: start, end: end).map(\.id)
        guard !ids.isEmpty else { return }
        store.deleteMarks(ids: ids)
        index.remove(ids: Set(ids))
        version += 1
        UIImpactFeedbackGenerator(style: .light).impactOccurred()
    }

    /// Highlights inside `start..<end`, as UTF-16 ranges relative to `start`, clipped to it.
    func highlightRanges(bookID: UUID, start: Int, end: Int) -> [NSRange] {
        index.overlapping(.highlight, bookID: bookID, start: start, end: end)
            .sorted { $0.charStart < $1.charStart }
            .map { mark in
                let lower = max(mark.charStart, start)
                let upper = min(mark.charEnd, end)
                return NSRange(location: lower - start, length: upper - lower)
            }
    }

    func highlightRanges(for post: FeedPost) -> [NSRange] {
        highlightRanges(bookID: post.bookID, start: post.segment.charStart, end: post.textEnd)
    }

    /// Highlights the whole post, or removes the highlights in it.
    func toggleHighlight(_ post: FeedPost) {
        let end = post.textEnd
        if index.isMarked(.highlight, bookID: post.bookID, start: post.segment.charStart, end: end) {
            removeHighlights(bookID: post.bookID, start: post.segment.charStart, end: end)
        } else {
            addHighlight(bookID: post.bookID, start: post.segment.charStart, end: end)
        }
    }
}

/// The Saved tab's lists. Bookmarks come first: they are the reader's own feed of saved places.
enum SavedFilter: String, CaseIterable, Identifiable {
    case bookmarked
    case highlights

    var id: String { rawValue }

    var title: String {
        switch self {
        case .bookmarked: return "Bookmarks"
        case .highlights: return "Highlights"
        }
    }

    var kind: MarkKind {
        switch self {
        case .bookmarked: return .bookmark
        case .highlights: return .highlight
        }
    }
}

/// One highlight for the Saved tab: the exact highlighted text and where it is.
struct HighlightItem: Identifiable, Equatable {
    let mark: MarkRecord
    let bookTitle: String
    let bookAuthor: String
    let chapter: String
    let percent: Int
    let text: String

    var id: UUID { mark.id }
}

/// A Library search result: a paragraph that contains the words.
struct TextSearchResult: Identifiable, Equatable {
    let bookID: UUID
    let bookTitle: String
    let index: Int
    let charStart: Int
    let charEnd: Int
    let chapter: String
    let percent: Int
    /// Text around the match; matched words are marked with `SearchIndex.markStart/markEnd`.
    let snippet: String

    var id: String { "\(bookID.uuidString)|\(index)" }
}

@MainActor
@Observable
final class AppModel {
    enum Tab: Hashable {
        case feed
        case library
        case shelves
        case saved
        case settings
    }

    var selectedTab: Tab = .feed {
        // What the last swipe changed is shown in the other tabs at once.
        didSet {
            feed.setCovered(selectedTab != .feed)
            if oldValue == .feed && selectedTab != .feed { feed.settleAndSaveLater() }
        }
    }
    /// Shows the Files picker. The Library toolbar and both empty states set it.
    var isImporterPresented = false
    /// Shows Find Books (the book files in the folders the reader allowed).
    var isFinderPresented = false
    var isReadingListPresented = false
    var readerRequest: ReaderRequest?
    var shareRequest: ShareRequest?
    var jumpRequest: JumpRequest?
    /// Shows the share card sheet (Share as image).
    var shareCardRequest: ShareCardRequest?
    /// Post whose text is shown for "Look up a word".
    var lookUpPost: FeedPost?
    private(set) var libraryVersion = 0
    /// Changes only when books arrive from another context (imports, restore): the Library list
    /// is then built again to re-run its query. Deleting, finishing or editing a book leaves it,
    /// so the list keeps its scroll position.
    private(set) var libraryListVersion = 0
    var errorMessage: String?
    /// Imports waiting for the reader to say whether to convert their files to EPUB; the
    /// first is shown.
    var conversionPrompts: [ConversionPrompt] = []
    /// Files chosen with Replace File whose text is different from the book's; the first is shown.
    var replacementPrompts: [ReplacementPrompt] = []
    /// Books being imported into a reading plan (Reading Plan from Folder); nil when none.
    var planImport: PlanImportProgress?
    /// What the last reading plan import could not do, shown in the Shelves tab.
    var planImportNote: String?
    /// The picked folders of the plan imports started in this run, by import.
    @ObservationIgnored var planImportFolders: [UUID: [URL]] = [:]
    /// Plan imports whose files are queued in this run.
    @ObservationIgnored var runningPlanImports: Set<UUID> = []
    /// Why a file of a plan import failed, until its completion reads it.
    @ObservationIgnored var planImportReasons: [PlanFileKey: String] = [:]

    let container: ModelContainer
    /// Reads the library off the main thread (Saved, search, widgets, Spotlight, reader).
    let reader: LibraryReader
    let store: LibraryStore
    let marks: MarkStore
    let shelves: ShelfStore
    let readingList: ReadingListStore
    let readingPlans: ReadingPlanStore
    let feed: FeedViewModel
    let importer: ImportManager
    let folderSync: FolderSync
    let bookFinder: BookFinder
    let stats: ReadingStats
    let spotlight: SpotlightIndexer
    let widgets: WidgetBridge
    let readingActivity: ReadingActivityController
    private let platformEnabled: Bool
    /// The model of the running app, for App Intents (Shortcuts, Siri, Focus filters).
    static weak var current: AppModel?
    /// Full-text index of the library. Nil when it could not be opened; search is then off.
    let searchIndex: SearchIndex?
    @ObservationIgnored private(set) var resumedDeletions: [Task<Void, Never>] = []
    @ObservationIgnored private var searchSync: Task<Void, Never>?

    /// `stats` nil keeps reading stats in memory only. `platform` true turns on Spotlight, the
    /// widgets and the Live Activity (off in tests).
    init(
        container: ModelContainer,
        searchIndex: SearchIndex? = nil,
        folderSync: FolderSync? = nil,
        bookFinder: BookFinder? = nil,
        readingList: ReadingListStore? = nil,
        readingPlans: ReadingPlanStore? = nil,
        stats: ReadingStats? = nil,
        platform: Bool = false
    ) {
        self.container = container
        self.reader = LibraryReader(container: container)
        self.searchIndex = searchIndex
        let saver = LibrarySaver()
        let store = LibraryStore(context: container.mainContext, saver: saver)
        self.store = store
        self.marks = MarkStore(store: store)
        self.shelves = ShelfStore(context: container.mainContext, saver: saver)
        self.readingList = readingList ?? ReadingListStore()
        self.readingPlans = readingPlans ?? ReadingPlanStore()
        self.feed = FeedViewModel(store: store)
        self.importer = ImportManager(container: container)
        self.folderSync = folderSync ?? FolderSync()
        self.bookFinder = bookFinder ?? BookFinder()
        self.stats = stats ?? ReadingStats(fileURL: nil)
        self.spotlight = SpotlightIndexer(enabled: platform)
        self.widgets = WidgetBridge(url: platform ? SharedContainer.snapshotURL : nil)
        self.readingActivity = ReadingActivityController(enabled: platform)
        self.platformEnabled = platform
        saver.onFailure = { [weak self] message in self?.errorMessage = message }
        readingActivity.isEnabled = { AppSettings.shared.liveActivity }
        importer.onImported = { [weak self] in
            self?.importedBook()
        }
        importer.coverFolder = CoverCache.shared.folder
        feed.onRead = { [weak self] reads, readCharacters, date in
            self?.didRead(reads, readCharacters: readCharacters, at: date)
        }
        // Scrolling past a book's last post finishes it; in the reading list, the next set
        // starts when every book of the set is finished.
        feed.onSettled = { [weak self] in
            self?.feedSettled()
        }
        feed.onReachedEnd = { [weak self] ids in
            for id in ids { self?.setFinished(true, bookID: id) }
        }
        importer.onReplacementStored = { [weak self] old, new, fileName in
            try await self?.replacementStored(old, new, fileName: fileName)
        }
        // Synced files import quietly: their progress shows in the Library if it is open.
        // Kindle and Word files in the folder are converted to EPUB if the reader says so.
        self.folderSync.enqueue = { [weak self] urls, folder in
            guard let self else { return }
            let convertible = urls.filter(EPUBConverter.needsConversion)
            let books = urls.filter { !EPUBConverter.needsConversion($0) }
            self.importSynced(books, from: folder)
            self.confirmConversion(of: convertible) { [weak self] convert in
                guard let self else { return }
                if convert {
                    self.importSynced(convertible, from: folder)
                } else {
                    for file in convertible { self.folderSync.importEnded(file, isInLibrary: false) }
                }
            }
        }
        // Finish deletions that were cut short when the app last stopped.
        let pending = BookDeleter.pendingBookIDs(in: container.mainContext)
        resumedDeletions = pending.isEmpty ? [] : [runDeletion(of: pending)]
        // Index books from before the index existed, or after its file was lost.
        syncSearchIndex()
        derivedBackfill = runDerivedBackfill()
        textStorageRun = runTextStorageMigration()
        refreshCoverChoices()
        // Go on with folder imports into reading plans that Bookscroll closed during.
        resumePlanImports()
    }

    /// Imports files of the synced folder, which hears how each import ends.
    private func importSynced(_ files: [URL], from folder: URL) {
        importer.enqueue(
            files, scope: folder, skipsDuplicates: true,
            started: { [weak self] index in self?.folderSync.importStarted(files[index]) },
            completion: { [weak self] index, id in self?.folderSync.importEnded(files[index], isInLibrary: id != nil) }
        )
    }

    // MARK: Text stored once

    @ObservationIgnored private(set) var textStorageRun: Task<Void, Never>?

    /// Moves the text of books imported before it was stored once (`TextStorage`), in the
    /// background, one book at a time; then gives the freed space back to the phone.
    private func runTextStorageMigration() -> Task<Void, Never>? {
        guard platformEnabled else { return nil }
        let container = self.container
        let storeURL = storageLocations.database
        return Task.detached(priority: .utility) {
            let result = TextStorage.migrate(container: container)
            TextStorage.removeOrphans(container: container)
            if result.converted > 0, let storeURL { LibraryCompactor.releaseFreePages(storeURL: storeURL) }
        }
    }

    // MARK: Derived data

    @ObservationIgnored private(set) var derivedBackfill: Task<Void, Never>?

    /// Computes the word limit and chapter table of books imported before they existed.
    private func runDerivedBackfill() -> Task<Void, Never> {
        let container = self.container
        return Task {
            let results = await Task.detached(priority: .utility) {
                (try? DerivedDataBackfill.compute(container: container)) ?? []
            }.value
            if store.applyDerived(results) {
                feed.reloadBooks()
            }
        }
    }

    // MARK: Feed filters

    /// Leaves the book out of Mix, or brings it back. One book mode still shows it.
    func setHiddenFromMix(_ hidden: Bool, bookID: UUID) {
        store.updateBook(id: bookID) { $0.hiddenFromMix = hidden }
        feedSettingsChanged()
    }

    /// Leaves the book out of Mix for `days` days; nil ends the snooze.
    func snooze(bookID: UUID, days: Int?, now: Date = .now) {
        let until = days.map { now.addingTimeInterval(TimeInterval($0) * 24 * 60 * 60) }
        store.updateBook(id: bookID) { $0.snoozedUntil = until }
        feedSettingsChanged()
    }

    /// How often Mix picks the book: 0.5 less, 1 normal, 2 more.
    func setFeedWeight(_ weight: Double, bookID: UUID) {
        store.updateBook(id: bookID) { $0.feedWeight = weight }
        feedSettingsChanged()
    }

    private func feedSettingsChanged() {
        libraryVersion += 1
        feed.reloadBooks()
    }

    // MARK: Book details

    /// Marks the book as finished (it leaves Mix) or as not finished.
    func setFinished(_ finished: Bool, bookID: UUID, now: Date = .now) {
        store.updateBook(id: bookID) { $0.finishedAt = finished ? now : nil }
        store.save()
        feedSettingsChanged()
    }

    /// Changes the title and author the app shows. Empty values keep the old ones.
    func editDetails(bookID: UUID, title: String, author: String) {
        let title = title.trimmingCharacters(in: .whitespacesAndNewlines)
        let author = author.trimmingCharacters(in: .whitespacesAndNewlines)
        store.updateBook(id: bookID) { book in
            if !title.isEmpty { book.title = title }
            if !author.isEmpty { book.author = author }
        }
        store.save()
        libraryDidChange(resetsList: false)
    }

    /// Uses a photo (any image data) as the book's avatar. Returns false when it is not an image.
    @discardableResult
    func setAvatarPhoto(bookID: UUID, data: Data) -> Bool {
        guard CoverStore.save(data, bookID: bookID, photo: true, in: CoverCache.shared.folder) else { return false }
        CoverCache.shared.invalidate(bookID)
        libraryVersion += 1
        return true
    }

    /// Removes the reader's photo; the cover (or the initial) shows again.
    func removeAvatarPhoto(bookID: UUID) {
        CoverStore.remove(bookID: bookID, photo: true, in: CoverCache.shared.folder)
        CoverCache.shared.invalidate(bookID)
        libraryVersion += 1
    }

    /// False shows the initial on its colour instead of the cover or photo.
    func setShowsCover(_ shows: Bool, bookID: UUID) {
        store.updateBook(id: bookID) { $0.showsCover = shows }
        store.save()
        refreshCoverChoices()
        libraryVersion += 1
    }

    /// Tells the avatar cache which books show their initial by choice.
    private func refreshCoverChoices() {
        // Only the books that hide their cover: usually none, so the launch reads no books here.
        let descriptor = FetchDescriptor<Book>(predicate: #Predicate { $0.showsCover == false })
        let hidden = Set(((try? container.mainContext.fetch(descriptor)) ?? []).map(\.id))
        CoverCache.shared.setHidden(hidden)
    }

    // MARK: Search index

    /// Brings the search index in line with the library, off the main thread: adds books it
    /// does not hold and drops books that are gone. Runs after each change; runs never overlap.
    /// Returns the run, so callers (tests) can wait for it.
    @discardableResult
    func syncSearchIndex() -> Task<Void, Never>? {
        guard let searchIndex else { return nil }
        let previous = searchSync
        let container = self.container
        let run = Task {
            await previous?.value
            await Task.detached(priority: .utility) {
                _ = try? searchIndex.indexMissingBooks(container: container)
            }.value
        }
        searchSync = run
        return run
    }

    // MARK: Import

    func presentImporter() {
        readerRequest = nil
        shareRequest = nil
        isImporterPresented = true
    }

    func presentReadingList() {
        closeSheets()
        show(\.isReadingListPresented)
    }

    func presentFinder() {
        closeSheets()
        show(\.isFinderPresented)
    }

    /// Requests of the other sheets on the root view. One left behind (its sheet could not
    /// show because a menu or another sheet was still closing) would keep the next one away.
    private func closeSheets() {
        if readerRequest != nil { readerRequest = nil }
        if shareRequest != nil { shareRequest = nil }
        if shareCardRequest != nil { shareCardRequest = nil }
        if jumpRequest != nil { jumpRequest = nil }
        if lookUpPost != nil { lookUpPost = nil }
    }

    /// Turns a sheet's flag on. A flag that is on already belongs to a sheet that never showed
    /// (nobody can ask for a sheet that covers the screen): setting it again would change
    /// nothing and the tap would do nothing, so it goes off first.
    private func show(_ flag: ReferenceWritableKeyPath<AppModel, Bool>) {
        guard self[keyPath: flag] else {
            self[keyPath: flag] = true
            return
        }
        self[keyPath: flag] = false
        DispatchQueue.main.async { [weak self] in self?[keyPath: flag] = true }
    }

    /// File names of the books in the library, lowercased (Find Books marks these).
    var libraryFileNames: Set<String> {
        Set(store.allBooks().compactMap { $0.sourceFileName?.lowercased() })
    }

    /// Imports files chosen in Find Books and shows the Library, where their progress
    /// appears. A book already in the library is skipped without an error.
    func importFound(_ files: [FoundBookFile]) {
        guard !files.isEmpty else { return }
        selectedTab = .library
        var order: [URL] = []
        var byFolder: [URL: [URL]] = [:]
        for file in files {
            if byFolder[file.folder] == nil { order.append(file.folder) }
            byFolder[file.folder, default: []].append(file.url)
        }
        for folder in order {
            importer.enqueue((byFolder[folder] ?? []).filter { !EPUBConverter.needsConversion($0) }, scope: folder, skipsDuplicates: true)
        }
        let convertible = files.filter(\.needsConversion)
        confirmConversion(of: convertible.map(\.url)) { [weak self] convert in
            guard convert, let self else { return }
            for folder in order {
                self.importer.enqueue(convertible.filter { $0.folder == folder }.map(\.url), scope: folder, skipsDuplicates: true)
            }
        }
    }

    /// Result of the Files picker.
    func handleImporterResult(_ result: Result<[URL], Error>) {
        switch result {
        case let .success(urls):
            importFiles(urls)
        case let .failure(error):
            errorMessage = "Files could not be opened: \(error.localizedDescription)"
        }
    }

    /// A file sent to Bookscroll from Files or another app ("Open in", share sheet).
    func handleOpenURL(_ url: URL) {
        if let link = AppLink(url: url) {
            open(link)
            return
        }
        guard url.isFileURL else { return }
        readerRequest = nil
        shareRequest = nil
        importFiles([url])
    }

    /// Imports `url` as a new version of the book; the Library shows its progress.
    func replaceFile(of bookID: UUID, with url: URL) {
        selectedTab = .library
        importer.enqueueReplacement(url, for: bookID)
    }

    /// The new version is in the library, hidden. It replaces the old one at once when it has
    /// the same text, more or less; else the reader is asked first. If the app stops before the
    /// answer, the next launch removes the hidden book and the old one stays.
    private func replacementStored(_ old: UUID, _ new: UUID, fileName: String) async throws {
        let container = self.container
        do {
            let isSame = try await Task.detached(priority: .userInitiated) {
                // Without the old text there is nothing to compare: the reader decides.
                guard let oldText = try ReadingStateIO.textIfAny(bookID: old, container: container) else { return false }
                return BookComparison.looksLikeTheSameBook(old: oldText, new: try ReadingStateIO.fullText(bookID: new, container: container))
            }.value
            if isSame {
                try await replaceBook(old, with: new)
            } else {
                guard let book = store.book(id: old), !book.deletionPending else { throw BookImportError.replacedBookGone }
                replacementPrompts.append(ReplacementPrompt(oldID: old, newID: new, bookTitle: book.title, fileName: fileName))
            }
        } catch {
            runDeletion(of: [new])
            throw error
        }
    }

    /// The reader's answer. Returns the work it starts, so tests can wait for it.
    @discardableResult
    func answerReplacement(_ prompt: ReplacementPrompt, replace: Bool) -> Task<Void, Never>? {
        guard replacementPrompts.contains(prompt) else { return nil }
        replacementPrompts.removeAll { $0 == prompt }
        guard replace else { return runDeletion(of: [prompt.newID]) }
        return Task {
            do {
                let deletion = try await replaceBook(prompt.oldID, with: prompt.newID)
                libraryDidChange()
                await deletion?.value
            } catch {
                errorMessage = (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
                await runDeletion(of: [prompt.newID]).value
            }
        }
    }

    /// Moves everything the reader did with `old` to the hidden book `new`, shows `new` and
    /// deletes `old`. The places in the new text are found off the main thread; if the reader
    /// moved or marked something meanwhile, they are found again, so nothing is lost.
    /// Returns the deletion of `old`, which goes on in the background.
    @discardableResult
    private func replaceBook(_ old: UUID, with new: UUID) async throws -> Task<Void, Never>? {
        let container = self.container
        let (oldText, newText) = try await Task.detached(priority: .userInitiated) {
            (try ReadingStateIO.textIfAny(bookID: old, container: container),
             try ReadingStateIO.fullText(bookID: new, container: container))
        }.value
        var state = try readingState(of: old, text: oldText)
        var resolved: ReadingStateIO.Resolved?
        for _ in 0 ..< 5 {
            let placed = state
            resolved = await Task.detached(priority: .userInitiated) {
                ReadingStateIO.resolve(placed, in: newText as NSString)
            }.value
            state = try readingState(of: old, text: oldText)
            if state == placed { break }
            resolved = nil
        }
        // No waiting from here to the end: nothing can change the old book in between.
        let places = resolved ?? ReadingStateIO.resolve(state, in: newText as NSString)
        guard let book = store.book(id: new) else { throw BookImportError.unreadable("The new version is no longer in the library.") }
        let context = container.mainContext
        do {
            book.deletionPending = false
            try ReadingStateIO.write(state, resolved: places, to: book, in: context, options: .details, photoFolder: importer.coverFolder)
        } catch {
            context.rollback()
            throw error
        }
        return bookWasReplaced(old, by: new)
    }

    /// What the reader has done with the book up to now, also what the feed has not saved yet.
    private func readingState(of bookID: UUID, text: String?) throws -> BookState {
        feed.settleNow()
        store.save()
        guard store.book(id: bookID)?.deletionPending == false,
              let state = try ReadingStateIO.capture(bookID: bookID, in: container.mainContext, text: text.map { $0 as NSString }, photoFolder: importer.coverFolder)
        else { throw BookImportError.replacedBookGone }
        return state
    }

    /// The new version takes the old one's shelves and One book selection; the old one goes.
    private func bookWasReplaced(_ old: UUID, by new: UUID) -> Task<Void, Never>? {
        shelves.replaceEverywhere(old, with: new)
        readingList.replaceEverywhere(old, with: new)
        readingPlans.replaceEverywhere(old, with: new)
        let defaults = UserDefaults.standard
        if defaults.string(forKey: "singleBookID") == old.uuidString {
            defaults.set(new.uuidString, forKey: "singleBookID")
        }
        let chosen = FeedModeChoice.bookIDs(from: defaults.string(forKey: FeedModeChoice.chosenBooksKey) ?? "")
        if chosen.contains(old) {
            defaults.set(FeedModeChoice.storage(chosen.map { $0 == old ? new : $0 }), forKey: FeedModeChoice.chosenBooksKey)
        }
        feed.bookWasReplaced(old, by: new)
        return deleteBook(id: old)
    }

    /// Queues files and shows the Library, where their progress and errors appear. A folder
    /// queues the book files inside it and its subfolders; books already in the library are
    /// skipped without an error.
    func importFiles(_ urls: [URL]) {
        guard !urls.isEmpty else { return }
        selectedTab = .library
        var files: [URL] = []
        var skipped: [String] = []
        /// Kindle, Word and other files to convert to EPUB: the folder each was found in (nil
        /// for a file chosen on its own).
        var convertible: [(url: URL, scope: URL?)] = []
        for url in urls {
            let accessing = url.startAccessingSecurityScopedResource()
            let isFolder = (try? url.resourceValues(forKeys: [.isDirectoryKey]))?.isDirectory == true
                && url.pathExtension.lowercased() != "rtfd" && url.pathExtension.lowercased() != "epub"
            let contents = isFolder ? FolderScan.contents(of: url, includingNotDownloaded: false) : nil
            if accessing { url.stopAccessingSecurityScopedResource() }
            guard let contents else {
                if EPUBConverter.needsConversion(url) {
                    convertible.append((url, nil))
                } else {
                    files.append(url)
                }
                continue
            }
            let found = contents.books.map(\.url)
            convertible += contents.convertible.map { ($0.url, url) }
            skipped += contents.others.map { FolderScan.relativePath(of: $0, in: url) }
            skipped += contents.unreadable.map { FolderScan.relativePath(of: $0.url, in: url) + "/" }
            if found.isEmpty && contents.convertible.isEmpty {
                errorMessage = "The folder \u{201C}\(url.lastPathComponent)\u{201D} has no EPUB, PDF, text, Markdown, HTML, RTF, Kindle or Word files."
            }
            importer.enqueue(found, scope: url, skipsDuplicates: true)
        }
        if !skipped.isEmpty {
            let names = skipped.prefix(8).joined(separator: ", ")
            let more = skipped.count > 8 ? " and \(skipped.count - 8) more" : ""
            let note = "\(skipped.count) files were skipped: Bookscroll reads EPUB, PDF, text, Markdown, HTML and RTF, and converts Kindle, Word, OpenDocument, FictionBook and RTFD files to EPUB; these are other formats (or folders that could not be read): \(names)\(more)."
            errorMessage = errorMessage.map { $0 + "\n\n" + note } ?? note
        }
        importer.enqueue(files)
        confirmConversion(of: convertible.map(\.url)) { [weak self] convert in
            guard let self else { return }
            guard convert else {
                // "Open in" copies of files that are not imported are removed.
                for item in convertible where item.scope == nil { FileStaging.removeIfInboxCopy(item.url) }
                return
            }
            var scopes: [URL?] = []
            for item in convertible where !scopes.contains(item.scope) { scopes.append(item.scope) }
            for scope in scopes {
                let group = convertible.filter { $0.scope == scope }.map(\.url)
                if let scope {
                    self.importer.enqueue(group, scope: scope, skipsDuplicates: true)
                } else {
                    self.importer.enqueue(group)
                }
            }
        }
    }

    @ObservationIgnored private var lastLibraryChange = Date.distantPast
    @ObservationIgnored private var pendingLibraryChange: Task<Void, Never>?

    /// A book finished importing. The first book of a bulk import shows at once; while more
    /// files wait, the library (feed, marks, covers, search) is read again at most every two
    /// seconds, and once more when the last file is done.
    private func importedBook(now: Date = .now) {
        if !importer.hasQueuedWork || now.timeIntervalSince(lastLibraryChange) >= 2 {
            libraryDidChange()
            return
        }
        guard pendingLibraryChange == nil else { return }
        pendingLibraryChange = Task { [weak self] in
            try? await Task.sleep(for: .seconds(2))
            guard !Task.isCancelled, let self, self.pendingLibraryChange != nil else { return }
            self.libraryDidChange()
        }
    }

    func libraryDidChange(resetsList: Bool = true) {
        pendingLibraryChange?.cancel()
        pendingLibraryChange = nil
        lastLibraryChange = .now
        store.invalidateBooks()
        libraryVersion += 1
        if resetsList { libraryListVersion += 1 }
        feed.reloadBooks()
        marks.reload()
        refreshCoverChoices()
        syncSearchIndex()
        schedulePlatformRefresh()
    }

    // MARK: Reading, widgets, Spotlight, Live Activity

    /// The feed moved past `reads` characters per book, of which `readCharacters` were read
    /// (not skimmed).
    /// The book read most in the last move, for the Live Activity when the feed settles.
    @ObservationIgnored private var activityBookID: UUID?

    private func didRead(_ reads: [UUID: Int], readCharacters: Int, at date: Date) {
        stats.record(characters: reads.values.reduce(0, +), readCharacters: readCharacters, at: date)
        if let bookID = reads.max(by: { ($0.value, $0.key.uuidString) < ($1.value, $1.key.uuidString) })?.key {
            activityBookID = bookID
        }
    }

    /// The feed stopped moving after the place moved: the place is saved (`FeedViewModel`);
    /// the stats file and the Live Activity are brought up to date here, not during a swipe.
    private func feedSettled() {
        stats.saveIfNeeded()
        guard let bookID = activityBookID, let book = store.book(id: bookID) else { return }
        activityBookID = nil
        readingActivity.reading(
            ReadingActivityAttributes(bookID: book.id, title: book.title, author: book.author),
            state: activityState(for: book)
        )
    }

    private func activityState(for book: Book) -> ReadingActivityAttributes.ContentState {
        ReadingActivityAttributes.ContentState(
            percent: TextUtils.percent(book.positionOffset, of: book.totalCharacters),
            minutesToday: Int((stats.day(.now).seconds / 60).rounded()),
            timeLeft: "about \(ReadingStats.formatDuration(stats.timeToRead(characters: book.totalCharacters - book.positionOffset))) left",
            isPaused: false
        )
    }

    /// The app is in front again.
    func sceneDidBecomeActive() {
        feed.setCovered(selectedTab != .feed)
        folderSync.syncInBackground()
        readingActivity.endAll()
    }

    /// The app left the front: save and stop counting time. In the background, also show the
    /// Live Activity as paused and bring the widgets and Spotlight up to date.
    func sceneDidLeaveForeground(toBackground: Bool) {
        feed.setCovered(true)
        feed.settleNow()
        store.save()
        stats.pause()
        guard toBackground else { return }
        readingActivity.pause()
        refreshPlatform()
    }

    @ObservationIgnored private var platformRefresh: Task<Void, Never>?

    /// Refreshes the widgets and Spotlight after the library settles (imports come in bursts).
    func schedulePlatformRefresh(delay: Duration = .seconds(2)) {
        platformRefresh?.cancel()
        platformRefresh = Task { [weak self] in
            try? await Task.sleep(for: delay)
            guard !Task.isCancelled else { return }
            self?.refreshPlatform()
        }
    }

    @ObservationIgnored private var platformRun: Task<Void, Never>?

    /// Brings the widgets and Spotlight up to date. The book list is read here; the text at the
    /// reader's place, the highlights and the cover files are read off the main thread.
    /// Returns the run, so callers (tests) can wait for it.
    @discardableResult
    func refreshPlatform(now: Date = .now) -> Task<Void, Never>? {
        platformRefresh?.cancel()
        guard platformEnabled else { return nil }
        let books = store.allBooks()
        let facts = Self.widgetFacts(books)
        let current = WidgetContent.currentBook(facts)
        let currentBook = current.flatMap { store.feedBook(id: $0.id) }
        let covers = books.map { (id: $0.id, shows: $0.showsCover) }
        let bookFacts = books.map { book in
            SpotlightContent.BookFacts(
                id: book.id, title: book.title, author: book.author,
                percent: TextUtils.percent(book.positionOffset, of: book.totalCharacters),
                isFinished: book.finishedAt != nil, thumbnail: nil
            )
        }
        let marks = marks.index.all
        let table = feedBookTable()
        let folder = CoverCache.shared.folder
        let previous = platformRun
        // The app may be leaving the front: finish this short job before it is suspended.
        let assertion = UIApplication.shared.beginBackgroundTask(withName: "Widgets and Spotlight")
        let run = Task { [weak self] in
            await previous?.value
            let read = await self?.reader.run(priority: .utility) { context in
                (
                    upNext: currentBook.map { LibraryLists.upNext(book: $0, offset: current?.positionOffset ?? 0, in: context) } ?? "",
                    highlights: LibraryLists.highlights(marks: marks, books: table, limit: SpotlightContent.highlightLimit, in: context),
                    thumbnails: covers.map { $0.shows ? CoverStore.thumbnailURL(bookID: $0.id, in: folder) : nil }
                )
            }
            if let self, let read {
                self.widgets.update(self.snapshot(current: current, upNext: read.upNext, now: now))
                let withCovers = zip(bookFacts, read.thumbnails).map { facts, thumbnail in
                    SpotlightContent.BookFacts(
                        id: facts.id, title: facts.title, author: facts.author, percent: facts.percent,
                        isFinished: facts.isFinished, thumbnail: thumbnail
                    )
                }
                self.spotlight.update(Self.spotlightEntries(books: withCovers, highlights: read.highlights))
            }
            if assertion != .invalid { UIApplication.shared.endBackgroundTask(assertion) }
        }
        platformRun = run
        return run
    }

    private static func widgetFacts(_ books: [Book]) -> [WidgetContent.BookFacts] {
        books.map {
            WidgetContent.BookFacts(
                id: $0.id, title: $0.title, author: $0.author, totalCharacters: $0.totalCharacters,
                positionOffset: $0.positionOffset, lastReadAt: $0.lastReadAt, finishedAt: $0.finishedAt
            )
        }
    }

    private func snapshot(current: WidgetContent.BookFacts?, upNext: String, now: Date) -> WidgetSnapshot {
        WidgetContent.snapshot(
            book: current,
            upNext: upNext,
            timeLeft: current.map { stats.timeToRead(characters: $0.totalCharacters - $0.positionOffset) } ?? 0,
            secondsToday: stats.day(now).seconds,
            streak: stats.streak(until: now),
            now: now
        )
    }

    /// What the widgets show, read on the main context (tests).
    func widgetSnapshot(books: [Book], now: Date = .now) -> WidgetSnapshot {
        let current = WidgetContent.currentBook(Self.widgetFacts(books))
        var upNext = ""
        if let current, let book = store.feedBook(id: current.id) {
            upNext = LibraryLists.upNext(book: book, offset: current.positionOffset, in: store.context)
        }
        return snapshot(current: current, upNext: upNext, now: now)
    }

    /// What Spotlight holds, read on the main context (tests).
    func spotlightEntries(books: [Book]) -> [SpotlightEntry] {
        let bookFacts = books.map { book in
            SpotlightContent.BookFacts(
                id: book.id,
                title: book.title,
                author: book.author,
                percent: TextUtils.percent(book.positionOffset, of: book.totalCharacters),
                isFinished: book.finishedAt != nil,
                thumbnail: CoverCache.shared.thumbnailURL(for: book.id)
            )
        }
        let highlights = LibraryLists.highlights(marks: marks.index.all, books: feedBookTable(), limit: SpotlightContent.highlightLimit, in: store.context)
        return Self.spotlightEntries(books: bookFacts, highlights: highlights)
    }

    private static func spotlightEntries(books: [SpotlightContent.BookFacts], highlights: [HighlightItem]) -> [SpotlightEntry] {
        let highlightFacts = highlights.map {
            SpotlightContent.HighlightFacts(id: $0.id, bookTitle: $0.bookTitle, bookAuthor: $0.bookAuthor, text: $0.text)
        }
        return SpotlightContent.entries(books: books, highlights: highlightFacts)
    }

    // MARK: Links

    /// Opens a place from a widget, the Live Activity, Spotlight or a shortcut.
    func open(_ link: AppLink) {
        shareRequest = nil
        jumpRequest = nil
        switch link {
        case .continueReading:
            let facts = store.allBooks().map {
                WidgetContent.BookFacts(
                    id: $0.id, title: $0.title, author: $0.author, totalCharacters: $0.totalCharacters,
                    positionOffset: $0.positionOffset, lastReadAt: $0.lastReadAt, finishedAt: $0.finishedAt
                )
            }
            if let book = WidgetContent.currentBook(facts) {
                jump(bookID: book.id, offset: book.positionOffset)
            } else {
                readerRequest = nil
                selectedTab = .feed
            }
        case let .book(id):
            guard let book = store.book(id: id), !book.deletionPending else {
                errorMessage = "That book is no longer in your library."
                return
            }
            jump(bookID: id, offset: book.positionOffset)
        case let .highlight(id):
            guard let mark = marks.index.all.first(where: { $0.id == id }) else {
                errorMessage = "That highlight is no longer in your library."
                return
            }
            readerRequest = nil
            selectedTab = .saved
            openReader(bookID: mark.bookID, charStart: mark.charStart, charEnd: mark.charEnd)
        }
    }

    /// A Spotlight result was opened.
    func openSpotlightItem(_ identifier: String) {
        guard let link = AppLink(spotlightID: identifier) else { return }
        open(link)
    }

    /// Hides the book at once (Library, Feed, Saved) and deletes its rows off the main thread.
    /// Returns the background deletion, so callers (tests) can wait for it.
    @discardableResult
    func deleteBook(id: UUID) -> Task<Void, Never>? {
        deleteBooks(ids: [id])
    }

    /// Deletes several books as one change: one save hides them all, the feed and marks update
    /// once, one background task removes their rows in turn, and the app refreshes once at the
    /// end. Returns nil when none of them is left to delete.
    @discardableResult
    func deleteBooks(ids: [UUID]) -> Task<Void, Never>? {
        var seen = Set<UUID>()
        let targets = ids.filter { seen.insert($0).inserted && store.book(id: $0)?.deletionPending == false }
        guard !targets.isEmpty else { return nil }
        store.markForDeletion(ids: targets)
        feed.removeBooks(Set(targets))
        marks.reload()
        return runDeletion(of: targets)
    }

    @discardableResult
    private func runDeletion(of ids: [UUID]) -> Task<Void, Never> {
        let container = self.container
        let storeURL = storageLocations.database
        return Task {
            let results: [UUID: Result<Void, Error>] = await Task.detached(priority: .userInitiated) {
                let context = ModelContext(container)
                context.autosaveEnabled = false
                var results: [UUID: Result<Void, Error>] = [:]
                for id in ids {
                    results[id] = Result { try BookDeleter.delete(bookID: id, in: context) }
                }
                // The books' space goes back to the phone (see `LibraryCompactor`), once.
                if let storeURL { LibraryCompactor.releaseFreePages(storeURL: storeURL) }
                return results
            }.value
            let failed = ids.filter { if case .failure = results[$0] { return true } else { return false } }
            if let first = failed.first, case let .failure(error) = results[first] {
                errorMessage = failed.count == 1
                    ? "The book could not be deleted: \(error.localizedDescription)"
                    : "\(failed.count) books could not be deleted: \(error.localizedDescription)"
            }
            for id in ids {
                store.forgetBook(id: id)
                shelves.removeEverywhere(id)
                readingList.removeEverywhere(id)
                readingPlans.removeEverywhere(id)
                CoverStore.removeAll(bookID: id, in: CoverCache.shared.folder)
                CoverCache.shared.invalidate(id)
                BookImageStore.remove(bookID: id, in: BookImageCache.shared.root)
                BookImageCache.shared.invalidate(id)
                // Only once the rows are gone: a book whose deletion failed still needs its text.
                if case .success = results[id] { BookTextStore.remove(bookID: id) }
            }
            libraryDidChange(resetsList: false)
        }
    }

    // MARK: Backup

    /// A backup of every book's reading state and the shelves, as JSON.
    func makeBackup(now: Date = .now) async throws -> Data {
        store.save()
        let ids = store.allBooks().map(\.id)
        let shelfList = shelves.shelves
        let readingSets = readingList.sets.map { (name: readingList.displayName(of: $0), bookIDs: $0.bookIDs) }
        let plans = readingPlans.plans.map { (name: $0.name, bookIDs: $0.bookIDs) }
        let days = stats.days
        let container = self.container
        let folder = CoverCache.shared.folder
        return try await Task.detached(priority: .userInitiated) {
            let context = ModelContext(container)
            var states: [BookState] = []
            var indexByID: [UUID: Int] = [:]
            for id in ids {
                guard let state = try ReadingStateIO.capture(bookID: id, in: context, photoFolder: folder) else { continue }
                indexByID[id] = states.count
                states.append(state)
            }
            let shelves = shelfList.map { shelf in
                LibraryBackup.ShelfBackup(name: shelf.name, books: shelf.bookIDs.compactMap { indexByID[$0] })
            }
            let sets = readingSets.map { set in
                LibraryBackup.ShelfBackup(name: set.name, books: set.bookIDs.compactMap { indexByID[$0] })
            }
            let planBackups = plans.map { plan in
                LibraryBackup.ShelfBackup(name: plan.name, books: plan.bookIDs.compactMap { indexByID[$0] })
            }
            return try LibraryBackup(createdAt: now, books: states, shelves: shelves, readingList: sets, readingPlans: planBackups, stats: days).encoded()
        }.value
    }

    /// Restores a backup file picked in Files.
    func restoreBackup(from url: URL) async throws -> RestoreSummary {
        let accessing = url.startAccessingSecurityScopedResource()
        defer { if accessing { url.stopAccessingSecurityScopedResource() } }
        let data: Data
        do {
            data = try Data(contentsOf: url)
        } catch {
            throw BookImportError.unreadable("The file could not be opened.")
        }
        return try await restore(try LibraryBackup.decode(data))
    }

    /// Puts each backed-up book's state on the matching library book (see
    /// `LibraryBackup.match`): place, finish, Mix settings, details, photo; marks it does not
    /// have yet are added. A book read after the backup keeps its place, so a second restore
    /// (after importing books that were missing) does not move the others back. Shelves are made, or books are added to a shelf of the same name.
    func restore(_ backup: LibraryBackup) async throws -> RestoreSummary {
        store.save()
        let library = store.allBooks().map {
            LibraryBackup.LibraryBook(id: $0.id, title: $0.title, author: $0.author, format: $0.formatRaw, totalCharacters: $0.totalCharacters)
        }
        let found = LibraryBackup.match(backup.books, to: library)
        let states = backup.books
        let container = self.container
        // Finding the places reads every book's text: off the main thread.
        let resolved: [(index: Int, id: UUID, resolved: ReadingStateIO.Resolved)] = try await Task.detached(priority: .userInitiated) {
            let context = ModelContext(container)
            var output: [(index: Int, id: UUID, resolved: ReadingStateIO.Resolved)] = []
            for (index, match) in found.enumerated() {
                guard let id = match else { continue }
                var descriptor = FetchDescriptor<Book>(predicate: #Predicate { $0.id == id })
                descriptor.fetchLimit = 1
                guard let book = try context.fetch(descriptor).first else { continue }
                let text: NSString
                do {
                    text = try ReadingStateIO.fullText(of: book, in: context)
                } catch BookImportError.textMissing(_) {
                    continue
                }
                // Matched by format and length only: the words must be the same too.
                let state = states[index]
                guard (state.title == book.title && state.author == book.author) || ReadingStateIO.isSameText(state, text) else { continue }
                output.append((index, id, ReadingStateIO.resolve(state, in: text)))
            }
            return output
        }.value

        // The library book of each book in the backup; nil when there is none.
        var matches = [UUID?](repeating: nil, count: states.count)
        for item in resolved { matches[item.index] = item.id }

        // Written on the main context, so the books the app holds show the new values.
        let folder = CoverCache.shared.folder
        for item in resolved {
            guard let book = store.book(id: item.id) else { continue }
            try ReadingStateIO.write(states[item.index], resolved: item.resolved, to: book, in: container.mainContext, options: [.details, .keepsNewerPlace], photoFolder: folder)
            if states[item.index].photo != nil { CoverCache.shared.invalidate(item.id) }
        }
        var shelfCount = 0
        for shelf in backup.shelves {
            let ids = shelf.books.compactMap { $0 >= 0 && $0 < matches.count ? matches[$0] : nil }
            if let existing = shelves.shelves.first(where: { $0.name.caseInsensitiveCompare(shelf.name) == .orderedSame }) {
                shelves.add(ids, to: existing.id)
            } else {
                shelves.create(name: shelf.name, bookIDs: ids)
            }
            shelfCount += 1
        }
        // Reading list sets go at the end; books already in the list stay in their set.
        for set in backup.readingList ?? [] {
            let ids = set.books.compactMap { $0 >= 0 && $0 < matches.count ? matches[$0] : nil }
                .filter { readingList.set(containing: $0) == nil }
            readingList.addSet(name: set.name, bookIDs: ids)
        }
        // Reading plans: a plan of the same name takes the backup's books (it was restored
        // before); otherwise a new plan.
        for plan in backup.readingPlans ?? [] {
            let ids = plan.books.compactMap { $0 >= 0 && $0 < matches.count ? matches[$0] : nil }
            guard !ids.isEmpty else { continue }
            if let existing = readingPlans.plans.first(where: { $0.name.caseInsensitiveCompare(plan.name) == .orderedSame }) {
                let extra = existing.bookIDs.filter { !ids.contains($0) }
                readingPlans.setBooks(ids + extra, of: existing.id)
            } else {
                readingPlans.add(name: plan.name, bookIDs: ids)
            }
        }
        if let days = backup.stats { stats.restore(days) }
        libraryDidChange()
        feed.reloadFromLibrary()
        let missing = zip(backup.books, matches).filter { $0.1 == nil }.map(\.0.title)
        return RestoreSummary(restored: resolved.count, missing: missing, shelves: shelfCount)
    }

    // MARK: Storage

    /// Where the library, the search index and the covers are kept.
    var storageLocations: StorageReport.Locations {
        let configuration = container.configurations.first
        let database = configuration.flatMap { $0.isStoredInMemoryOnly ? nil : $0.url }
        return StorageReport.Locations(database: database, searchIndex: searchIndex?.fileURL, covers: CoverCache.shared.folder, bookImages: BookImageCache.shared.root, bookText: BookTextStore.directory)
    }

    /// Measures the space the app uses, off the main thread.
    func storageReport() async -> StorageReport {
        let books = store.storageFacts()
        let locations = storageLocations
        return await Task.detached(priority: .userInitiated) {
            StorageReport.measure(books: books, at: locations)
        }.value
    }

    func openReader(for post: FeedPost) {
        openReader(bookID: post.bookID, charStart: post.segment.charStart, charEnd: post.segment.charEnd)
    }

    /// Opens the reader around `charStart..<charEnd` (a post, a highlight or a search result).
    func openReader(bookID: UUID, charStart: Int, charEnd: Int) {
        guard let book = store.feedBook(id: bookID) else { return }
        let model = ContextReaderModel(
            store: store,
            book: book,
            charStart: charStart,
            charEnd: charEnd,
            reader: reader
        )
        readerRequest = ReaderRequest(model: model)
    }

    /// Opens the book in One book mode at `offset` (Jump to: start, percent, chapter).
    func jump(bookID: UUID, offset: Int) {
        readerRequest = nil
        jumpRequest = nil
        // In a reading plan, a jump in the book the plan reads now stays in the plan.
        if case .plan = feed.mode, feed.planBookID == bookID {
            feed.jump(bookID: bookID, offset: offset)
            selectedTab = .feed
            return
        }
        let defaults = UserDefaults.standard
        // The reader's own choice ends a Focus shelf, as in the feed menu: the shelf would
        // take the feed back at once.
        FocusFeed.set(shelfID: nil, defaults: defaults)
        defaults.set("single", forKey: "feedMode")
        defaults.set(bookID.uuidString, forKey: "singleBookID")
        feed.configure(style: feed.style, mode: .single(bookID), wordLimit: feed.wordLimit)
        feed.jump(bookID: bookID, offset: offset)
        selectedTab = .feed
    }

    func presentJump(bookID: UUID) {
        readerRequest = nil
        shareRequest = nil
        jumpRequest = JumpRequest(bookID: bookID)
    }

    /// The paragraphs around a post, for the long-press preview.
    func peek(for post: FeedPost) -> PeekContent? {
        guard let book = store.feedBook(id: post.bookID) else { return nil }
        let covered = store.segmentsOverlapping(start: post.segment.charStart, end: post.segment.charEnd, book: book, style: .paragraph, limit: 8)
        guard let first = covered.first, let last = covered.last else { return nil }
        return PeekContent(
            bookTitle: post.bookTitle,
            progressLine: post.fullProgressLine,
            before: store.segments(book: book, style: .paragraph, before: first.index, limit: 2),
            post: covered,
            after: store.segments(book: book, style: .paragraph, from: last.index + 1, limit: 2),
            highlight: post.segment.charStart..<post.segment.charEnd
        )
    }

    func continueInFeed(bookID: UUID, offset: Int) {
        readerRequest = nil
        feed.jump(bookID: bookID, offset: offset)
        if feed.posts.first?.bookID != bookID {
            // The feed cannot show this book (another book in One book mode, a shelf or set
            // without it, hidden from Mix): it opens in One book mode instead of the button
            // seeming to do nothing.
            jump(bookID: bookID, offset: offset)
            return
        }
        selectedTab = .feed
    }

    /// Everything a post row can do, wired to this model.
    func actions(for post: FeedPost) -> PostActions {
        let bookID = post.bookID
        return PostActions(
            // Only the weight: a view that reads the book's place is drawn again at each save.
            bookFeedWeight: store.book(id: bookID)?.feedWeight ?? 1,
            bookmark: { [weak self] in self?.marks.toggle(.bookmark, post) },
            addBookmark: { [weak self] in self?.marks.addBookmark(post) },
            setBookmarkColor: { [weak self] color in self?.marks.setBookmarkColor(color, post) },
            open: { [weak self] in self?.openReader(for: post) },
            shareText: { [weak self] in self?.shareText(post) },
            shareImage: { [weak self] in self?.shareImage(post) },
            copy: { [weak self] withCitation in self?.copy(post, withCitation: withCitation) },
            hideFromMix: { [weak self] in self?.setHiddenFromMix(true, bookID: bookID) },
            snooze: { [weak self] days in self?.snooze(bookID: bookID, days: days) },
            setWeight: { [weak self] weight in self?.setFeedWeight(weight, bookID: bookID) },
            peek: { [weak self] in self?.peek(for: post) },
            lookUp: { [weak self] in self?.lookUpPost = post },
            continueHere: { [weak self] in self?.continueInFeed(bookID: bookID, offset: post.segment.charStart) },
            highlight: { [weak self] in self?.marks.toggleHighlight(post) }
        )
    }

    /// Copies the post text, or the text with title, author, chapter and percent.
    func copy(_ post: FeedPost, withCitation: Bool) {
        UIPasteboard.general.string = withCitation ? ShareFormatter.citation(post) : post.segment.text
        UINotificationFeedbackGenerator().notificationOccurred(.success)
        UIAccessibility.post(notification: .announcement, argument: "Copied")
    }

    func shareText(_ post: FeedPost) {
        shareRequest = ShareRequest(items: [ShareFormatter.quote(post)])
    }

    /// Opens the share card sheet: the post as an image, in a style the reader picks.
    func shareImage(_ post: FeedPost) {
        readerRequest = nil
        shareCardRequest = ShareCardRequest(content: ShareCardContent(post))
    }

    func shareImage(_ item: HighlightItem) {
        shareCardRequest = ShareCardRequest(content: ShareCardContent(
            text: item.text, title: item.bookTitle, author: item.bookAuthor, chapter: item.chapter, percent: item.percent,
            bookID: item.mark.bookID
        ))
    }

    private func feedBookTable() -> [UUID: FeedBook] {
        Dictionary(uniqueKeysWithValues: store.feedBooks().map { ($0.id, $0) })
    }

    /// Posts for the Saved tab, newest mark first, in the current post style. With `color`,
    /// only bookmarks of that colour. On the main context (tests); the Saved tab uses
    /// `loadSavedPosts`.
    func savedPosts(filter: SavedFilter, style: PostStyle, color: MarkColor? = nil) -> [FeedPost] {
        LibraryLists.savedPosts(marks: marks.index.all, books: feedBookTable(), filter: filter, style: style, color: color, in: store.context)
    }

    /// `savedPosts`, read off the main thread.
    func loadSavedPosts(filter: SavedFilter, style: PostStyle, color: MarkColor? = nil) async -> [FeedPost] {
        let marks = marks.index.all
        let books = feedBookTable()
        return await reader.run { LibraryLists.savedPosts(marks: marks, books: books, filter: filter, style: style, color: color, in: $0) }
    }

    /// Number of bookmarks of each colour (books being deleted are left out).
    func bookmarkCounts() -> [MarkColor: Int] {
        LibraryLists.bookmarkCounts(marks: marks.index.all, bookIDs: Set(store.feedBooks().map(\.id)))
    }

    /// Highlights for the Saved tab, newest first, with the exact highlighted text. On the
    /// main context (tests); the Saved tab uses `loadHighlights`.
    func highlights() -> [HighlightItem] {
        LibraryLists.highlights(marks: marks.index.all, books: feedBookTable(), in: store.context)
    }

    /// `highlights`, read off the main thread.
    func loadHighlights(limit: Int = .max) async -> [HighlightItem] {
        let marks = marks.index.all
        let books = feedBookTable()
        return await reader.run { LibraryLists.highlights(marks: marks, books: books, limit: limit, in: $0) }
    }

    func copyHighlight(_ item: HighlightItem) {
        UIPasteboard.general.string = ShareFormatter.citation(
            text: item.text, title: item.bookTitle, author: item.bookAuthor, chapter: item.chapter, percent: item.percent
        )
        UINotificationFeedbackGenerator().notificationOccurred(.success)
        UIAccessibility.post(notification: .announcement, argument: "Copied")
    }

    // MARK: Search

    /// Paragraphs in any book that contain every word of `query`, best matches first. On the
    /// main context (tests); the Library uses `loadSearch`.
    func searchText(_ query: String, limit: Int = 50) -> [TextSearchResult] {
        LibraryLists.searchResults(query, index: searchIndex, books: feedBookTable(), limit: limit, in: store.context)
    }

    /// Library search off the main thread: books by title or author, and paragraphs. The
    /// index can be busy adding a book; the search waits for it there, not on the main thread.
    func loadSearch(_ query: String, limit: Int = 50) async -> (books: [FeedBook], paragraphs: [TextSearchResult]) {
        let books = store.feedBooks()
        let index = searchIndex
        return await reader.run { context in
            let table = Dictionary(uniqueKeysWithValues: books.map { ($0.id, $0) })
            return (
                books: LibraryLists.matchingBooks(query, in: books),
                paragraphs: LibraryLists.searchResults(query, index: index, books: table, limit: limit, in: context)
            )
        }
    }
}
