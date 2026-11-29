import SwiftUI
import UIKit

/// The reader's page: one scrolling text view (TextKit 2) with all loaded paragraphs, their
/// chapter headings and pictures (`ReaderDocument`). TextKit 2 lays out only what is on
/// screen. A selection can run across paragraphs, and Highlight marks all of it.
///
/// More paragraphs load when the reader nears either end; the paragraph at the top of the
/// screen stays where it is while they load.
@MainActor
struct ReaderTextView: UIViewRepresentable {
    let model: ContextReaderModel
    let marks: MarkStore
    /// Read by the caller's body, so a change of marks updates the text.
    let marksVersion: Int
    let dynamicTypeSize: DynamicTypeSize

    func makeCoordinator() -> Coordinator { Coordinator(parent: self) }

    func makeUIView(context: Context) -> ReaderUITextView {
        let view = ReaderUITextView(usingTextLayoutManager: true)
        view.delegate = context.coordinator
        view.isEditable = false
        view.isSelectable = true
        view.isScrollEnabled = true
        view.alwaysBounceVertical = true
        view.backgroundColor = .clear
        view.textContainerInset = UIEdgeInsets(top: 16, left: 20, bottom: 24, right: 20)
        view.textContainer.lineFragmentPadding = 0
        view.dataDetectorTypes = []
        view.accessibilityIdentifier = "reader.text"
        view.onLayout = { [weak coordinator = context.coordinator] in coordinator?.refresh() }
        // Paragraphs read in the background arrive later: show them when they do.
        model.onParagraphsChanged = { [weak coordinator = context.coordinator] in coordinator?.refresh() }
        context.coordinator.textView = view
        return view
    }

    func updateUIView(_ view: ReaderUITextView, context: Context) {
        context.coordinator.parent = self
        context.coordinator.refresh()
    }

    @MainActor
    final class Coordinator: NSObject, UITextViewDelegate {
        var parent: ReaderTextView
        weak var textView: ReaderUITextView?
        private(set) var document: ReaderDocument?
        private var styleKey = ""
        private var paragraphsKey = ""
        private var marksVersion = -1
        /// Scrolled to the post; more paragraphs may load from now on.
        private var ready = false
        private var loading = false
        private var lastTopUpdate: CGFloat = .infinity

        init(parent: ReaderTextView) {
            self.parent = parent
        }

        private var model: ContextReaderModel { parent.model }

        // MARK: Text

        func refresh() {
            guard let textView, textView.bounds.width > 0 else { return }
            let style = makeStyle(for: textView)
            let newStyleKey = "\(parent.dynamicTypeSize)|\(style.color)|\(Int(style.pictureWidth))|\(Theme.highlight)|\(Theme.marker)|\(textView.traitCollection.userInterfaceStyle.rawValue)"
            let paragraphs = model.paragraphs
            // Still reading the first paragraphs (`ContextReaderModel`): nothing to lay out yet.
            guard !paragraphs.isEmpty else { return }
            let newParagraphsKey = "\(paragraphs.first?.index ?? -1)-\(paragraphs.last?.index ?? -1)-\(paragraphs.count)"
            if newStyleKey != styleKey || newParagraphsKey != paragraphsKey {
                let anchor = document == nil ? nil : topAnchor()
                styleKey = newStyleKey
                paragraphsKey = newParagraphsKey
                let bookID = model.book.id
                let model = self.model
                let document = ReaderDocument.build(
                    paragraphs: paragraphs,
                    heading: { model.chapterHeading(before: $0) },
                    pictures: { BookImageCache.shared.images(bookID: bookID, start: $0.charStart, end: $0.charEnd) },
                    style: style
                )
                self.document = document
                textView.textStorage.setAttributedString(document.text)
                applyMarks()
                loadPictures(of: document, in: textView)
                textView.layoutIfNeeded()
                if let anchor {
                    restore(anchor)
                } else {
                    scrollToPost()
                }
            } else if parent.marksVersion != marksVersion {
                applyMarks()
            }
            updateAccessibility()
        }

        private func makeStyle(for textView: UITextView) -> ReaderDocument.Style {
            let font = SelectableText.postFont(dynamicTypeSize: parent.dynamicTypeSize)
            let traits = textView.traitCollection
            let typeface = AppSettings.shared.postTypeface.uiFont(textStyle: .title3)
            let headingFont = typeface.fontDescriptor.withSymbolicTraits(.traitBold).map { UIFont(descriptor: $0, size: 0) } ?? typeface
            return ReaderDocument.Style(
                font: font,
                headingFont: headingFont,
                color: UIColor(Theme.primaryText).resolvedColor(with: traits),
                lineSpacing: SelectableText.postLineSpacing(for: font),
                pictureWidth: textView.bounds.width - textView.textContainerInset.left - textView.textContainerInset.right
            )
        }

