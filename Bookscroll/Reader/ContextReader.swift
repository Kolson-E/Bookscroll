import Observation
import SwiftUI

/// Continuous reader around a post: paragraphs in book layout, loaded in both directions, shown
/// as one text (`ReaderTextView`) so a selection can run across paragraphs.
@MainActor
@Observable
final class ContextReaderModel {
    static let window = 25
    /// Most paragraphs in the reader's text at once. Loading more drops paragraphs at the far
    /// end, so the text the reader rebuilds stays small however far the reader scrolls.
    static let maximumParagraphs = 150

    let book: FeedBook
    let highlight: Range<Int>
    private(set) var paragraphs: [SegmentRecord] = []
    private(set) var anchorIndex = 0
    private(set) var canLoadEarlier = false
    private(set) var canLoadLater = false
    /// Top visible paragraph, bound to the scroll view.
    var topVisibleIndex: Int?

    private let store: LibraryStore
    /// Reads paragraphs off the main thread. Nil reads them at once (tests).
    @ObservationIgnored private let reader: LibraryReader?
    /// The next paragraphs in each direction, read ahead in the background.
    @ObservationIgnored private var earlierBuffer: [SegmentRecord]?
    @ObservationIgnored private var laterBuffer: [SegmentRecord]?
    @ObservationIgnored private var loadingEarlier = false
    @ObservationIgnored private var loadingLater = false
    @ObservationIgnored private var wantsEarlier = false
    @ObservationIgnored private var wantsLater = false
    /// Called after paragraphs arrive from the background, so the text view updates.
    @ObservationIgnored var onParagraphsChanged: (() -> Void)?

    init(store: LibraryStore, book: FeedBook, charStart: Int, charEnd: Int, reader: LibraryReader? = nil) {
        self.store = store
        self.book = book
        self.reader = reader
        self.highlight = charStart..<max(charStart + 1, charEnd)
        let anchor = store.indexContaining(offset: charStart, book: book, style: .paragraph) ?? 0
        anchorIndex = anchor
        guard let reader else {
            let before = store.segments(book: book, style: .paragraph, before: anchor, limit: Self.window)
            let after = store.segments(book: book, style: .paragraph, from: anchor, limit: Self.window + 1)
            paragraphs = before + after
            updateFlags()
            return
        }
        // The sheet opens at once; its paragraphs come from the background a moment later.
        let window = Self.window
        Task {
            let loaded = await reader.run { context in
                SegmentQuery.segments(book: book, style: .paragraph, before: anchor, limit: window, in: context)
                    + SegmentQuery.segments(book: book, style: .paragraph, from: anchor, limit: window + 1, in: context)
            }
            paragraphs = loaded
            updateFlags()
            onParagraphsChanged?()
            readAhead()
        }
    }

    /// True until the first paragraphs are there.
    var isLoading: Bool { paragraphs.isEmpty && reader != nil }

    func loadEarlier() {
        guard canLoadEarlier, let first = paragraphs.first else { return }
        guard reader != nil else {
            insertEarlier(store.segments(book: book, style: .paragraph, before: first.index, limit: Self.window))
            return
        }
        if let buffer = earlierBuffer, buffer.last.map({ $0.index == first.index - 1 }) ?? true {
            earlierBuffer = nil
            insertEarlier(buffer)
            readAhead()
        } else {
            earlierBuffer = nil
            wantsEarlier = true
            readAhead()
        }
    }

    func loadLater() {
        guard canLoadLater, let last = paragraphs.last else { return }
        guard reader != nil else {
            appendLater(store.segments(book: book, style: .paragraph, from: last.index + 1, limit: Self.window))
            return
        }
        if let buffer = laterBuffer, buffer.first.map({ $0.index == last.index + 1 }) ?? true {
            laterBuffer = nil
            appendLater(buffer)
            readAhead()
        } else {
            laterBuffer = nil
            wantsLater = true
            readAhead()
        }
    }

    private func insertEarlier(_ earlier: [SegmentRecord]) {
        guard !earlier.isEmpty else { return }
        paragraphs.insert(contentsOf: earlier, at: 0)
        if paragraphs.count > Self.maximumParagraphs {
            paragraphs.removeLast(paragraphs.count - Self.maximumParagraphs)
            laterBuffer = nil
        }
        updateFlags()
    }

