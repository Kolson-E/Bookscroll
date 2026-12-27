import Foundation
import Observation
import QuartzCore
import SwiftUI
import UIKit

@MainActor
@Observable
final class FeedViewModel {
    private let store: LibraryStore
    /// One book mode: the book's next posts, read ahead in the background.
    @ObservationIgnored let prefetcher: SegmentPrefetcher
    @ObservationIgnored private var engine: FeedEngine?
    @ObservationIgnored private var configured = false

    private(set) var posts: [FeedPost] = []
    private(set) var isAtEnd = false
    /// One book mode: the post with the "you were here" line on top (`FeedEngine.resumeLineID`).
    private(set) var resumeLineID: String?
    private(set) var books: [FeedBook] = []
    private(set) var style: PostStyle = .paragraph
    private(set) var mode: FeedMode = .mix
    private(set) var wordLimit: WordLimit = .off
    /// Book of the top post in Mix, so Mix opens on the same post after a mode switch or a
    /// relaunch.
    @ObservationIgnored private let defaults: UserDefaults
    static let mixTopBookKey = "mixTopBookID"
    /// Called with the characters the feed moved past in each book (Live Activity), how
    /// many of them were read rather than skimmed (reading stats), and when. Called when the
    /// feed settles, once for each step, in order.
    @ObservationIgnored var onRead: (([UUID: Int], Int, Date) -> Void)?
    /// How long each post was on screen while the feed was still or slow.
    @ObservationIgnored let exposure = ReadingExposure()
    /// The clock for `exposure`.
    @ObservationIgnored var now: () -> TimeInterval = { CACurrentMediaTime() }
    /// Called with the books whose last post the reader scrolled past.
    @ObservationIgnored var onReachedEnd: (([UUID]) -> Void)?
    /// Called once the feed has stood still for `settleDelay` after the reading place moved:
    /// the place is saved then (and the app saves its stats and updates the Live Activity),
    /// never in the middle of a swipe. A save during a swipe made the next post stutter after
    /// a pause on a post.
    @ObservationIgnored var onSettled: (() -> Void)?
    static let settleDelay: TimeInterval = 1.5
    @ObservationIgnored private var settleTask: Task<Void, Never>?
    /// When the feed last moved (`now` clock).
    @ObservationIgnored private var lastMotion: TimeInterval = 0
    /// What the swipe changed, kept in memory until the feed settles. Nothing in the library,
    /// the stats or the settings changes while a post moves: each such change makes SwiftUI
    /// update the views that show it (the Library list sorts by last read, its rows show the
    /// time left), and that work took frames from the swipe.
    @ObservationIgnored private var pendingPositions: [UUID: Int] = [:]
    @ObservationIgnored private var pendingReads: [(reads: [UUID: Int], readCharacters: Int, date: Date)] = []
    @ObservationIgnored private var pendingFinished: [UUID] = []
    @ObservationIgnored private var pendingTopBook: UUID?
    /// Top visible post, bound to the scroll view.
    var scrolledID: String? { didSet { updateTopBook() } }
    /// The book of the top post. It changes far less often than `scrolledID`, so what shows it
    /// (the title, the toolbar) is not drawn again at every post that scrolls by.
    private(set) var topBookID: UUID?
    /// Earlier posts load once the feed shows a post this near the first one, while it stands
    /// still; at `earlierLimit` they load at once.
    static let earlierMargin = 40
    static let earlierLimit = 3
    /// Posts put above the list at a time: more than one flick passes.
    static let earlierPageSize = 60
    static let earlierStillTime: TimeInterval = 0.15
    /// Long sessions: once more than `asideLimit` posts above the one at the top of the screen
    /// have their text in memory, only the nearest `keptAbove` keep it. The text is read again
    /// in the background before the reader scrolls up to it.
    static var keptAbove = 300
    static var asideLimit = 500
    /// The posts whose text is read again around a post that came on screen: before and after it.
    static let readAgainBefore = 120
    static let readAgainAfter = 30
    /// Where on the list the text was read again last.
    @ObservationIgnored private var readAgainIndex: Int?
    /// Leaving the feed: the place is saved this long after the other tab came on screen.
    static let saveDelay: TimeInterval = 0.6
    @ObservationIgnored private var saveTask: Task<Void, Never>?
    /// Time for a list that was just built to come on screen, before posts go above it.
    static let earlierStartDelay: TimeInterval = 0.1
    @ObservationIgnored private var earlierTask: Task<Void, Never>?
    /// One book and plan mode: the chapters of the top post's book, for the chapter under the title.
    private(set) var chapterTable: [ChapterEntry] = []
    /// The book `chapterTable` belongs to.
    @ObservationIgnored private var chapterTableBookID: UUID?
    /// Settings › "Scroll back through the book": One book mode loads earlier posts back to the
    /// start of the book, not only to the start of the chapter.
    @ObservationIgnored var scrollsBack: @MainActor () -> Bool = { AppSettings.shared.scrollBackInOneBook }

