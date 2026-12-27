import SwiftUI

@MainActor
struct FeedView: View {
    @Environment(AppModel.self) private var app
    @AppStorage("postStyle") private var styleRaw = PostStyle.paragraph.rawValue
    @AppStorage("feedMode") private var modeRaw = "mix"
    @AppStorage("singleBookID") private var singleBookID = ""
    @AppStorage("feedShelfID") private var feedShelfID = ""
    @AppStorage(FeedModeChoice.chosenBooksKey) private var chosenBookIDs = ""
    @AppStorage(FeedModeChoice.planIDKey) private var feedPlanID = ""
    @State private var isChoosingBooks = false
    @Environment(\.accessibilityVoiceOverEnabled) private var voiceOverEnabled

    /// The bars hide while you read, as on X; not with VoiceOver, and not in UI tests unless
    /// a test asks for it.
    private var hidesBarsOnScroll: Bool {
        if ProcessInfo.processInfo.arguments.contains("-UITestInMemoryStore") && !Self.tracesBars { return false }
        return !voiceOverEnabled
    }

    /// UI tests of the bars: the app reports how the bars moved (see `ScrollChromeTrace`).
    private static let tracesBars = ProcessInfo.processInfo.arguments.contains("-UITestHideBars")
    @State private var barTrace = ""

    private var selectedStyle: PostStyle { PostStyle(rawValue: styleRaw) ?? .paragraph }

    @AppStorage(FocusFeed.key) private var focusShelfID = ""

    private var selectedMode: FeedMode {
        FeedModeChoice.resolve(
            modeRaw: modeRaw,
            singleBookID: singleBookID,
            feedShelfID: feedShelfID,
            focusShelfID: focusShelfID,
            shelves: app.shelves.shelves,
            chosenBookIDs: chosenBookIDs,
            readingSets: app.readingList.sets,
            planID: feedPlanID,
            plans: app.readingPlans.plans
        )
    }

    /// The shelf a Focus filter shows now, if any.
    private var focusShelf: ShelfRecord? {
        UUID(uuidString: focusShelfID).flatMap { app.shelves.shelf(id: $0) }
    }

    private static let shelfTagPrefix = "shelf:"
    private static let chosenTag = "books"
    private static let planTagPrefix = "plan:"

    /// "mix", a book id, or "shelf:" and a shelf id. Drives the mode picker.
    private var modeSelection: Binding<String> {
        Binding(
            get: {
                if focusShelf != nil { return Self.shelfTagPrefix + focusShelfID }
                switch modeRaw {
                case "single": return singleBookID
                case "shelf": return Self.shelfTagPrefix + feedShelfID
                case "books": return Self.chosenTag
                case FeedModeChoice.readingListTag: return FeedModeChoice.readingListTag
                case FeedModeChoice.planTag: return Self.planTagPrefix + feedPlanID
                default: return "mix"
                }
            },
            set: { value in
                // Your own choice ends the Focus shelf until the Focus changes again.
                focusShelfID = ""
                if value == "mix" {
                    modeRaw = "mix"
                } else if value == Self.chosenTag {
                    modeRaw = "books"
                } else if value == FeedModeChoice.readingListTag {
                    modeRaw = FeedModeChoice.readingListTag
                } else if value.hasPrefix(Self.planTagPrefix) {
                    feedPlanID = String(value.dropFirst(Self.planTagPrefix.count))
                    modeRaw = FeedModeChoice.planTag
                } else if value.hasPrefix(Self.shelfTagPrefix) {
                    feedShelfID = String(value.dropFirst(Self.shelfTagPrefix.count))
                    modeRaw = "shelf"
                } else {
                    singleBookID = value
                    modeRaw = "single"
                }
            }
        )
    }