        /// Background colours: the post the reader opened on, coloured bookmarks over it, and
        /// the reader's own highlights on top.
        private func applyMarks() {
            guard let textView, let document else { return }
            marksVersion = parent.marksVersion
            let storage = textView.textStorage
            let traits = textView.traitCollection
            let bookID = model.book.id
            storage.beginEditing()
            storage.removeAttribute(.backgroundColor, range: NSRange(location: 0, length: storage.length))
            let highlight = UIColor(Theme.highlight).resolvedColor(with: traits)
            for range in document.viewRanges(forBook: model.highlight) {
                storage.addAttribute(.backgroundColor, value: highlight, range: range)
            }
            let marker = UIColor(Theme.marker).resolvedColor(with: traits)
            for piece in document.pieces {
                let end = piece.bookEnd
                for tint in parent.marks.bookmarkHighlights(bookID: bookID, start: piece.bookStart, end: end) {
                    guard let color = Theme.bookmarkHighlight(tint.color) else { continue }
                    storage.addAttribute(.backgroundColor, value: UIColor(color).resolvedColor(with: traits), range: shifted(tint.range, piece))
                }
                for range in parent.marks.highlightRanges(bookID: bookID, start: piece.bookStart, end: end) {
                    storage.addAttribute(.backgroundColor, value: marker, range: shifted(range, piece))
                }
            }
            storage.endEditing()
        }

        private func shifted(_ range: NSRange, _ piece: ReaderDocument.Piece) -> NSRange {
            let location = min(max(0, range.location), piece.length)
            return NSRange(location: piece.viewStart + location, length: min(range.length, piece.length - location))
        }

        /// Pictures are decoded off the main thread at the width they are shown, then drawn.
        private func loadPictures(of document: ReaderDocument, in textView: UITextView) {
            let bookID = model.book.id
            let scale = textView.traitCollection.displayScale
            for picture in document.pictures {
                let pixels = Int(max(picture.attachment.bounds.width, picture.attachment.bounds.height) * max(scale, 1))
                if let image = BookImageCache.shared.cachedImage(picture.entry, bookID: bookID, pixels: pixels) {
                    picture.attachment.image = image
                    continue
                }
                Task { [weak self, weak textView] in
                    let image = await BookImageCache.shared.image(picture.entry, bookID: bookID, pixels: pixels)
                    guard let self, let textView, let image, let current = self.document,
                          current.pictures.contains(where: { $0.attachment === picture.attachment }) else { return }
                    picture.attachment.image = image
                    let range = NSRange(location: picture.location, length: 1)
                    guard NSMaxRange(range) <= textView.textStorage.length else { return }
                    textView.textStorage.beginEditing()
                    textView.textStorage.edited(.editedAttributes, range: range, changeInLength: 0)
                    textView.textStorage.endEditing()
                }
            }
        }

        // MARK: Scrolling

        /// The book offset at the top of the screen and how far below the top edge it is.
        private func topAnchor() -> (offset: Int, below: CGFloat)? {
            guard let textView, let document else { return nil }
            let top = textView.contentOffset.y + textView.adjustedContentInset.top
            let point = CGPoint(x: textView.textContainerInset.left + 1, y: top + 1)
            guard let position = textView.closestPosition(to: point) else { return nil }
            let location = textView.offset(from: textView.beginningOfDocument, to: position)
            guard let offset = document.bookOffset(forView: location),
                  let mapped = document.location(forBook: offset),
                  let mappedPosition = textView.position(from: textView.beginningOfDocument, offset: mapped) else { return nil }
            return (offset, textView.caretRect(for: mappedPosition).minY - top)
        }

        private func restore(_ anchor: (offset: Int, below: CGFloat)) {
            guard let textView, let document, let location = document.location(forBook: anchor.offset),
                  let position = textView.position(from: textView.beginningOfDocument, offset: location) else { return }
            let y = textView.caretRect(for: position).minY - anchor.below - textView.adjustedContentInset.top
            textView.contentOffset.y = max(-textView.adjustedContentInset.top, y)
        }

        private func scrollToPost() {
            guard let textView, let document, let location = document.location(forBook: model.highlight.lowerBound),
                  let position = textView.position(from: textView.beginningOfDocument, offset: location) else { return }
            let y = textView.caretRect(for: position).minY - textView.bounds.height * 0.3
            textView.contentOffset.y = max(-textView.adjustedContentInset.top, y)
            ready = false
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) { [weak self] in self?.ready = true }
        }