    init(store: LibraryStore, defaults: UserDefaults = .standard) {
        self.store = store
        self.defaults = defaults
        self.prefetcher = SegmentPrefetcher(store: store)
        prefetcher.onPrefetched = { [weak self] batch in self?.prefetched(batch) }
    }

    /// One book mode: the chapter of the post at the top of the screen and the place in it.
    var chapterPlace: ChapterPlace? {
        guard mode.readsInOrder, let top = topPost else { return nil }
        let chapters = top.bookID == chapterTableBookID ? chapterTable : []
        return ChapterPlace.at(offset: top.segment.charStart, chapters: chapters, total: top.bookTotalCharacters, label: top.segment.chapter)
    }

    /// The post at the top of the screen (the first post before the feed scrolls).
    private var topPost: FeedPost? {
        if let id = scrolledID, let index = engine?.index(ofPost: id), posts.indices.contains(index) {
            return posts[index]
        }
        return posts.first
    }

    /// Plan mode: the book of the post at the top of the screen, the one being read.
    var planBookID: UUID? {
        guard case .plan = mode else { return nil }
        return topBookID
    }

    private func updateTopBook() {
        let id = topPost?.bookID
        if id != topBookID { topBookID = id }
    }

    /// Loads the chapters of the top post's book when that book changed (plan mode moves
    /// from book to book).
    private func updateChapterTable() {
        let bookID: UUID?
        switch mode {
        case let .single(id): bookID = id
        case .plan: bookID = topPost?.bookID
        case .mix, .shelf, .readingList: bookID = nil
        }
        guard bookID != chapterTableBookID else { return }
        chapterTableBookID = bookID
        chapterTable = bookID.map { store.chapters(bookID: $0) } ?? []
    }

    /// The feed reads the reading list.
    var showsReadingList: Bool {
        if case .readingList = mode { return true }
        return false
    }

    var title: String {
        switch mode {
        case let .single(id):
            return books.first { $0.id == id }?.title ?? "Feed"
        case let .shelf(shelf):
            return shelf.name
        case let .plan(plan):
            // The book being read; the mode menu names the plan.
            return books.first { $0.id == topBookID }?.title ?? plan.name
        case let .readingList(list):
            // The set of the post at the top of the screen.
            return topBookID.flatMap { list.name(ofSetContaining: $0) } ?? String(localized: "Reading List")
        case .mix:
            return "Feed"
        }
    }

    func configure(style: PostStyle, mode: FeedMode, wordLimit: WordLimit = .off) {
        if configured && style == self.style && mode == self.mode && wordLimit == self.wordLimit { return }
        configured = true
        self.style = style
        self.mode = mode
        self.wordLimit = wordLimit
        rebuild()
    }

    func loadMore() {
        guard let engine, !engine.isAtEnd else { return }
        let before = engine.posts.count
        engine.loadMore()
        sync(new: engine.posts[before...])
    }

    func postAppeared(_ id: String) {
        guard let engine, let index = engine.index(ofPost: id) else { return }
        // The next posts come from memory (`SegmentPrefetcher`), so the next page can load
        // well before the end.
        if index >= engine.posts.count - 20 { loadMore() }
        if index < Self.earlierLimit { loadEarlier() } else if index < Self.earlierMargin { loadEarlierWhenStill() }
        readAgain(around: index)
    }

    /// Loads earlier posts as soon as the feed stands still, long before the reader comes to
    /// the first post. Posts put above the list in the middle of a flick make it stutter.
    private func loadEarlierWhenStill() {
        guard mode.readsInOrder, earlierTask == nil, engine?.hasEarlierPosts == true else { return }
        earlierTask = Task { @MainActor [weak self] in
            while let self, !Task.isCancelled {
                let still = self.now() - self.lastMotion
                if still >= Self.earlierStillTime { break }
                try? await Task.sleep(for: .seconds(Self.earlierStillTime - max(0, still)))
            }
            guard let self, !Task.isCancelled else { return }
            self.earlierTask = nil
            self.loadEarlier()
        }
    }