    var body: some View {
        let feed = app.feed
        NavigationStack {
            Group {
                if feed.books.isEmpty {
                    ContentUnavailableView {
                        Label("No books yet", systemImage: "books.vertical")
                    } description: {
                        Text("Import DRM-free books or paste text to fill your feed.")
                        .foregroundStyle(Theme.secondaryText)
                    } actions: {
                        Button { app.presentImporter() } label: {
                            Text("Import Books").foregroundStyle(Theme.background)
                        }
                        .buttonStyle(.borderedProminent)
                        .accessibilityHint("Opens Files to pick books")
                        .accessibilityIdentifier("feed.empty.import")
                        Button { app.presentFinder() } label: {
                            Label("Find Books on This iPhone", systemImage: "doc.text.magnifyingglass")
                        }
                        .buttonStyle(.bordered)
                        .accessibilityHint("Lists the books in the folders you allow")
                        .accessibilityIdentifier("feed.empty.find")
                    }
                } else {
                    timeline
                }
            }
            .background(Theme.background)
            .overlay(alignment: .topLeading) {
                if Self.tracesBars {
                    Color.clear
                        .frame(width: 2, height: 2)
                        .accessibilityElement()
                        .accessibilityLabel("Bar trace")
                        .accessibilityValue(barTrace)
                        .accessibilityIdentifier("feed.barTrace")
                }
            }
            .navigationTitle(feed.title)
            .navigationBarTitleDisplayMode(.inline)
            .themedNavigationBar()
            .toolbar {
                ToolbarItem(placement: .topBarLeading) { modeMenu }
                if feed.mode.readsInOrder {
                    // The book and its current chapter; a tap shows the place in the chapter.
                    ToolbarItem(placement: .principal) { ChapterTitleView(feed: feed) }
                }
                ToolbarItemGroup(placement: .topBarTrailing) {
                    if let id = singleModeBookID ?? feed.planBookID {
                        Button {
                            app.presentJump(bookID: id)
                        } label: {
                            Image(systemName: "list.bullet.indent")
                        }
                        .accessibilityLabel("Jump to")
                        .accessibilityHint("Chapters and percent")
                    }
                    styleMenu
                }
            }
        }
        .sheet(isPresented: $isChoosingBooks) {
            ChooseFeedBooksSheet(
                initial: chosenForSheet,
                onChoose: chooseBooks,
                onSaveShelf: saveShelf
            )
            .environment(app)
        }
        .task { configureFeed() }
        .onChange(of: styleRaw) { configureFeed() }
        .onChange(of: modeRaw) { configureFeed() }
        .onChange(of: singleBookID) { configureFeed() }
        .onChange(of: feedShelfID) { configureFeed() }
        .onChange(of: chosenBookIDs) { configureFeed() }
        .onChange(of: focusShelfID) { configureFeed() }
        .onChange(of: app.shelves.shelves) { configureFeed() }
        .onChange(of: app.readingList.sets) { configureFeed() }
        .onChange(of: feedPlanID) { configureFeed() }
        .onChange(of: app.readingPlans.plans) { configureFeed() }
        .onChange(of: AppSettings.shared.wordLimit) { configureFeed() }
        .onChange(of: feed.mode) { _, mode in
            if mode == .mix && modeRaw != "mix" { modeRaw = "mix" }
        }
    }

    private func configureFeed() {
        app.feed.configure(style: selectedStyle, mode: selectedMode, wordLimit: AppSettings.shared.wordLimit)
    }

    private var timeline: some View {
        FeedTimeline(
            hidesBars: hidesBarsOnScroll,
            upward: AppSettings.shared.scrollsUpward,
            onTrace: Self.tracesBars ? { barTrace = $0 } : nil
        )
    }

    /// Opens Choose Books. The flag can be left on by a sheet that never showed; setting it
    /// again would then change nothing, so it goes off first.
    private func presentChooseBooks() {
        guard isChoosingBooks else {
            isChoosingBooks = true
            return
        }
        isChoosingBooks = false
        DispatchQueue.main.async { isChoosingBooks = true }
    }

