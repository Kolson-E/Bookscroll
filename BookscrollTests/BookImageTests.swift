import SwiftData
import ImageIO
import UIKit
import UniformTypeIdentifiers
import XCTest
@testable import Bookscroll

/// Pictures in books: found in EPUBs, placed after the paragraph they follow, kept as files,
/// and shown under the post that ends at them.
final class BookImageTests: XCTestCase {
    private var folder: URL!
    private var savedDirectory: URL!

    override func setUpWithError() throws {
        folder = try Fixtures.temporaryDirectory()
        savedDirectory = BookImageStore.directory
        BookImageStore.directory = folder.appendingPathComponent("BookImages", isDirectory: true)
    }

    override func tearDownWithError() throws {
        BookImageStore.directory = savedDirectory
        try? FileManager.default.removeItem(at: folder)
    }

    /// A picture of the given size, as PNG (with transparency) or JPEG.
    static func picture(width: Int, height: Int, transparent: Bool = false) -> Data {
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        format.opaque = !transparent
        let size = CGSize(width: width, height: height)
        let renderer = UIGraphicsImageRenderer(size: size, format: format)
        let draw: (UIGraphicsImageRendererContext) -> Void = { context in
            UIColor.systemTeal.setFill()
            context.fill(CGRect(x: 0, y: 0, width: size.width / 2, height: size.height))
        }
        return transparent ? renderer.pngData(actions: draw) : renderer.jpegData(withCompressionQuality: 0.9, actions: draw)
    }

    // MARK: HTML

    func testImagesComeAfterTheTextOfTheirBlock() {
        let html = """
        <html><body>
        <p>Before the <img src="../Images/a.png" alt="A &amp; B"/> picture.</p>
        <div><img src='b.jpg'/></div>
        <svg xmlns:xlink="http://www.w3.org/1999/xlink"><image xlink:href="c.jpeg"/></svg>
        <p>After. <img src="data:image/png;base64,AAAA"/></p>
        </body></html>
        """
        XCTAssertEqual(HTMLTextExtractor.blocks(from: html, images: true), [
            HTMLBlock(text: "Before the picture.", headingLevel: nil),
            HTMLBlock(text: "", headingLevel: nil, image: HTMLImage(source: "../Images/a.png", alt: "A & B")),
            HTMLBlock(text: "", headingLevel: nil, image: HTMLImage(source: "b.jpg", alt: "")),
            HTMLBlock(text: "", headingLevel: nil, image: HTMLImage(source: "c.jpeg", alt: "")),
            HTMLBlock(text: "After.", headingLevel: nil),
            HTMLBlock(text: "", headingLevel: nil, image: HTMLImage(source: "data:image/png;base64,AAAA", alt: "")),
        ], "An image inside a paragraph follows its text, also an image inside the page")
        XCTAssertEqual(HTMLTextExtractor.blocks(from: html).map(\.text), ["Before the picture.", "After."], "Without `images`, text only")
    }

    // MARK: Segmenter

    func testAPictureIsPlacedAtTheEndOfTheParagraphBeforeIt() {
        let paragraphs = [
            ParsedParagraph(text: "First paragraph.", chapter: "One", images: []),
            ParsedParagraph(text: "Second paragraph.", chapter: "One", images: [0]),
            ParsedParagraph(text: "* * *", chapter: "One", images: [1]),
            ParsedParagraph(text: "Third paragraph.", chapter: "One", images: []),
        ]
        let book = Segmenter.segment(paragraphs)
        XCTAssertEqual(book.paragraphs.count, 3, "The scene break is dropped")
        let second = book.paragraphs[1]
        let end = second.charStart + second.text.utf16.count
        XCTAssertEqual(book.imageAnchors, [ImageAnchor(offset: end, image: 0), ImageAnchor(offset: end, image: 1)],
                       "A dropped paragraph's picture goes to the paragraph before it")
        for anchor in book.imageAnchors {
            let holders = book.paragraphs.filter { $0.charStart < anchor.offset && anchor.offset <= $0.charEnd }
            XCTAssertEqual(holders.map(\.index), [1], "Exactly one post holds the picture")
        }
        assertTiles(book.paragraphs, text: book.normalizedText)
        assertTiles(book.passages, text: book.normalizedText)
    }