    /// The list starts at a new place: gets the posts before it ready and, once the list is on
    /// screen, puts them above it. A first post that was already on screen (Mix and One book
    /// mode can start with the same one, and so does a refresh) does not appear again, so
    /// `postAppeared` does not do it. This does not wait for the feed to stand still: at its
    /// first post it cannot scroll up, and quick flicks there keep it bouncing all the time.
    private func startEarlier() {
        prepareEarlier()
        guard mode.readsInOrder, engine?.hasEarlierPosts == true else { return }
        earlierTask?.cancel()
        earlierTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .seconds(Self.earlierStartDelay))
            guard let self, !Task.isCancelled else { return }
            self.earlierTask = nil
            self.loadEarlier()
        }
    }

    /// Reads the posts before the first one in the background (see `loadEarlier`).
    private func prepareEarlier() {
        guard mode.readsInOrder, let place = engine?.earliestPlace else { return }
        prefetcher.prepareEarlier(book: place.book, style: place.style, before: place.index, count: Self.earlierPageSize * 2)
    }

    /// One book mode: puts earlier posts above the list, back to the start of the chapter (or
    /// of the book with "Scroll back through the book"), and keeps the post at the top of the
    /// screen where it is.
    func loadEarlier() {
        guard let engine, mode.readsInOrder else { return }
        let wholeBook = scrollsBack()
        guard wholeBook ? engine.hasEarlierPosts : engine.hasEarlierPostsInChapter else { return }
        let top = scrolledID
        let added = engine.loadEarlier(Self.earlierPageSize, withinChapter: !wholeBook)
        guard added > 0 else { return }
        // This load is the one a waiting task was for.
        cancelEarlier()
        sync(new: engine.posts[..<added])
        scrolledID = top
        prepareEarlier()
    }

    // MARK: Long sessions

    /// Takes the text of the posts far above the screen out of memory (see `keptAbove`), while
    /// the feed stands still. The list stays as long as it is, so nothing on screen moves.
    func setPassedTextAside() {
        guard let engine, let top = scrolledID, now() - lastMotion >= Self.earlierStillTime else { return }
        let aside = engine.setTextAside(above: top, keeping: Self.keptAbove, limit: Self.asideLimit)
        guard !aside.isEmpty else { return }
        readAgainIndex = nil
        sync(new: [])
        FeedBuildCount.setAside(aside.count)
    }

    /// Reads the text of the posts near the one at `index` again in the background, when it
    /// was taken out of memory.
    private func readAgain(around index: Int) {
        guard let engine, engine.posts.indices.contains(index) else { return }
        if let last = readAgainIndex, abs(last - index) < Self.readAgainAfter { return }
        let places = engine.placesWithoutText(in: max(0, index - Self.readAgainBefore)..<index + Self.readAgainAfter)
        guard !places.isEmpty else { return }
        readAgainIndex = index
        prefetcher.prepare(at: places)
    }

    /// The post with its text, for its row.
    func whole(_ post: FeedPost) -> FeedPost {
        guard !post.hasText else { return post }
        let whole = engine?.whole(post) ?? post
        FeedBuildCount.readAgain(post.id, isBlank: !whole.hasText)
        return whole
    }

    /// Called when the top visible post changes. That post and all posts above it count as shown.
    func didScroll(to id: String?) {
        guard let id, let engine else { return }
        if case .plan = mode { updateChapterTable() }
        if mode == .mix, let post = engine.index(ofPost: id).map({ engine.posts[$0] }) {
            pendingTopBook = post.bookID
        }
        markShown(through: id)
        if let index = engine.index(ofPost: id), index >= engine.posts.count - 12 {
            loadMore()
        }
    }

    /// The post with `id` and all posts above it count as shown: their books' places move.
    private func markShown(through id: String) {
        guard let engine else { return }
        let updates = engine.markShown(through: id)
        var read: [UUID: Int] = [:]
        var readCharacters = 0
        for (bookID, offset) in updates {
            let before = pendingPositions[bookID] ?? store.book(id: bookID)?.positionOffset ?? offset
            pendingPositions[bookID] = offset
            if offset > before {
                read[bookID, default: 0] += offset - before
                readCharacters += self.readCharacters(bookID: bookID, from: before, to: offset)
            }
        }
        if !read.isEmpty { pendingReads.append((read, readCharacters, .now)) }
        let completed = engine.takeCompletedBooks()
        pendingFinished += completed
        if pendingTopBook != nil || !updates.isEmpty || !completed.isEmpty { scheduleSettle() }
    }

    // MARK: End of the feed

    /// The line after the last post is on screen. A post counts as shown when it is the top
    /// one, and the last posts can never scroll to the top: without this, a book read to its
    /// last word stays below 100% and is not finished.
    @ObservationIgnored private var endTask: Task<Void, Never>?
    @ObservationIgnored private var isEndVisible = false
    @ObservationIgnored private var isCovered = false

    /// The line after the last post came on screen or went off it.
    func endVisibility(_ isVisible: Bool) {
        guard isVisible != isEndVisible else { return }
        isEndVisible = isVisible
        watchEnd()
    }

    /// Another tab, or another app, covers the feed, or the feed is back. Nothing in a covered
    /// feed is being read.
    func setCovered(_ covered: Bool) {
        guard covered != isCovered else { return }
        isCovered = covered
        exposure.setCovered(covered, at: now())
        watchEnd()
    }

    private func watchEnd() {
        endTask?.cancel()
        endTask = nil
        guard isEndVisible, !isCovered else { return }
        endTask = Task { @MainActor [weak self] in
            // Two minutes is time enough for the longest last post.
            for _ in 0..<240 {
                try? await Task.sleep(for: .seconds(Self.endCheckInterval))
                guard !Task.isCancelled, let self else { return }
                if self.finishAtEnd() { return }
            }
        }
    }

    static let endCheckInterval: TimeInterval = 0.5

    /// Counts every post as shown once the feed stands still at its end and the last post was
    /// on screen long enough to read. Returns true when it did.
    @discardableResult
    func finishAtEnd() -> Bool {
        guard isAtEnd, let last = posts.last, now() - lastMotion >= Self.settleDelay,
              exposure.wasRead(last.id, characters: last.segment.charEnd - last.segment.charStart, at: now()) else { return false }
        markShown(through: last.id)
        return true
    }

    // MARK: Reading or skimming

    /// A post came on screen or went off it.
    func postVisibility(_ id: String, isVisible: Bool) {
        exposure.setVisible(id, isVisible, at: now())
    }

    /// The feed's scroll position changed.
    func feedScrolled(to offset: CGFloat) {
        let time = now()
        lastMotion = time
        exposure.scrolled(to: offset, at: time)
    }

    /// Saves the place once the feed stands still (see `onSettled`). One waiting task at a
    /// time; it waits again while the feed keeps moving.
    private func scheduleSettle() {
        lastMotion = max(lastMotion, now())
        guard settleTask == nil else { return }
        settleTask = Task { @MainActor [weak self] in
            // At most a minute of waiting: a feed that never stops still saves.
            var waits = 0
            while let self, waits < 40 {
                let still = self.now() - self.lastMotion
                if still >= Self.settleDelay { break }
                waits += 1
                try? await Task.sleep(for: .seconds(Self.settleDelay - still))
                if Task.isCancelled { return }
            }
            guard let self else { return }
            self.settleTask = nil
            self.applyPending()
            self.setPassedTextAside()
        }
    }

    /// Applies and saves what the swipe changed now (the app leaves the front, the feed is
    /// rebuilt, tests).
    func settleNow() {
        if let task = settleTask {
            task.cancel()
            settleTask = nil
            applyPending()
        } else if saveTask != nil {
            save()
        }
    }

    /// The reader goes to another tab: it shows what the swipe changed at once, and the library
    /// is saved when the tab is on screen, so the tab does not wait for the disk. `settleNow`
    /// (the app leaves the front) does not wait.
    func settleAndSaveLater() {
        guard let task = settleTask else { return }
        task.cancel()
        settleTask = nil
        applyPending(savesLater: true)
    }

    private func save() {
        saveTask?.cancel()
        saveTask = nil
        store.save()
        onSettled?()
    }

    /// The feed stood still: the places, the stats steps and the finished books of the swipe
    /// go into the library, which is saved.
    private func applyPending(savesLater: Bool = false) {
        if let book = pendingTopBook {
            defaults.set(book.uuidString, forKey: Self.mixTopBookKey)
        }
        let positions = pendingPositions
        let reads = pendingReads
        let finished = pendingFinished
        discardPending()
        for (bookID, offset) in positions {
            store.setPosition(bookID: bookID, offset: offset)
        }
        for step in reads { onRead?(step.reads, step.readCharacters, step.date) }
        if !finished.isEmpty { onReachedEnd?(finished) }
        guard savesLater else { return save() }
        saveTask?.cancel()
        saveTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .seconds(Self.saveDelay))
            guard !Task.isCancelled else { return }
            self?.save()
        }
    }

    private func discardPending() {
        pendingTopBook = nil
        pendingPositions = [:]
        pendingReads = []
        pendingFinished = []
    }

    /// Of the text from `start` to `end` that the feed just moved past in one book, the
    /// characters of the posts that were on screen long enough to read. Skimmed posts do not
    /// count.
    private func readCharacters(bookID: UUID, from start: Int, to end: Int) -> Int {
        let time = now()
        var passed = 0
        var read = 0
        var passedIDs: [String] = []
        for post in posts where post.bookID == bookID {
            let overlap = min(post.segment.charEnd, end) - max(post.segment.charStart, start)
            guard overlap > 0 else { continue }
            passed += overlap
            passedIDs.append(post.id)
            if exposure.wasRead(post.id, characters: post.segment.charEnd - post.segment.charStart, at: time) {
                read += overlap
            }
        }
        exposure.forget(passedIDs)
        // No post covers the text (not expected): count it as read, as before.
        guard passed > 0 else { return end - start }
        return Int((Double(end - start) * Double(read) / Double(passed)).rounded())
    }

    /// The reader pulled the feed down at its top. In a book read straight through that means
    /// "show me what comes before": those posts load now. A restart here would take them away
    /// again and hold the reader at the saved place, however often they flick. With nothing
    /// before the first post, and in mixed feeds, the feed starts again.
    func pulledDown() {
        guard let engine else { return }
        let first = engine.posts.first?.id
        loadEarlier()
        if engine.posts.first?.id == first { refresh() }
    }

    func refresh() {
        guard let engine else { return }
        cancelEarlier()
        engine.refresh(seed: UInt64.random(in: .min ... .max))
        sync()
        scrolledID = posts.first?.id
        startEarlier()
    }

    private func cancelEarlier() {
        earlierTask?.cancel()
        earlierTask = nil
    }

    /// Picks up imported or deleted books.
    func reloadBooks() {
        store.invalidateBooks()
        let latest = store.feedBooks()
        guard let engine else {
            if configured { rebuild() }
            return
        }
        if case let .single(id) = mode, !latest.contains(where: { $0.id == id }) {
            mode = .mix
            rebuild()
            return
        }
        // A book whose text was missing got it back: its empty posts are read again.
        if engine.posts.contains(where: { $0.hasText && $0.segment.text.isEmpty && BookTextStore.shared.hasText(bookID: $0.bookID) }) {
            prefetcher.clear()
            rebuild()
            return
        }
        engine.updateBooks(latest)
        books = latest
        prefetcher.booksChanged(mode: mode, books: latest)
        BookImageCache.shared.prefetchEntries(latest.map(\.id))
        if engine.posts.count < FeedEngine.pageSize { engine.loadMore() }
        sync()
    }

    /// Takes a book out of the feed right away (before it is deleted).
    func removeBook(_ id: UUID) {
        removeBooks([id])
    }

    /// Takes the books out of the feed at once (they are being deleted).
    func removeBooks(_ ids: Set<UUID>) {
        settleNow()
        guard let engine, !ids.isEmpty else { return }
        let remaining = books.filter { !ids.contains($0.id) }
        if case let .single(selected) = mode, ids.contains(selected) {
            books = remaining
            mode = .mix
            rebuild(excluding: selected)
            return
        }
        engine.updateBooks(remaining)
        books = remaining
        sync()
    }

    /// "Continue in feed from here": move the book to `offset` and show the feed from there.
    func jump(bookID: UUID, offset: Int) {
        settleNow()
        store.setPosition(bookID: bookID, offset: offset)
        store.save()
        if engine == nil { rebuild() }
        guard let engine else { return }
        cancelEarlier()
        engine.resetBook(bookID, offset: offset)
        engine.refresh(seed: UInt64.random(in: .min ... .max), leadingBook: bookID)
        sync()
        scrolledID = posts.first?.id
        startEarlier()
    }

    /// Replace File: the book `new` took the place of `old`. One book mode goes on with it, at
    /// its place. (Without this the feed goes to Mix when `old` is deleted.)
    func bookWasReplaced(_ old: UUID, by new: UUID) {
        guard case .single(old) = mode else { return }
        mode = .single(new)
        rebuild()
    }

    /// Starts the feed again from the places stored in the library (after a restore).
    func reloadFromLibrary() {
        // The places of the library before the restore no longer apply.
        settleTask?.cancel()
        settleTask = nil
        discardPending()
        guard configured else { return }
        rebuild()
    }

    private func rebuild(excluding excluded: UUID? = nil) {
        settleNow()
        cancelEarlier()
        store.invalidateBooks()
        books = store.feedBooks().filter { $0.id != excluded }
        if case let .single(id) = mode, !books.contains(where: { $0.id == id }) {
            mode = .mix
        }
        prefetcher.configure(mode: mode, books: books, style: style)
        BookImageCache.shared.prefetchEntries(books.map(\.id))
        let engine = FeedEngine(
            source: prefetcher,
            books: books,
            style: style,
            mode: mode,
            seed: UInt64.random(in: .min ... .max),
            wordLimit: wordLimit
        )
        if mode == .mix, let id = defaults.string(forKey: Self.mixTopBookKey).flatMap(UUID.init(uuidString:)) {
            engine.refresh(seed: UInt64.random(in: .min ... .max), leadingBook: id)
        } else {
            engine.loadMore()
        }
        self.engine = engine
        exposure.reset()
        sync()
        scrolledID = posts.first?.id
        chapterTableBookID = nil
        updateChapterTable()
        startEarlier()
    }

    /// Shows the engine's posts. `new`: the posts just added; nil looks for them in the list.
    private func sync(new added: ArraySlice<FeedPost>? = nil) {
        guard let engine else { return }
        let new = (added ?? engine.posts[...]).filter { $0.hasText && !preparedIDs.contains($0.id) }
        posts = engine.posts
        updateTopBook()
        if isAtEnd != engine.isAtEnd { isAtEnd = engine.isAtEnd }
        if resumeLineID != engine.resumeLineID { resumeLineID = engine.resumeLineID }
        prepareLayout(of: new)
        prepareImages(of: new)
    }

    /// Decodes the avatars and book pictures of new posts in the background, before their
    /// rows come on screen.
    private func prepareImages(of new: [FeedPost]) {
        guard !new.isEmpty else { return }
        CoverCache.shared.prefetch(new.map(\.bookID))
        BookImageCache.shared.prefetch(posts: new.map { (bookID: $0.bookID, start: $0.segment.charStart, end: $0.segment.charEnd) })
    }

    /// Posts whose line counts were handed to `PostTextMeasure.prepare`.
    @ObservationIgnored private var preparedIDs: Set<String> = []

    /// Counts the lines of new posts in the background, before their rows come on screen.
    private func prepareLayout(of new: [FeedPost]) {
        let width = PostTextMeasure.lastWidth
        guard width > 0, !new.isEmpty else { return }
        for post in new { preparedIDs.insert(post.id) }
        if preparedIDs.count > 5000 { preparedIDs = Set(new.map(\.id)) }
        PostTextMeasure.prepare(new.map(\.segment.text), font: postFont(), width: width)
    }

    /// One book mode: counts the lines of the posts read ahead too, so their rows find the
    /// answer when they come on screen.
    private func prefetched(_ batch: [SegmentRecord]) {
        let width = PostTextMeasure.lastWidth
        guard width > 0, !batch.isEmpty, wordLimit == .off else { return }
        PostTextMeasure.prepare(batch.map(\.text), font: postFont(), width: width)
    }

    private func postFont() -> UIFont {
        let settings = AppSettings.shared
        let dynamicTypeSize = DynamicTypeSize(UITraitCollection.current.preferredContentSizeCategory) ?? .large
        return settings.postTypeface.uiFont(size: PostTextSize.points(settings.postTextSize, dynamicTypeSize: dynamicTypeSize))
    }
}