    private var modeMenu: some View {
        Menu {
            // Buttons, not a Picker: iOS 17 drops the sections of a Picker inside a Menu.
            let selection = modeSelection
            if let focusShelf {
                Section {
                    Button("Focus shows \u{201C}\(focusShelf.name)\u{201D}. A choice below ends it.") {}
                        .disabled(true)
                }
            }
            MenuChoice(title: "Mix all books", symbol: "shuffle", isSelected: selection.wrappedValue == "mix") {
                selection.wrappedValue = "mix"
            }
            MenuChoice(title: chosenMenuTitle, symbol: "checklist", isSelected: selection.wrappedValue == Self.chosenTag) {
                presentChooseBooks()
            }
            Section {
                MenuChoice(
                    title: String(localized: "Reading list"),
                    symbol: "list.number",
                    isSelected: selection.wrappedValue == FeedModeChoice.readingListTag
                ) {
                    // With no sets, or when the feed shows the list already (choosing it again
                    // would change nothing), the list itself opens.
                    if app.readingList.sets.isEmpty || selection.wrappedValue == FeedModeChoice.readingListTag {
                        app.presentReadingList()
                    } else {
                        selection.wrappedValue = FeedModeChoice.readingListTag
                    }
                }
                Button {
                    app.presentReadingList()
                } label: {
                    Label(app.readingList.sets.isEmpty ? LocalizedStringKey("Make a Reading List\u{2026}") : LocalizedStringKey("Edit Reading List\u{2026}"), systemImage: "square.and.pencil")
                }
            }
            if !app.readingPlans.plans.isEmpty {
                Section("Reading plan") {
                    ForEach(app.readingPlans.plans) { plan in
                        let tag = Self.planTagPrefix + plan.id.uuidString
                        MenuChoice(title: plan.name, symbol: "books.vertical", isSelected: selection.wrappedValue == tag) {
                            selection.wrappedValue = tag
                        }
                    }
                }
            }
            if !app.shelves.shelves.isEmpty {
                Section("Shelf") {
                    ForEach(app.shelves.shelves) { shelf in
                        let tag = Self.shelfTagPrefix + shelf.id.uuidString
                        MenuChoice(title: shelf.name, isSelected: selection.wrappedValue == tag) {
                            selection.wrappedValue = tag
                        }
                    }
                }
            }
            Section("One book") {
                let choices = FeedModeChoice.oneBookChoices(app.feed.books, current: singleModeBookID)
                ForEach(choices) { book in
                    let tag = book.id.uuidString
                    MenuChoice(title: book.title, isSelected: selection.wrappedValue == tag) {
                        selection.wrappedValue = tag
                    }
                }
                if choices.count < app.feed.books.count {
                    // Choose Books with one book reads it in One book mode.
                    MenuChoice(title: String(localized: "All Books\u{2026}"), symbol: "books.vertical", isSelected: false) {
                        presentChooseBooks()
                    }
                }
            }
        } label: {
            Image(systemName: modeSymbol)
        }
        .accessibilityLabel("Feed mode")
        .accessibilityValue(modeDescription)
    }

    private var modeSymbol: String {
        switch app.feed.mode {
        case .mix: return "shuffle"
        case .single: return "book.closed"
        case .shelf: return "books.vertical"
        case .readingList: return "list.number"
        case .plan: return "books.vertical"
        }
    }

    private var modeDescription: String {
        switch app.feed.mode {
        case .mix: return "Mix all books"
        case .single: return "One book: \(app.feed.title)"
        case let .shelf(shelf) where shelf.id == FeedModeChoice.chosenBooksID: return "Chosen books: \(shelf.name)"
        case let .shelf(shelf): return "Shelf: \(shelf.name)"
        case .readingList: return "Reading list: \(app.feed.title)"
        case let .plan(plan): return "Reading plan: \(plan.name), \(app.feed.title)"
        }
    }

    /// "Choose Books…", or the chosen books while they show.
    private var chosenMenuTitle: String {
        if modeRaw == "books", focusShelf == nil {
            let count = FeedModeChoice.bookIDs(from: chosenBookIDs).count
            if count > 1 { return String(localized: "Chosen books (\(count))\u{2026}") }
        }
        return String(localized: "Choose books\u{2026}")
    }

    /// The books the Choose Books sheet starts with: the last chosen set, or the book or
    /// shelf showing now.
    private var chosenForSheet: [UUID] {
        let stored = FeedModeChoice.bookIDs(from: chosenBookIDs)
        if modeRaw == "books", !stored.isEmpty { return stored }
        switch app.feed.mode {
        case let .single(id): return [id]
        case let .shelf(shelf): return shelf.bookIDs
        case let .plan(plan): return app.feed.planBookID.map { [$0] } ?? Array(plan.bookIDs.prefix(1))
        case .mix, .readingList: return []
        }
    }

