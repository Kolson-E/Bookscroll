import UIKit

/// The reader's text: the loaded paragraphs as one attributed text, with chapter headings and
/// pictures between them, and the map between places in that text and places in the book.
///
/// One text for many paragraphs lets a selection, and so a highlight, run across paragraphs.
/// The text view lays out only the part on screen (TextKit 2), so a long text costs no more.
struct ReaderDocument {
    /// One paragraph's text inside the document.
    struct Piece: Equatable {
        /// The paragraph's index in the book.
        let index: Int
        /// Where its text starts in the book's text, and in the document (UTF-16 units).
        let bookStart: Int
        let viewStart: Int
        let length: Int

        var viewEnd: Int { viewStart + length }
        var bookEnd: Int { bookStart + length }
    }

    /// A picture after a paragraph: one attachment character in the document.
    struct Picture {
        let location: Int
        let entry: BookImageEntry
        let attachment: NSTextAttachment
    }

    struct Style {
        var font: UIFont
        var headingFont: UIFont
        var color: UIColor
        var lineSpacing: CGFloat
        /// Space between paragraphs, as between the paragraphs of the old reader.
        var paragraphSpacing: CGFloat = 16
        /// Width of the text, for the pictures.
        var pictureWidth: CGFloat
    }

    let text: NSAttributedString
    let pieces: [Piece]
    let pictures: [Picture]

    static func build(
        paragraphs: [SegmentRecord],
        heading: (Int) -> String?,
        pictures picturesOf: (SegmentRecord) -> [BookImageEntry],
        style: Style
    ) -> ReaderDocument {
        let result = NSMutableAttributedString()
        let body = NSMutableParagraphStyle()
        body.lineSpacing = style.lineSpacing
        body.paragraphSpacing = style.paragraphSpacing
        let bodyAttributes: [NSAttributedString.Key: Any] = [.font: style.font, .foregroundColor: style.color, .paragraphStyle: body]
        let headingStyle = NSMutableParagraphStyle()
        headingStyle.paragraphSpacingBefore = 12
        headingStyle.paragraphSpacing = 8
        let headingAttributes: [NSAttributedString.Key: Any] = [.font: style.headingFont, .foregroundColor: style.color, .paragraphStyle: headingStyle]
        let pictureStyle = NSMutableParagraphStyle()
        pictureStyle.paragraphSpacing = style.paragraphSpacing

        var pieces: [Piece] = []
        var pictures: [Picture] = []
        for (position, paragraph) in paragraphs.enumerated() {
            if let title = heading(position) {
                result.append(NSAttributedString(string: title + "\n", attributes: headingAttributes))
            }
            let start = result.length
            result.append(NSAttributedString(string: paragraph.text, attributes: bodyAttributes))
            pieces.append(Piece(index: paragraph.index, bookStart: paragraph.charStart, viewStart: start, length: result.length - start))
            for entry in picturesOf(paragraph) {
                result.append(NSAttributedString(string: "\n", attributes: bodyAttributes))
                let attachment = NSTextAttachment()
                attachment.bounds = CGRect(origin: .zero, size: pictureSize(entry, width: style.pictureWidth))
                let location = result.length
                let character = NSMutableAttributedString(attributedString: NSAttributedString(attachment: attachment))
                character.addAttribute(.paragraphStyle, value: pictureStyle, range: NSRange(location: 0, length: character.length))
                result.append(character)
                pictures.append(Picture(location: location, entry: entry, attachment: attachment))
            }
            if position < paragraphs.count - 1 {
                result.append(NSAttributedString(string: "\n", attributes: bodyAttributes))
            }
        }
        return ReaderDocument(text: result, pieces: pieces, pictures: pictures)
    }

    /// A picture fills the page's width, up to one and a half times as tall as the page is
    /// wide. A small picture keeps its own size (a pixel to a point), as in a book, and is not
    /// stretched. A tall, thin picture is never shown narrower than a point.
    static func pictureSize(_ entry: BookImageEntry, width page: CGFloat) -> CGSize {
        let page = max(1, page)
        let width = entry.width > 0 ? min(page, CGFloat(entry.width)) : page
        let natural = width * entry.aspectRatio
        let height = min(natural, page * 1.5)
        // Narrower by the same share as it is shorter, so the shape stays the picture's.
        let shown = natural > 0 ? width * height / natural : width
        return CGSize(width: max(1, shown.rounded()), height: max(1, height.rounded()))
    }

    // MARK: Map

    /// The first piece that ends after `location`.
    private func firstPiece(endingAfter location: Int) -> Int? {
        var low = 0
        var high = pieces.count
        while low < high {
            let mid = (low + high) / 2
            if pieces[mid].viewEnd <= location { low = mid + 1 } else { high = mid }
        }
        return low < pieces.count ? low : nil
    }

    /// The last piece that starts before `location`.
    private func lastPiece(startingBefore location: Int) -> Int? {
        var low = 0
        var high = pieces.count
        while low < high {
            let mid = (low + high) / 2
            if pieces[mid].viewStart < location { low = mid + 1 } else { high = mid }
        }
        return low > 0 ? low - 1 : nil
    }

    /// The place in the document of a place in the book; nil when it is not loaded. A place in
    /// the blank line after a paragraph maps to the paragraph's end.
    func location(forBook offset: Int) -> Int? {
        guard let first = pieces.first, let last = pieces.last, offset >= first.bookStart, offset <= last.bookEnd + Segmenter.separatorLength else { return nil }
        var low = 0
        var high = pieces.count - 1
        while low < high {
            let mid = (low + high + 1) / 2
            if pieces[mid].bookStart <= offset { low = mid } else { high = mid - 1 }
        }
        let piece = pieces[low]
        return piece.viewStart + min(offset - piece.bookStart, piece.length)
    }

    /// The place in the book of a place in the document. Inside a heading or a picture: the
    /// start of the next paragraph (after the last paragraph: its end).
    func bookOffset(forView location: Int) -> Int? {
        if let index = firstPiece(endingAfter: location) {
            let piece = pieces[index]
            return piece.bookStart + max(0, location - piece.viewStart)
        }
        return pieces.last?.bookEnd
    }

    /// The book range of a selection; nil when it holds no paragraph text.
    func bookRange(forView range: NSRange) -> Range<Int>? {
        guard range.length > 0,
              let first = firstPiece(endingAfter: range.location),
              let last = lastPiece(startingBefore: NSMaxRange(range)), first <= last else { return nil }
        let start = pieces[first].bookStart + max(0, range.location - pieces[first].viewStart)
        let end = pieces[last].bookStart + min(NSMaxRange(range), pieces[last].viewEnd) - pieces[last].viewStart
        return start < end ? start ..< end : nil
    }

    /// The document ranges of a book range, one per paragraph it touches.
    func viewRanges(forBook range: Range<Int>) -> [NSRange] {
        pieces.compactMap { piece in
            let lower = max(range.lowerBound, piece.bookStart)
            let upper = min(range.upperBound, piece.bookEnd)
            guard lower < upper else { return nil }
            return NSRange(location: piece.viewStart + lower - piece.bookStart, length: upper - lower)
        }
    }

    /// The paragraph at or after a place in the document.
    func paragraphIndex(atView location: Int) -> Int? {
        firstPiece(endingAfter: location).map { pieces[$0].index } ?? pieces.last?.index
    }
}