    func testPicturesBeforeAnyTextFollowTheFirstParagraph() {
        let book = Segmenter.segment([
            ParsedParagraph(text: "", chapter: "", images: [0]),
            ParsedParagraph(text: "Opening words.", chapter: "", images: [1]),
        ])
        let end = "Opening words.".utf16.count
        XCTAssertEqual(book.imageAnchors, [ImageAnchor(offset: end, image: 0), ImageAnchor(offset: end, image: 1)])
    }

    func testAPassageEndsAtAPicture() {
        // Short paragraphs would join one passage; the picture after the second one ends it there.
        let words = "one two three four five six seven eight nine ten."
        let paragraphs = (0..<6).map { ParsedParagraph(text: "Line \($0) \(words)", chapter: "A", images: $0 == 1 ? [0] : []) }
        let withPicture = Segmenter.segment(paragraphs)
        let without = Segmenter.segment(paragraphs.map { ParsedParagraph(text: $0.text, chapter: $0.chapter) })
        XCTAssertEqual(without.passages.count, 2, "Without the picture: two passages")
        let anchor = withPicture.imageAnchors[0].offset
        let holder = withPicture.passages.first { $0.charStart < anchor && anchor <= $0.charEnd }
        XCTAssertEqual(holder?.charStart, 0)
        XCTAssertEqual(holder.map { $0.charStart + $0.text.utf16.count }, anchor, "The passage's text ends at the picture")
        XCTAssertGreaterThan(withPicture.passages.count, 1, "The next passage continues the book")
        assertTiles(withPicture.passages, text: withPicture.normalizedText)
    }

    func testOnlyTheLastPartOfASplitPostShowsThePicture() {
        let text = (1...12).map { "Sentence number \($0) has several words in it." }.joined(separator: " ")
        let book = Segmenter.segment([ParsedParagraph(text: text, chapter: "", images: [0])])
        let segment = SegmentRecord(bookID: UUID(), draft: book.paragraphs[0])
        let pieces = PostPiece.pieces(of: segment, limit: 20, splitter: SentenceSplitter())
        XCTAssertGreaterThan(pieces.count, 2)
        let entry = BookImageEntry(offset: book.imageAnchors[0].offset, file: "0.jpg", width: 10, height: 10, alt: "")
        XCTAssertEqual(pieces.map { entry.belongs(toStart: $0.segment.charStart, end: $0.segment.charEnd) },
                       Array(repeating: false, count: pieces.count - 1) + [true])
    }

    // MARK: Files

    func testPicturesAreCheckedAndKeptOrScaledDown() throws {
        let staging = BookImageStore.makeStagingFolder()
        defer { try? FileManager.default.removeItem(at: staging) }

        let photo = Self.picture(width: 3000, height: 1000)
        let small = try XCTUnwrap(BookImageStore.prepare(photo, name: "a", in: staging))
        XCTAssertEqual(small.file.pathExtension, "jpeg", "A common format up to 4096 px keeps its bytes")
        XCTAssertEqual([small.width, small.height], [3000, 1000])
        XCTAssertEqual(try Data(contentsOf: small.file), photo, "Byte for byte the original")

        let large = try XCTUnwrap(BookImageStore.prepare(Self.picture(width: 5000, height: 1000), name: "b", in: staging))
        XCTAssertEqual(large.width, BookImageStore.maximumPixelSize, "Only a picture over 4096 px is scaled down")
        XCTAssertEqual(Double(large.height), 819, accuracy: 1)
        XCTAssertEqual(large.file.pathExtension, "jpg")

        let clear = try XCTUnwrap(BookImageStore.prepare(Self.picture(width: 5000, height: 600, transparent: true), name: "c", in: staging))
        XCTAssertEqual(clear.file.pathExtension, "png", "Transparency stays (PNG)")

        XCTAssertNil(BookImageStore.prepare(Self.picture(width: 300, height: 20), name: "d", in: staging), "A thin rule is decoration")
        XCTAssertNil(BookImageStore.prepare(Self.picture(width: 12, height: 12), name: "f", in: staging), "A dot is decoration")
        XCTAssertNil(BookImageStore.prepare(Self.picture(width: 400, height: 4), name: "g", in: staging), "A line is decoration")
        for (n, size) in [(200, 30), (32, 32), (120, 36), (30, 60)].enumerated() {
            let kept = BookImageStore.prepare(Self.picture(width: size.0, height: size.1), name: "small\(n)", in: staging)
            XCTAssertEqual(kept.map { [$0.width, $0.height] }, [size.0, size.1], "A small picture (\(size.0) × \(size.1), a formula or a small figure) is kept")
        }
        XCTAssertNil(BookImageStore.prepare(Data("<svg/>".utf8), name: "e", in: staging), "Not an image ImageIO shows")
    }