    private func appendLater(_ later: [SegmentRecord]) {
        guard !later.isEmpty else { return }
        paragraphs.append(contentsOf: later)
        if paragraphs.count > Self.maximumParagraphs {
            paragraphs.removeFirst(paragraphs.count - Self.maximumParagraphs)
            earlierBuffer = nil
        }
        updateFlags()
    }

    /// Reads the next paragraphs before and after the loaded ones in the background, so the
    /// reader takes them from memory when it nears either end.
    private func readAhead() {
        guard let reader, let first = paragraphs.first, let last = paragraphs.last else { return }
        let book = book
        let window = Self.window
        if earlierBuffer == nil, !loadingEarlier, first.index > 0 {
            loadingEarlier = true
            let before = first.index
            Task {
                let loaded = await reader.run { SegmentQuery.segments(book: book, style: .paragraph, before: before, limit: window, in: $0) }
                loadingEarlier = false
                guard paragraphs.first?.index == before else { readAhead(); return }
                earlierBuffer = loaded
                if wantsEarlier {
                    wantsEarlier = false
                    loadEarlier()
                    onParagraphsChanged?()
                }
            }
        }
        if laterBuffer == nil, !loadingLater, last.index < book.paragraphCount - 1 {
            loadingLater = true
            let after = last.index + 1
            Task {
                let loaded = await reader.run { SegmentQuery.segments(book: book, style: .paragraph, from: after, limit: window, in: $0) }
                loadingLater = false
                guard (paragraphs.last?.index ?? -1) + 1 == after else { readAhead(); return }
                laterBuffer = loaded
                if wantsLater {
                    wantsLater = false
                    loadLater()
                    onParagraphsChanged?()
                }
            }
        }
    }

    /// Offset of the top visible paragraph, used by "Continue in feed from here".
    var continueOffset: Int {
        let index = topVisibleIndex ?? anchorIndex
        return paragraphs.first { $0.index == index }?.charStart ?? highlight.lowerBound
    }

    func isHighlighted(_ paragraph: SegmentRecord) -> Bool {
        paragraph.charStart < highlight.upperBound && highlight.lowerBound < paragraph.charEnd
    }

    /// Shows a chapter heading where the chapter changes.
    func chapterHeading(before position: Int) -> String? {
        let paragraph = paragraphs[position]
        guard !paragraph.chapter.isEmpty else { return nil }
        if position == 0 { return paragraph.chapter }
        return paragraphs[position - 1].chapter == paragraph.chapter ? nil : paragraph.chapter
    }

    private func updateFlags() {
        canLoadEarlier = (paragraphs.first?.index ?? 0) > 0
        canLoadLater = (paragraphs.last?.index ?? 0) < book.paragraphCount - 1
    }
}

@MainActor
struct ContextReaderView: View {
    @Environment(AppModel.self) private var app
    @Environment(\.dismiss) private var dismiss
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @State private var model: ContextReaderModel
    @State private var showsJump = false

    init(model: ContextReaderModel) {
        _model = State(initialValue: model)
    }

    var body: some View {
        NavigationStack {
            // One text view for all loaded paragraphs (see `ReaderTextView`).
            ReaderTextView(model: model, marks: app.marks, marksVersion: app.marks.version, dynamicTypeSize: dynamicTypeSize)
            .background(Theme.background)
            .navigationTitle(model.book.title)
            .navigationBarTitleDisplayMode(.inline)
            .themedNavigationBar()
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button {
                        showsJump = true
                    } label: {
                        Label("Jump to", systemImage: "list.bullet.indent")
                    }
                    .accessibilityHint("Chapters and percent")
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Button("Done") { dismiss() }
                }
            }
            .sheet(isPresented: $showsJump) {
                JumpSheet(bookID: model.book.id)
                    .environment(app)
            }
            .safeAreaInset(edge: .bottom) {
                Button {
                    app.continueInFeed(bookID: model.book.id, offset: model.continueOffset)
                } label: {
                    // White on the dark accent in light mode, black on the light accent in dark mode.
                    Label("Continue in feed from here", systemImage: "arrow.down.forward.circle")
                        .foregroundStyle(Theme.background)
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.large)
                .padding(.horizontal, 16)
                .padding(.vertical, 8)
                .background(.bar)
                .accessibilityHint("Sets your place in this book to the top paragraph on screen")
            }
        }
        .tint(Theme.accent)
    }
}
