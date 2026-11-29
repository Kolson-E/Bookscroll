import Observation
import SwiftUI

/// Continuous reader around a post: paragraphs in book layout, loaded in both directions, shown
/// as one text (`ReaderTextView`) so a selection can run across paragraphs.
@MainActor
@Observable
final class ContextReaderModel {
    static let window = 25

    let book: FeedBook
    let highlight: Range<Int>
    private(set) var paragraphs: [SegmentRecord] = []
    private(set) var anchorIndex = 0
    private(set) var canLoadEarlier = false
    private(set) var canLoadLater = false
    /// Top visible paragraph, bound to the scroll view.
    var topVisibleIndex: Int?

    private let store: LibraryStore

    init(store: LibraryStore, book: FeedBook, charStart: Int, charEnd: Int) {
        self.store = store
        self.book = book
        self.highlight = charStart..<max(charStart + 1, charEnd)
        let anchor = store.indexContaining(offset: charStart, book: book, style: .paragraph) ?? 0
        anchorIndex = anchor
        let before = store.segments(book: book, style: .paragraph, before: anchor, limit: Self.window)
        let after = store.segments(book: book, style: .paragraph, from: anchor, limit: Self.window + 1)
        paragraphs = before + after
        updateFlags()
    }

    func loadEarlier() {
        guard canLoadEarlier, let first = paragraphs.first else { return }
        let earlier = store.segments(book: book, style: .paragraph, before: first.index, limit: Self.window)
        paragraphs.insert(contentsOf: earlier, at: 0)
        updateFlags()
    }

    func loadLater() {
        guard canLoadLater, let last = paragraphs.last else { return }
        let later = store.segments(book: book, style: .paragraph, from: last.index + 1, limit: Self.window)
        paragraphs.append(contentsOf: later)
        updateFlags()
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