        func scrollViewDidScroll(_ scrollView: UIScrollView) {
            guard ready, !loading else { return }
            let y = scrollView.contentOffset.y
            if abs(y - lastTopUpdate) > 40 {
                lastTopUpdate = y
                updateTopParagraph()
            }
            let distanceToEnd = scrollView.contentSize.height - scrollView.bounds.height - y
            let earlier = y < 600 && model.canLoadEarlier
            let later = distanceToEnd < 600 && model.canLoadLater
            guard earlier || later else { return }
            loading = true
            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                if earlier { self.model.loadEarlier() } else { self.model.loadLater() }
                self.refresh()
                self.loading = false
            }
        }

        func scrollViewDidEndDecelerating(_ scrollView: UIScrollView) { updateTopParagraph() }

        func scrollViewDidEndDragging(_ scrollView: UIScrollView, willDecelerate decelerate: Bool) {
            if !decelerate { updateTopParagraph() }
        }

        /// "Continue in feed from here" starts at the paragraph at the top of the screen.
        private func updateTopParagraph() {
            guard ready, let textView, let document else { return }
            let top = textView.contentOffset.y + textView.adjustedContentInset.top
            let point = CGPoint(x: textView.textContainerInset.left + 1, y: top + 1)
            guard let position = textView.closestPosition(to: point) else { return }
            let location = textView.offset(from: textView.beginningOfDocument, to: position)
            if let index = document.paragraphIndex(atView: location), model.topVisibleIndex != index {
                model.topVisibleIndex = index
            }
        }

        // MARK: Highlight

        func textView(_ textView: UITextView, editMenuForTextIn range: NSRange, suggestedActions: [UIMenuElement]) -> UIMenu? {
            guard let document, let bookRange = document.bookRange(forView: range) else { return nil }
            let bookID = model.book.id
            let marks = parent.marks
            let touchesMark = !marks.highlightRanges(bookID: bookID, start: bookRange.lowerBound, end: bookRange.upperBound).isEmpty
            let action: UIAction
            if touchesMark {
                action = UIAction(title: String(localized: "Remove highlight"), image: UIImage(systemName: "highlighter")) { _ in
                    textView.selectedRange = NSRange(location: range.location, length: 0)
                    marks.removeHighlights(bookID: bookID, start: bookRange.lowerBound, end: bookRange.upperBound)
                }
            } else {
                action = UIAction(title: String(localized: "Highlight"), image: UIImage(systemName: "highlighter")) { _ in
                    textView.selectedRange = NSRange(location: range.location, length: 0)
                    marks.addHighlight(bookID: bookID, start: bookRange.lowerBound, end: bookRange.upperBound)
                }
            }
            return UIMenu(children: [action as UIMenuElement] + suggestedActions)
        }

        // MARK: VoiceOver

        /// VoiceOver reads the whole text; the label says which post the reader opened on and
        /// its highlights, and an action highlights that post (VoiceOver cannot select text).
        private func updateAccessibility() {
            guard let textView else { return }
            let bookID = model.book.id
            let range = model.highlight
            let marks = parent.marks
            let count = marks.highlightRanges(bookID: bookID, start: range.lowerBound, end: range.upperBound).count
            var label = String(localized: "Selected post.")
            if count == 1 {
                label += " " + String(localized: "Contains a highlight.")
            } else if count > 1 {
                label += " " + String(localized: "Contains \(count) highlights.")
            }
            textView.accessibilityLabel = label
            let name = count == 0 ? String(localized: "Highlight selected post") : String(localized: "Remove highlight")
            textView.accessibilityCustomActions = [UIAccessibilityCustomAction(name: name) { _ in
                if count == 0 {
                    marks.addHighlight(bookID: bookID, start: range.lowerBound, end: range.upperBound)
                } else {
                    marks.removeHighlights(bookID: bookID, start: range.lowerBound, end: range.upperBound)
                }
                return true
            }]
        }
    }
}

/// Tells the reader when its size is known or changes, so the text is laid out for it.
final class ReaderUITextView: UITextView {
    var onLayout: (() -> Void)?
    private var laidOutWidth: CGFloat = 0

    override func layoutSubviews() {
        super.layoutSubviews()
        guard bounds.width != laidOutWidth else { return }
        laidOutWidth = bounds.width
        DispatchQueue.main.async { [weak self] in self?.onLayout?() }
    }
}