    func testSmallPicturesKeepTheirOwnSizeInTheReader() {
        let small = BookImageEntry(offset: 1, file: "0.png", width: 200, height: 30, alt: "")
        XCTAssertEqual(ReaderDocument.pictureSize(small, width: 350), CGSize(width: 200, height: 30), "Not stretched to the width")
        let large = BookImageEntry(offset: 1, file: "1.png", width: 1000, height: 500, alt: "")
        XCTAssertEqual(ReaderDocument.pictureSize(large, width: 350), CGSize(width: 350, height: 175), "A large picture fills the width")
        let thin = BookImageEntry(offset: 1, file: "2.png", width: 24, height: 2000, alt: "")
        XCTAssertEqual(ReaderDocument.pictureSize(thin, width: 350).height, 525, "A tall, thin picture is as tall as 1.5 page widths")
        XCTAssertGreaterThanOrEqual(ReaderDocument.pictureSize(thin, width: 350).width, 6, "and is not 0 points wide")
        let strip = BookImageEntry(offset: 1, file: "3.png", width: 4000, height: 24, alt: "")
        XCTAssertEqual(ReaderDocument.pictureSize(strip, width: 350), CGSize(width: 350, height: 2), "A very wide picture keeps its shape")
    }

    func testDataLinksGiveTheirBytes() {
        let png = Self.picture(width: 60, height: 40, transparent: true)
        let link = "data:image/png;base64," + png.base64EncodedString()
        XCTAssertEqual(EPUBBookParser.dataURIBytes(link), png)
        XCTAssertEqual(EPUBBookParser.dataURIBytes("DATA:image/png;BASE64," + png.base64EncodedString(options: .lineLength64Characters)), png, "Any case, with line breaks")
        XCTAssertNil(EPUBBookParser.dataURIBytes("data:image/svg+xml,%3Csvg%2F%3E"), "Not base64")
        XCTAssertNil(EPUBBookParser.dataURIBytes("../Images/a.png"))
        XCTAssertEqual(HTMLTextExtractor.image(name: "img", attributes: ["srcset": "a.png 1x, b.png 2x"])?.source, "a.png", "srcset when there is no src")
    }

    /// Small pictures, pictures inside the page and pictures by srcset are all kept: a note
    /// or caption that refers to a picture always has it.
    func testAnEPUBsSmallAndEmbeddedPicturesAreKept() throws {
        let url = folder.appendingPathComponent("small.epub")
        let embedded = Self.picture(width: 90, height: 60, transparent: true)
        let opf = """
        <?xml version="1.0" encoding="UTF-8"?>
        <package xmlns="http://www.idpf.org/2007/opf" version="3.0" unique-identifier="uid">
          <metadata xmlns:dc="http://purl.org/dc/elements/1.1/"><dc:identifier id="uid">y</dc:identifier><dc:title>Small</dc:title></metadata>
          <manifest><item id="c1" href="Text/one.xhtml" media-type="application/xhtml+xml"/></manifest>
          <spine><itemref idref="c1"/></spine>
        </package>
        """
        let one = Self.page("""
        <h1>One</h1>
        <p>\(Self.filler) <img src="../Images/formula.png" alt="Formula"/></p>
        <p>\(Self.filler)</p>
        <p><img src="data:image/png;base64,\(embedded.base64EncodedString())" alt="Embedded"/></p>
        <p class="note">1. See the picture above. \(Self.filler)</p>
        <p><img srcset="../Images/sign.png 1x, ../Images/sign@2x.png 2x" alt="Sign"/></p>
        <p>\(Self.filler)</p>
        """)
        try ZipWriter.write(entries: [
            ("mimetype", Data("application/epub+zip".utf8)),
            ("META-INF/container.xml", Data(EPUBFixture.container.utf8)),
            ("OEBPS/content.opf", Data(opf.utf8)),
            ("OEBPS/Text/one.xhtml", Data(one.utf8)),
            ("OEBPS/Images/formula.png", Self.picture(width: 180, height: 28, transparent: true)),
            ("OEBPS/Images/sign.png", Self.picture(width: 32, height: 32, transparent: true)),
        ], to: url)
        let parsed = try BookImporter.parse(url: url) { _ in }
        XCTAssertEqual(parsed.images.map(\.alt), ["Formula", "Embedded", "Sign"])
        XCTAssertEqual(parsed.images.map { [$0.width, $0.height] }, [[180, 28], [90, 60], [32, 32]])
        XCTAssertEqual(parsed.paragraphs.flatMap(\.images), [0, 1, 2])
    }

