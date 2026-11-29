import UIKit
import XCTest
@testable import Bookscroll

/// The reader's one text: paragraphs, headings and pictures in order, and the map between
/// places in it and places in the book, so a selection across paragraphs marks the right words.
final class ReaderDocumentTests: XCTestCase {
    private let book = UUID()

    /// Three paragraphs of the book text "Alpha one.\n\nBeta two.\n\nGamma three."
    private var paragraphs: [SegmentRecord] {
        [
            SegmentRecord(bookID: book, style: .paragraph, index: 4, charStart: 100, charEnd: 112, chapter: "One", text: "Alpha one."),
            SegmentRecord(bookID: book, style: .paragraph, index: 5, charStart: 112, charEnd: 123, chapter: "Two", text: "Beta two."),
            SegmentRecord(bookID: book, style: .paragraph, index: 6, charStart: 123, charEnd: 135, chapter: "Two", text: "Gamma three."),
        ]
    }

    private var style: ReaderDocument.Style {
        ReaderDocument.Style(font: .systemFont(ofSize: 17), headingFont: .boldSystemFont(ofSize: 20), color: .label, lineSpacing: 4, pictureWidth: 300)
    }

    private func document(pictureAfter index: Int? = nil) -> ReaderDocument {
        let items = paragraphs
        return ReaderDocument.build(
            paragraphs: items,
            heading: { position in position == 0 || items[position].chapter != items[position - 1].chapter ? items[position].chapter : nil },
            pictures: { paragraph in
                paragraph.index == index ? [BookImageEntry(offset: paragraph.charStart + 3, file: "0.png", width: 600, height: 300, alt: "")] : []
            },
            style: style
        )
    }

    func testTheTextHasHeadingsParagraphsAndPicturesInOrder() {
        let document = document(pictureAfter: 5)
        XCTAssertEqual(document.text.string, "One\nAlpha one.\nTwo\nBeta two.\n\u{FFFC}\nGamma three.")
        XCTAssertEqual(document.pieces.map(\.index), [4, 5, 6])
        XCTAssertEqual(document.pictures.count, 1)
        XCTAssertEqual(document.pictures[0].attachment.bounds.size, CGSize(width: 300, height: 150), "Full width, its own shape")
        for piece in document.pieces {
            let shown = (document.text.string as NSString).substring(with: NSRange(location: piece.viewStart, length: piece.length))
            XCTAssertEqual(shown, paragraphs.first { $0.index == piece.index }?.text)
        }
    }

    func testPlacesMapBothWays() throws {
        let document = document(pictureAfter: 5)
        let beta = try XCTUnwrap(document.pieces.first { $0.index == 5 })
        XCTAssertEqual(document.location(forBook: 112), beta.viewStart)
        XCTAssertEqual(document.location(forBook: 115), beta.viewStart + 3)
        XCTAssertEqual(document.location(forBook: 122), beta.viewEnd, "The blank line after a paragraph maps to its end")
        XCTAssertNil(document.location(forBook: 50), "Not loaded")
        XCTAssertEqual(document.bookOffset(forView: beta.viewStart + 2), 114)
        XCTAssertEqual(document.bookOffset(forView: 0), 100, "In a heading: the next paragraph's start")
        XCTAssertEqual(document.paragraphIndex(atView: beta.viewEnd + 1), 6, "On the picture: the next paragraph")
    }

    func testASelectionAcrossParagraphsIsOneBookRange() throws {
        let document = document(pictureAfter: 5)
        let alpha = try XCTUnwrap(document.pieces.first)
        let gamma = try XCTUnwrap(document.pieces.last)
        // From "one." in the first paragraph to "Gamma" in the third, across a heading and a picture.
        let selection = NSRange(location: alpha.viewStart + 6, length: gamma.viewStart + 5 - (alpha.viewStart + 6))
        XCTAssertEqual(document.bookRange(forView: selection), 106 ..< 128)
        XCTAssertEqual(document.viewRanges(forBook: 106 ..< 128).count, 3, "One range per paragraph it touches")
        XCTAssertNil(document.bookRange(forView: NSRange(location: 0, length: 3)), "Only a heading: no text of the book")
        // The blank lines between paragraphs are inside the range but never drawn.
        let drawn = document.viewRanges(forBook: 106 ..< 128).map { (document.text.string as NSString).substring(with: $0) }
        XCTAssertEqual(drawn, ["one.", "Beta two.", "Gamma"])
    }
}