    private func chooseBooks(_ ids: [UUID]) {
        focusShelfID = ""
        chosenBookIDs = FeedModeChoice.storage(ids)
        if ids.count == 1 {
            singleBookID = ids[0].uuidString
            modeRaw = "single"
        } else {
            modeRaw = ids.isEmpty ? "mix" : "books"
        }
    }

    private func saveShelf(_ name: String, _ ids: [UUID]) {
        guard let id = app.shelves.create(name: name, bookIDs: ids) else { return }
        focusShelfID = ""
        feedShelfID = id.uuidString
        modeRaw = "shelf"
    }

    /// The book of One book mode; nil in Mix.
    private var singleModeBookID: UUID? {
        if case let .single(id) = app.feed.mode { return id }
        return nil
    }

    private var styleMenu: some View {
        Menu {
            ForEach(PostStyle.allCases) { style in
                MenuChoice(title: style.title, isSelected: styleRaw == style.rawValue) {
                    styleRaw = style.rawValue
                }
            }
            Divider()
            Toggle(isOn: Bindable(AppSettings.shared).focusMode) {
                Label("Focus mode", systemImage: "text.justify.left")
            }
            Toggle(isOn: Bindable(AppSettings.shared).showsTitleAndAuthor) {
                Label("Show Title and Author", systemImage: "person.text.rectangle")
            }
        } label: {
            Image(systemName: selectedStyle == .paragraph ? "text.alignleft" : "rectangle.split.1x2")
        }
        .accessibilityLabel("Post style")
        .accessibilityValue(selectedStyle.title)
    }
}

/// The feed's scrolling list. A view of its own, and it never reads the scroll position (see
/// `FeedPlace`): a post that scrolls by does not build the list, its rows, the title and the
/// menus again.
@MainActor
private struct FeedTimeline: View {
    @Environment(AppModel.self) private var app
    let hidesBars: Bool
    /// Settings › "Scroll up to read on": the scroll view is drawn upside down and each
    /// row the right way up, so the list runs upward and its logic (paging, places,
    /// reading stats) stays the same.
    let upward: Bool
    let onTrace: ((String) -> Void)?

    var body: some View {
        let feed = app.feed
        let _ = FeedBuildCount.list()
        ScrollView {
            LazyVStack(spacing: 0) {
                ForEach(feed.posts) { post in
                    FeedRow(
                        content: FeedRow.Content(
                            post: post,
                            bookmarkColor: app.marks.bookmarkColor(post),
                            highlights: app.marks.highlightRanges(for: post),
                            bookmarkHighlights: app.marks.bookmarkHighlights(for: post),
                            feedWeight: app.store.book(id: post.bookID)?.feedWeight ?? 1,
                            showsResumeLine: post.id == feed.resumeLineID,
                            upward: upward
                        ),
                        app: app
                    )
                    .equatable()
                }
                FeedFooter(isAtEnd: feed.isAtEnd, showsReadingList: feed.showsReadingList) { app.presentReadingList() }
                    .flippedVertically(upward)
                    .id("feed-footer")
                    .onAppear { feed.loadMore() }
                    .background {
                        GeometryReader { proxy in
                            Color.clear
                                .onChange(of: ReadingExposure.isVisible(proxy), initial: true) { _, isVisible in
                                    feed.endVisibility(isVisible)
                                }
                        }
                        .accessibilityHidden(true)
                    }
                    .onDisappear { feed.endVisibility(false) }
            }
            .scrollTargetLayout()
            .background(alignment: .top) {
                ScrollMotionObserver { feed.feedScrolled(to: $0) }
                    .frame(width: 0, height: 0)
                    .accessibilityHidden(true)
            }
            .background(alignment: .top) {
                ScrollChromeObserver(isEnabled: hidesBars, isFlipped: upward, onTrace: onTrace)
                    .frame(width: 0, height: 0)
                    .accessibilityHidden(true)
            }
        }
        .modifier(FeedPlace(feed: feed))
        .flippedVertically(upward)
        // The indicator of a flipped scroll view moves the wrong way.
        .scrollIndicators(upward ? .hidden : .automatic)
        .refreshable { feed.pulledDown() }
    }
}