    /// Image data in another format, made from a picture, with an optional rotation tag.
    private static func encode(_ data: Data, as type: UTType, orientation: Int? = nil) throws -> Data {
        let source = try XCTUnwrap(CGImageSourceCreateWithData(data as CFData, nil))
        let image = try XCTUnwrap(CGImageSourceCreateImageAtIndex(source, 0, nil))
        let output = NSMutableData()
        let destination = try XCTUnwrap(CGImageDestinationCreateWithData(output as CFMutableData, type.identifier as CFString, 1, nil))
        var properties: [CFString: Any] = [kCGImageDestinationLossyCompressionQuality: 1.0]
        if let orientation { properties[kCGImagePropertyOrientation] = orientation }
        CGImageDestinationAddImage(destination, image, properties as CFDictionary)
        XCTAssertTrue(CGImageDestinationFinalize(destination))
        return output as Data
    }

    /// Every pixel of an image file, as RGBA bytes, after its rotation tag.
    private static func pixels(_ url: URL) throws -> (width: Int, height: Int, bytes: [UInt8]) {
        let source = try XCTUnwrap(CGImageSourceCreateWithURL(url as CFURL, nil))
        let properties = try XCTUnwrap(CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any])
        let side = max(properties[kCGImagePropertyPixelWidth] as? Int ?? 1, properties[kCGImagePropertyPixelHeight] as? Int ?? 1)
        let image = try XCTUnwrap(CGImageSourceCreateThumbnailAtIndex(source, 0, [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: side,
        ] as CFDictionary))
        var bytes = [UInt8](repeating: 0, count: image.width * image.height * 4)
        let context = try XCTUnwrap(CGContext(data: &bytes, width: image.width, height: image.height, bitsPerComponent: 8,
                                              bytesPerRow: image.width * 4, space: CGColorSpaceCreateDeviceRGB(),
                                              bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        context.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
        return (image.width, image.height, bytes)
    }

    func testTIFFAndBMPBecomeLosslessPNG() throws {
        let staging = BookImageStore.makeStagingFolder()
        defer { try? FileManager.default.removeItem(at: staging) }
        let original = Self.picture(width: 800, height: 500)
        for type in [UTType.tiff, UTType.bmp] {
            let data = try Self.encode(original, as: type)
            let input = staging.appendingPathComponent("input.\(type.preferredFilenameExtension ?? "img")")
            try data.write(to: input)
            let expected = try Self.pixels(input)
            let kept = try XCTUnwrap(BookImageStore.prepare(data, name: "x-\(type.identifier)", in: staging), "\(type)")
            XCTAssertEqual(kept.file.pathExtension, "png", "\(type)")
            XCTAssertEqual([kept.width, kept.height], [800, 500], "Full size")
            let result = try Self.pixels(kept.file)
            XCTAssertEqual([result.width, result.height], [800, 500])
            XCTAssertTrue(result.bytes == expected.bytes, "Every pixel the same (\(type))")
        }
    }

    @MainActor
    func testARotatedPhotoKeepsItsBytesAndIsTurnedWhenShown() async throws {
        let staging = BookImageStore.makeStagingFolder()
        defer { try? FileManager.default.removeItem(at: staging) }
        // Stored 600 × 400 with a tag that turns it a quarter: it is shown 400 × 600.
        let rotated = try Self.encode(Self.picture(width: 600, height: 400), as: .jpeg, orientation: 6)
        let kept = try XCTUnwrap(BookImageStore.prepare(rotated, name: "r", in: staging))
        XCTAssertEqual(try Data(contentsOf: kept.file), rotated, "Not encoded again")
        XCTAssertEqual([kept.width, kept.height], [400, 600], "Sizes are as shown")

        let bookID = UUID()
        let folder = BookImageStore.folder(bookID: bookID)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try FileManager.default.copyItem(at: kept.file, to: folder.appendingPathComponent("0.jpeg"))
        let entry = BookImageEntry(offset: 1, file: "0.jpeg", width: kept.width, height: kept.height, alt: "")
        let cache = BookImageCache()
        cache.root = BookImageStore.directory
        let image = await cache.image(entry, bookID: bookID, pixels: 600)
        let shown = try XCTUnwrap(image)
        XCTAssertEqual(shown.size.width * shown.scale, 400, accuracy: 1, "Turned when decoded for the screen")
        XCTAssertEqual(shown.size.height * shown.scale, 600, accuracy: 1)
    }

    @MainActor
    func testTheCacheFindsThePicturesOfARange() async throws {
        let staging = BookImageStore.makeStagingFolder()
        let file = try XCTUnwrap(BookImageStore.prepare(Self.picture(width: 100, height: 100), name: "0", in: staging))
        let image = ParsedImage(file: file.file, width: 100, height: 100, alt: "")
        let bookID = UUID()
        let anchors = [ImageAnchor(offset: 50, image: 0), ImageAnchor(offset: 10, image: 0), ImageAnchor(offset: 50, image: 0)]
        let saved = BookImageStore.save([image], anchors: anchors, bookID: bookID)
        XCTAssertEqual(saved.map(\.offset), [10, 50, 50], "In text order")

        let cache = BookImageCache()
        cache.root = BookImageStore.directory
        XCTAssertEqual(cache.images(bookID: bookID, start: 0, end: 9), [])
        XCTAssertEqual(cache.images(bookID: bookID, start: 0, end: 10).map(\.offset), [10])
        XCTAssertEqual(cache.images(bookID: bookID, start: 10, end: 60).map(\.offset), [50, 50], "The start is outside the range")
        XCTAssertEqual(cache.images(bookID: UUID(), start: 0, end: 100), [], "A book without pictures")
        let image40 = await cache.image(saved[0], bookID: bookID, pixels: 40)
        let decoded = try XCTUnwrap(image40)
        XCTAssertEqual(max(decoded.size.width, decoded.size.height), 40, "Decoded at the asked size")
        XCTAssertGreaterThan(BookImageStore.size(bookID: bookID), 0)
        BookImageStore.remove(bookID: bookID)
        XCTAssertEqual(BookImageStore.entries(bookID: bookID), [])
    }

    // MARK: EPUB

    private static func page(_ body: String) -> String {
        "<?xml version=\"1.0\" encoding=\"utf-8\"?><html xmlns=\"http://www.w3.org/1999/xhtml\"><head><title>x</title></head><body>\(body)</body></html>"
    }

    private static let filler = "The boats came in slowly with the evening tide while the town lit its lamps one by one along the harbour wall and the gulls settled on the roofs."

    /// An EPUB with a cover page, a chapter with pictures (one real, one tiny, one missing, an
    /// ornament used three times), a page with only a picture, and a second chapter.
    private func writePictureBook(to url: URL) throws {
        let opf = """
        <?xml version="1.0" encoding="UTF-8"?>
        <package xmlns="http://www.idpf.org/2007/opf" version="3.0" unique-identifier="uid">
          <metadata xmlns:dc="http://purl.org/dc/elements/1.1/"><dc:identifier id="uid">x</dc:identifier><dc:title>Pictures</dc:title><dc:creator>Ann Artist</dc:creator></metadata>
          <manifest>
            <item id="cover" href="Text/cover.xhtml" media-type="application/xhtml+xml"/>
            <item id="c1" href="Text/one.xhtml" media-type="application/xhtml+xml"/>
            <item id="plate" href="Text/plate.xhtml" media-type="application/xhtml+xml"/>
            <item id="c2" href="Text/two.xhtml" media-type="application/xhtml+xml"/>
            <item id="coverimg" href="Images/cover.jpg" media-type="image/jpeg" properties="cover-image"/>
          </manifest>
          <spine><itemref idref="cover"/><itemref idref="c1"/><itemref idref="plate"/><itemref idref="c2"/></spine>
        </package>
        """
        let one = Self.page("""
        <h1>One</h1>
        <p>\(Self.filler)</p>
        <p>\(Self.filler) <img src="../Images/boat.jpg" alt="A boat"/></p>
        <p class="break"><img src="../Images/rule.png"/></p>
        <p>\(Self.filler)</p>
        <div><img src="../Images/dot.png"/><img src="../Images/missing.png"/></div>
        <p>\(Self.filler)</p>
        <p><img src="../Images/rule.png"/></p>
        <p>\(Self.filler)</p>
        <p><img src="../Images/rule.png"/></p>
        """)
        let plate = Self.page("<div><img src=\"../Images/plate.png\" alt=\"The harbour at night\"/></div>")
        let two = Self.page("<h1>Two</h1><p>\(Self.filler)</p><p>\(Self.filler)</p>")
        let cover = Self.page("<div><img src=\"../Images/cover.jpg\"/></div>")
        try ZipWriter.write(entries: [
            ("mimetype", Data("application/epub+zip".utf8)),
            ("META-INF/container.xml", Data(EPUBFixture.container.utf8)),
            ("OEBPS/content.opf", Data(opf.utf8)),
            ("OEBPS/Text/cover.xhtml", Data(cover.utf8)),
            ("OEBPS/Text/one.xhtml", Data(one.utf8)),
            ("OEBPS/Text/plate.xhtml", Data(plate.utf8)),
            ("OEBPS/Text/two.xhtml", Data(two.utf8)),
            ("OEBPS/Images/cover.jpg", Self.picture(width: 400, height: 600)),
            ("OEBPS/Images/boat.jpg", Self.picture(width: 800, height: 600)),
            ("OEBPS/Images/rule.png", Self.picture(width: 500, height: 200, transparent: true)),
            ("OEBPS/Images/dot.png", Self.picture(width: 12, height: 12, transparent: true)),
            ("OEBPS/Images/plate.png", Self.picture(width: 600, height: 900, transparent: true)),
        ], to: url)
    }

    func testAnEPUBsPicturesFollowTheirParagraphsAndAreStored() throws {
        let url = folder.appendingPathComponent("pictures.epub")
        try writePictureBook(to: url)
        let parsed = try BookImporter.parse(url: url) { _ in }

        XCTAssertEqual(parsed.paragraphs.count, 7)
        XCTAssertEqual(parsed.images.map(\.alt), ["A boat", "The harbour at night"],
                       "The cover, the tiny dot, the missing file and the ornament used three times are left out")
        XCTAssertEqual(parsed.images.map { [$0.width, $0.height] }, [[800, 600], [600, 900]])
        XCTAssertEqual(parsed.paragraphs.map(\.images), [[], [0], [], [], [1], [], []],
                       "The boat follows its paragraph; the picture page follows the last paragraph before it")
        XCTAssertEqual(parsed.paragraphs[6].chapter, "Two")

        let container = try Fixtures.makeContainer()
        let staged = { try FileManager.default.contentsOfDirectory(atPath: FileManager.default.temporaryDirectory.path).filter { $0.hasPrefix("BookImages-") }.count }
        let stagedBefore = try staged()
        let bookID = try BookImporter.importBook(at: url, into: container)
        XCTAssertEqual(try staged(), stagedBefore, "The import's temporary folder is gone")
        let entries = BookImageStore.entries(bookID: bookID)
        XCTAssertEqual(entries.map(\.alt), ["A boat", "The harbour at night"])
        for entry in entries {
            XCTAssertNotNil(UIImage(contentsOfFile: BookImageStore.url(of: entry, bookID: bookID).path), "\(entry.file) is stored")
        }

        // Each picture is under exactly one post, in both styles, and it is that post's last thing.
        let store = LibraryStore(context: ModelContext(container))
        let book = FeedBook(try XCTUnwrap(store.book(id: bookID)))
        for style in [PostStyle.paragraph, .passage] {
            let segments = store.segments(book: book, style: style, from: 0, limit: 100)
            for entry in entries {
                let holders = segments.filter { entry.belongs(toStart: $0.charStart, end: $0.charEnd) }
                XCTAssertEqual(holders.count, 1, "\(style)")
                XCTAssertEqual(holders.first?.textEnd, entry.offset, "\(style): the post's text ends at the picture")
            }
        }
    }

    @MainActor
    func testDeletingABookRemovesItsPictures() async throws {
        let url = folder.appendingPathComponent("pictures.epub")
        try writePictureBook(to: url)
        let container = try Fixtures.makeContainer()
        let bookID = try BookImporter.importBook(at: url, into: container)
        let previousRoot = BookImageCache.shared.root
        BookImageCache.shared.root = BookImageStore.directory
        defer { BookImageCache.shared.root = previousRoot }
        XCTAssertEqual(BookImageCache.shared.entries(bookID: bookID).count, 2)

        let app = AppModel(container: container)
        await app.deleteBook(id: bookID)?.value
        XCTAssertFalse(FileManager.default.fileExists(atPath: BookImageStore.folder(bookID: bookID).path))
        XCTAssertEqual(BookImageCache.shared.entries(bookID: bookID), [])
    }
}