/// Ties the scroll view to the post at its top. The only part of the feed that is built again
/// when that post changes.
@MainActor
private struct FeedPlace: ViewModifier {
    @Bindable var feed: FeedViewModel

    func body(content: Content) -> some View {
        content
            .scrollPosition(id: $feed.scrolledID)
            .onChange(of: feed.scrolledID) { _, id in feed.didScroll(to: id) }
    }
}

/// One post of the feed. Its row is built again only when something it shows changed, not each
/// time more posts load.
@MainActor
private struct FeedRow: View, Equatable {
    struct Content: Equatable, Sendable {
        let post: FeedPost
        let bookmarkColor: MarkColor?
        let highlights: [NSRange]
        let bookmarkHighlights: [MarkerRange]
        /// The book's Mix weight, for the tick in the post's menu.
        let feedWeight: Double
        let showsResumeLine: Bool
        let upward: Bool

        /// A post whose text left memory looks the same: a row that is built stays as it is.
        nonisolated static func == (a: Content, b: Content) -> Bool {
            a.post.looksLike(b.post) && a.bookmarkColor == b.bookmarkColor && a.highlights == b.highlights
                && a.bookmarkHighlights == b.bookmarkHighlights && a.feedWeight == b.feedWeight
                && a.showsResumeLine == b.showsResumeLine && a.upward == b.upward
        }
    }

    let content: Content
    let app: AppModel

    nonisolated static func == (a: FeedRow, b: FeedRow) -> Bool { a.content == b.content }

    var body: some View {
        let feed = app.feed
        let post = feed.whole(content.post)
        PostRow(
            post: post,
            bookmarkColor: content.bookmarkColor,
            highlights: content.highlights,
            bookmarkHighlights: content.bookmarkHighlights,
            actions: app.actions(for: post),
            showsResumeLine: content.showsResumeLine,
            upward: content.upward
        )
        .feedProbed(post.id)
        .flippedVertically(content.upward)
        .onAppear { feed.postAppeared(post.id) }
        // Reading stats: how long the post is on screen (see `ReadingExposure`).
        .background {
            GeometryReader { proxy in
                Color.clear
                    .onChange(of: ReadingExposure.isVisible(proxy), initial: true) { _, isVisible in
                        feed.postVisibility(post.id, isVisible: isVisible)
                    }
            }
            .accessibilityHidden(true)
        }
        .onDisappear { feed.postVisibility(post.id, isVisible: false) }
    }
}

@MainActor
extension View {
    /// Drawn upside down when `isOn` (Settings › "Scroll up to read on").
    func flippedVertically(_ isOn: Bool) -> some View {
        scaleEffect(x: 1, y: isOn ? -1 : 1, anchor: .center)
    }
}

/// One choice in a menu: a checkmark when selected, else its symbol (if any).
struct MenuChoice: View {
    let title: String
    var symbol: String?
    let isSelected: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            if isSelected {
                Label(title, systemImage: "checkmark")
            } else if let symbol {
                Label(title, systemImage: symbol)
            } else {
                Text(title)
            }
        }
        .accessibilityAddTraits(isSelected ? [.isSelected] : [])
    }
}

@MainActor
private struct FeedFooter: View {
    let isAtEnd: Bool
    /// Reading list mode: a button to the list, so its end is not a dead end.
    let showsReadingList: Bool
    let openReadingList: () -> Void

    var body: some View {
        Group {
            if isAtEnd {
                VStack(spacing: 12) {
                    Text(showsReadingList ? "You have reached the end of your reading list." : "You have reached the end of your books.")
                        .font(.footnote)
                        .foregroundStyle(Theme.secondaryText)
                    if showsReadingList {
                        Button("Open Reading List", action: openReadingList)
                            .buttonStyle(.bordered)
                            .accessibilityIdentifier("feed.end.readingList")
                    }
                }
            } else {
                ProgressView()
                    .accessibilityLabel("Loading more posts")
            }
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 32)
    }
}
