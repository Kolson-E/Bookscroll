import UIKit
import XCTest
@testable import Bookscroll

/// The EPUB converter: Kindle (MOBI, PalmDOC), Word, OpenDocument, FictionBook and the formats
/// Bookscroll reads. Each EPUB it writes is read back by Bookscroll's own EPUB importer.
@MainActor
final class ConverterTests: XCTestCase {
    private var folder: URL!

    override func setUpWithError() throws {
        folder = try Fixtures.temporaryDirectory()
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: folder)
        UserDefaults.standard.removeObject(forKey: ConversionChoice.key)
    }

    /// About 60 words: a chapter shorter than 40 words is read as a cover or contents page.
    private func prose(_ word: String) -> String {
        Array(repeating: "The \(word) walked along the river and thought about the long road home.", count: 5).joined(separator: " ")
    }

    /// A real 200×150 picture: the EPUB importer reads each picture's size and leaves out
    /// small decorations.
    private static let png: Data = {
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        return UIGraphicsImageRenderer(size: CGSize(width: 200, height: 150), format: format).pngData { context in
            UIColor.orange.setFill()
            context.fill(CGRect(x: 0, y: 0, width: 200, height: 150))
        }
    }()

    /// Converts `url`, then imports the EPUB as Bookscroll imports any EPUB.
    private func convertAndRead(_ url: URL) throws -> ParsedBook {
        let epub = try EPUBConverter.convert(url, into: folder.appendingPathComponent("out", isDirectory: true))
        XCTAssertEqual(epub.pathExtension, "epub")
        XCTAssertEqual(try BookImporter.detectFormat(epub), .epub)
        return try BookImporter.parse(url: epub) { _ in }
    }

    // MARK: Kindle

    /// A Palm database: header, record list, then the records.
    private func palmDatabase(type: String, records: [Data]) -> Data {
        var data = Data("Test book".utf8)
        data.append(Data(count: 32 - data.count))
        data.append(Data(count: 28))                 // attributes, version, dates, ids
        data.append(Data(type.utf8))                 // type and creator, at 60
        data.append(Data(count: 8))                  // unique id seed, next record list
        data.appendBE16(UInt16(records.count))       // at 76
        var offset = 78 + records.count * 8 + 2
        for (index, record) in records.enumerated() {
            data.appendBE32(UInt32(offset))
            data.appendBE32(UInt32(index * 2))
            offset += record.count
        }
        data.append(Data(count: 2))
        for record in records { data.append(record) }
        return data
    }

    /// Record 0 of a Kindle book: the PalmDOC header, the MOBI header, EXTH and the full name.
    private func mobiHeader(compression: UInt16, textLength: Int, textRecords: Int, encryption: UInt16 = 0,
                            firstImage: Int, title: String, author: String) -> Data {
        let headerLength = 0xE8
        var exth = Data()
        func exthRecord(_ type: UInt32, _ value: Data) {
            exth.appendBE32(type)
            exth.appendBE32(UInt32(8 + value.count))
            exth.append(value)
        }
        exthRecord(100, Data(author.utf8))
        exthRecord(524, Data("en".utf8))
        var exthBlock = Data("EXTH".utf8)
        exthBlock.appendBE32(UInt32(12 + exth.count))
        exthBlock.appendBE32(2)
        exthBlock.append(exth)
        let nameOffset = 16 + headerLength + exthBlock.count
        let name = Data(title.utf8)

        var record = Data()
        record.appendBE16(compression)
        record.appendBE16(0)
        record.appendBE32(UInt32(textLength))
        record.appendBE16(UInt16(textRecords))
        record.appendBE16(4096)
        record.appendBE16(encryption)
        record.appendBE16(0)
        var mobi = Data(count: headerLength)
        func put(_ value: UInt32, at offset: Int) {
            let at = offset - 16
            mobi[at] = UInt8(value >> 24); mobi[at + 1] = UInt8((value >> 16) & 0xFF)
            mobi[at + 2] = UInt8((value >> 8) & 0xFF); mobi[at + 3] = UInt8(value & 0xFF)
        }
        mobi.replaceSubrange(0..<4, with: Data("MOBI".utf8))
        put(UInt32(headerLength), at: 20)
        put(2, at: 24)                       // book
        put(65001, at: 28)                   // UTF-8
        put(6, at: 36)                       // version
        put(UInt32(nameOffset), at: 84)
        put(UInt32(name.count), at: 88)
        put(UInt32(firstImage), at: 108)
        put(0x40, at: 128)                   // has EXTH
        record.append(mobi)
        record.append(exthBlock)
        record.append(name)
        record.append(Data(count: 4))
        return record
    }

    private func kindleHTML() -> String {
        "<html><head><guide></guide></head><body><h1>Chapter One</h1><p>\(prose("fox"))</p><p><img recindex=\"00001\"/></p>"
            + "<mbp:pagebreak/><h1>Chapter Two</h1><p>\(prose("hare"))</p><p>Caf\u{00E9} y se\u{00F1}ora.</p></body></html>"
    }

    /// PalmDOC compression as Kindle tools write it, at its simplest: every byte a literal,
    /// bytes 0x80 and above in runs of one.
    private func palmDOCCompress(_ data: Data) -> Data {
        var output = Data()
        for byte in data {
            if byte == 0 || (0x09...0x7F).contains(byte) { output.append(byte) } else { output.append(contentsOf: [1, byte]) }
        }
        return output
    }

    func testPalmDOCDecompression() {
        // Literals, a run of literals, a space plus a letter, and a back reference.
        let compressed = Data([0x61, 0x62, 0x63, 0x02, 0xE9, 0x80, 0xE1, 0x80, 0x18])
        XCTAssertEqual(MOBIConverter.palmDOCDecompress(compressed), Data([0x61, 0x62, 0x63, 0xE9, 0x80, 0x20, 0x61, 0x80, 0x20, 0x61]))
        XCTAssertEqual(MOBIConverter.palmDOCDecompress(palmDOCCompress(Data("Señora, ¿qué?".utf8))), Data("Señora, ¿qué?".utf8))
    }

    func testTrailingEntriesAreCutFromTextRecords() {
        XCTAssertEqual(MOBIConverter.trailingEntriesSize(Data("hello".utf8) + Data([0xAA, 0x82]), flags: 0b10), 2)
        XCTAssertEqual(MOBIConverter.trailingEntriesSize(Data("hello".utf8) + Data([0xE3, 0x01, 0x81]), flags: 0b11), 3)
        XCTAssertEqual(MOBIConverter.trailingEntriesSize(Data("hello".utf8), flags: 0), 0)
    }

    func testKindleBooksConvertWithTitleAuthorChaptersAndPictures() throws {
        let html = Data(kindleHTML().utf8)
        for compression: UInt16 in [1, 2] {
            let text = compression == 2 ? palmDOCCompress(html) : html
            // A record cut in two for PalmDOC must split between compressed tokens: not after
            // the 0x01 that starts a one-byte run.
            var half = text.count / 2
            if compression == 2, text[half - 1] == 1 { half += 1 }
            let records = [
                mobiHeader(compression: compression, textLength: html.count, textRecords: 2, firstImage: 3,
                           title: "The Long Road", author: "Ana Muñoz"),
                text.prefix(half), text.suffix(from: half), Self.png,
            ]
            let url = folder.appendingPathComponent("road\(compression).mobi")
            try palmDatabase(type: "BOOKMOBI", records: records.map { Data($0) }).write(to: url)
            XCTAssertEqual(EPUBConverter.kind(of: url), .kindle)

            let converted = try EPUBConverter.convertedBook(url)
            XCTAssertEqual(converted.title, "The Long Road")
            XCTAssertEqual(converted.author, "Ana Muñoz")
            XCTAssertEqual(converted.images.count, 1, "compression \(compression)")
            XCTAssertEqual(converted.chapters.map(\.title), ["Chapter One", "Chapter Two"])

            let parsed = try convertAndRead(url)
            XCTAssertEqual(parsed.title, "The Long Road")
            XCTAssertEqual(parsed.author, "Ana Muñoz")
            XCTAssertEqual(parsed.paragraphs.first?.text, prose("fox"))
            XCTAssertEqual(parsed.paragraphs.first?.chapter, "Chapter One")
            XCTAssertEqual(parsed.paragraphs.last?.text, "Café y señora.")
            XCTAssertEqual(parsed.paragraphs.last?.chapter, "Chapter Two")
            XCTAssertEqual(parsed.images.count, 1, "The picture is in the EPUB")
        }
    }

    func testKindleBooksWithDRMAreRefusedWithAReason() throws {
        let html = Data(kindleHTML().utf8)
        let records = [mobiHeader(compression: 1, textLength: html.count, textRecords: 1, encryption: 2, firstImage: 2,
                                  title: "Bought", author: "Store"), html]
        let url = folder.appendingPathComponent("bought.azw3")
        try palmDatabase(type: "BOOKMOBI", records: records).write(to: url)
        XCTAssertThrowsError(try EPUBConverter.convertedBook(url)) { error in
            XCTAssertTrue((error as? BookImportError)?.errorDescription?.contains("DRM") == true, "\(error)")
        }
        XCTAssertThrowsError(try FileStaging.convertedIfNeeded(url)) { error in
            XCTAssertTrue((error as? BookImportError)?.errorDescription?.contains("could not be converted to EPUB") == true, "\(error)")
        }
    }

    func testPalmDOCTextBooksConvert() throws {
        let text = "Chapter 1\n\n\(prose("owl"))\n\nChapter 2\n\n\(prose("cat"))\n"
        var record0 = Data()
        record0.appendBE16(1)
        record0.appendBE16(0)
        record0.appendBE32(UInt32(text.utf8.count))
        record0.appendBE16(1)
        record0.appendBE16(4096)
        record0.appendBE32(0)
        let url = folder.appendingPathComponent("owl.pdb")
        try palmDatabase(type: "TEXtREAd", records: [record0, Data(text.utf8)]).write(to: url)
        XCTAssertEqual(EPUBConverter.kind(of: url), .kindle)
        let parsed = try convertAndRead(url)
        XCTAssertEqual(parsed.title, "Test book")
        XCTAssertEqual(parsed.paragraphs.map(\.text), [prose("owl"), prose("cat")])
        XCTAssertEqual(parsed.paragraphs.map(\.chapter), ["Chapter 1", "Chapter 2"])
    }

    /// Damaged numbers in a Kindle file give an error, or a book without the damaged part. They
    /// never stop the app.
    func testDamagedKindleTablesGiveAnError() throws {
        // Every code is longer than its table says: the phrase number would not fit in an Int.
        var huff = Data([0x48, 0x55, 0x46, 0x46, 0, 0, 0, 0x18])
        huff.appendBE32(16)
        huff.appendBE32(16 + 1024)
        for _ in 0..<256 { huff.appendBE32(8) }
        for _ in 0..<32 {
            huff.appendBE32(.max)
            huff.appendBE32(0)
        }
        var cdic = Data([0x43, 0x44, 0x49, 0x43, 0, 0, 0, 0x10])
        cdic.appendBE32(.max)
        cdic.appendBE32(63)
        cdic.append(Data(count: 16))
        var reader = try HuffCDICReader([huff, cdic])
        XCTAssertThrowsError(try reader.unpack(Data([0xFF, 0xFE, 0xFD, 0xFC])))

        // The table count is the largest number there is, and a picture has a number like it.
        let html = Data("<p>\(prose("fox"))</p><img recindex=\"9223372036854775807\"/>".utf8)
        for compression: UInt16 in [1, 17480] {
            var header = mobiHeader(compression: compression, textLength: html.count, textRecords: 1, firstImage: 2, title: "Bad", author: "Ana")
            header.replaceSubrange(112..<120, with: Data(repeating: 0xFF, count: 8))
            let url = folder.appendingPathComponent("bad\(compression).mobi")
            try palmDatabase(type: "BOOKMOBI", records: [header, html, Self.png]).write(to: url)
            if compression == 1 {
                XCTAssertEqual(try EPUBConverter.convertedBook(url).images.count, 0)
            } else {
                XCTAssertThrowsError(try EPUBConverter.convertedBook(url))
            }
        }
    }

    func testDamagedNumbersInWordAndOpenDocumentFiles() throws {
        let odt = folder.appendingPathComponent("bad.odt")
        let content = """
        <?xml version="1.0" encoding="UTF-8"?>
        <office:document-content xmlns:office="urn:oasis:names:tc:opendocument:xmlns:office:1.0" xmlns:text="urn:oasis:names:tc:opendocument:xmlns:text:1.0">
        <office:body><office:text><text:p>\(prose("wolf"))<text:s text:c="-1"/> End<text:s text:c="9223372036854775807"/>.</text:p></office:text></office:body></office:document-content>
        """
        try ZipWriter.write(entries: [("content.xml", Data(content.utf8))], to: odt)
        XCTAssertTrue(try EPUBConverter.convertedBook(odt).hasText)

        let docx = folder.appendingPathComponent("bad.docx")
        let document = """
        <?xml version="1.0" encoding="UTF-8"?>
        <w:document xmlns:w="http://schemas.openxmlformats.org/wordprocessingml/2006/main"><w:body>
        <w:p><w:pPr><w:outlineLvl w:val="9223372036854775807"/></w:pPr><w:r><w:t>\(prose("bear"))</w:t></w:r></w:p>
        </w:body></w:document>
        """
        try ZipWriter.write(entries: [("word/document.xml", Data(document.utf8))], to: docx)
        XCTAssertTrue(try EPUBConverter.convertedBook(docx).hasText)
    }

    func testAPDBFileThatIsNotABookIsNotOffered() throws {
        let url = folder.appendingPathComponent("debug.pdb")
        try Data("Microsoft C/C++ MSF 7.00\r\n".utf8 + Data(count: 100)).write(to: url)
        XCTAssertNil(EPUBConverter.kind(of: url))
    }

    // MARK: Word, OpenDocument, FictionBook

    func testWordDocumentsConvertWithHeadingsBreaksAndPictures() throws {
        let document = """
        <?xml version="1.0" encoding="UTF-8" standalone="yes"?>
        <w:document xmlns:w="http://schemas.openxmlformats.org/wordprocessingml/2006/main" xmlns:a="http://schemas.openxmlformats.org/drawingml/2006/main" xmlns:r="http://schemas.openxmlformats.org/officeDocument/2006/relationships">
        <w:body>
        <w:p><w:pPr><w:pStyle w:val="Heading1"/></w:pPr><w:r><w:t>First Part</w:t></w:r></w:p>
        <w:p><w:r><w:t xml:space="preserve">\(prose("fox")) </w:t></w:r><w:r><w:rPr><w:b/></w:rPr><w:t>Bold end.</w:t></w:r></w:p>
        <w:p><w:r><w:t>Line one</w:t><w:br/><w:t>line two</w:t></w:r><w:del><w:r><w:delText>deleted words</w:delText></w:r></w:del></w:p>
        <w:p><w:r><w:drawing><a:blip r:embed="rId5"/></w:drawing></w:r></w:p>
        <w:p><w:pPr><w:outlineLvl w:val="0"/></w:pPr><w:r><w:t>Second Part</w:t></w:r></w:p>
        <w:p><w:r><w:t>\(prose("hare"))</w:t></w:r></w:p>
        </w:body></w:document>
        """
        let styles = """
        <?xml version="1.0" encoding="UTF-8"?>
        <w:styles xmlns:w="http://schemas.openxmlformats.org/wordprocessingml/2006/main">
        <w:style w:type="paragraph" w:styleId="Heading1"><w:name w:val="heading 1"/></w:style>
        </w:styles>
        """
        let rels = """
        <?xml version="1.0" encoding="UTF-8"?>
        <Relationships xmlns="http://schemas.openxmlformats.org/package/2006/relationships">
        <Relationship Id="rId5" Type="http://schemas.openxmlformats.org/officeDocument/2006/relationships/image" Target="media/image1.png"/>
        </Relationships>
        """
        let core = """
        <?xml version="1.0" encoding="UTF-8"?>
        <cp:coreProperties xmlns:cp="http://schemas.openxmlformats.org/package/2006/metadata/core-properties" xmlns:dc="http://purl.org/dc/elements/1.1/">
        <dc:title>Field Notes</dc:title><dc:creator>Kim Lee</dc:creator></cp:coreProperties>
        """
        let url = folder.appendingPathComponent("notes.docx")
        try ZipWriter.write(entries: [
            ("[Content_Types].xml", Data("<Types/>".utf8)),
            ("word/document.xml", Data(document.utf8)),
            ("word/styles.xml", Data(styles.utf8)),
            ("word/_rels/document.xml.rels", Data(rels.utf8)),
            ("word/media/image1.png", Self.png),
            ("docProps/core.xml", Data(core.utf8)),
        ], to: url)
        XCTAssertTrue(EPUBConverter.needsConversion(url))

        let converted = try EPUBConverter.convertedBook(url)
        XCTAssertEqual(converted.title, "Field Notes")
        XCTAssertEqual(converted.author, "Kim Lee")
        XCTAssertEqual(converted.images.count, 1)
        XCTAssertEqual(converted.chapters.map(\.title), ["First Part", "Second Part"])
        XCTAssertTrue(converted.chapters[0].blocks.contains(.paragraph("Line one\nline two")), "\(converted.chapters[0].blocks)")

        let parsed = try convertAndRead(url)
        XCTAssertEqual(parsed.title, "Field Notes")
        XCTAssertEqual(parsed.author, "Kim Lee")
        XCTAssertEqual(parsed.paragraphs.first?.text, prose("fox") + " Bold end.")
        XCTAssertEqual(parsed.paragraphs.first?.chapter, "First Part")
        XCTAssertFalse(parsed.paragraphs.contains { $0.text.contains("deleted") }, "Deleted text stays out")
        XCTAssertEqual(parsed.paragraphs.last?.chapter, "Second Part")
    }

    func testOpenDocumentTextConverts() throws {
        let content = """
        <?xml version="1.0" encoding="UTF-8"?>
        <office:document-content xmlns:office="urn:oasis:names:tc:opendocument:xmlns:office:1.0" xmlns:text="urn:oasis:names:tc:opendocument:xmlns:text:1.0">
        <office:body><office:text>
        <text:h text:outline-level="1">Capítulo 1</text:h>
        <text:p>\(prose("lobo"))<text:s text:c="2"/>Fin<text:note><text:note-body><text:p>A footnote.</text:p></text:note-body></text:note>.</text:p>
        <text:h text:outline-level="1">Capítulo 2</text:h>
        <text:p>\(prose("oso"))</text:p>
        </office:text></office:body></office:document-content>
        """
        let meta = """
        <?xml version="1.0" encoding="UTF-8"?>
        <office:document-meta xmlns:office="urn:oasis:names:tc:opendocument:xmlns:office:1.0" xmlns:meta="urn:oasis:names:tc:opendocument:xmlns:meta:1.0" xmlns:dc="http://purl.org/dc/elements/1.1/">
        <office:meta><dc:title>Cuentos</dc:title><meta:initial-creator>Luis Pérez</meta:initial-creator></office:meta></office:document-meta>
        """
        let url = folder.appendingPathComponent("cuentos.odt")
        try ZipWriter.write(entries: [
            ("mimetype", Data("application/vnd.oasis.opendocument.text".utf8)),
            ("content.xml", Data(content.utf8)),
            ("meta.xml", Data(meta.utf8)),
        ], to: url)
        let parsed = try convertAndRead(url)
        XCTAssertEqual(parsed.title, "Cuentos")
        XCTAssertEqual(parsed.author, "Luis Pérez")
        XCTAssertEqual(parsed.paragraphs.map(\.chapter), ["Capítulo 1", "Capítulo 2"])
        XCTAssertEqual(parsed.paragraphs.first?.text, prose("lobo") + " Fin.", "Notes stay out; spaces collapse")
    }

    private func fictionBook() -> String {
        """
        <?xml version="1.0" encoding="UTF-8"?>
        <FictionBook xmlns="http://www.gribuser.ru/xml/fictionbook/2.0" xmlns:l="http://www.w3.org/1999/xlink">
        <description><title-info>
          <author><first-name>Lev</first-name><last-name>Tolstoy</last-name></author>
          <book-title>Short Stories</book-title><lang>ru</lang>
          <coverpage><image l:href="#cover.png"/></coverpage>
        </title-info></description>
        <body>
          <section><title><p>The First Story</p></title>
            <p>\(prose("peasant")) <emphasis>Emphasis</emphasis> stays.</p>
            <image l:href="#cover.png"/>
          </section>
          <section><title><p>The Second Story</p></title><p>\(prose("horse"))</p></section>
        </body>
        <body name="notes"><section><p>A note that stays out.</p></section></body>
        <binary id="cover.png" content-type="image/png">\(Self.png.base64EncodedString())</binary>
        </FictionBook>
        """
    }

    func testFictionBooksConvertPlainAndZipped() throws {
        let plain = folder.appendingPathComponent("stories.fb2")
        try Data(fictionBook().utf8).write(to: plain)
        let zipped = folder.appendingPathComponent("stories2.fb2.zip")
        try ZipWriter.write(entries: [("stories.fb2", Data(fictionBook().utf8))], to: zipped)
        XCTAssertTrue(EPUBConverter.needsConversion(zipped))
        for url in [plain, zipped] {
            let converted = try EPUBConverter.convertedBook(url)
            XCTAssertNotNil(converted.cover, url.lastPathComponent)
            XCTAssertEqual(converted.language, "ru")
            let parsed = try convertAndRead(url)
            XCTAssertEqual(parsed.title, "Short Stories")
            XCTAssertEqual(parsed.author, "Lev Tolstoy")
            XCTAssertEqual(parsed.paragraphs.map(\.chapter), ["The First Story", "The Second Story"])
            XCTAssertEqual(parsed.paragraphs.first?.text, prose("peasant") + " Emphasis stays.")
            XCTAssertFalse(parsed.paragraphs.contains { $0.text.contains("note that stays out") })
        }
        let epubs = try FileManager.default.contentsOfDirectory(atPath: folder.appendingPathComponent("out").path).sorted()
        XCTAssertEqual(epubs, ["stories.epub", "stories2.epub"], "\".fb2.zip\" gives \".epub\", not \".fb2.epub\"")
    }

    // MARK: Formats Bookscroll reads

    func testTextFilesConvertToo() throws {
        let url = folder.appendingPathComponent("Plain.txt")
        try Data("Chapter 1\n\n\(prose("dog"))\n\nChapter 2\n\n\(prose("cow"))\n".utf8).write(to: url)
        XCTAssertEqual(EPUBConverter.kind(of: url), .text)
        XCTAssertFalse(EPUBConverter.needsConversion(url), "Text is imported as it is")
        let parsed = try convertAndRead(url)
        XCTAssertEqual(parsed.paragraphs.map(\.text), [prose("dog"), prose("cow")])
        XCTAssertEqual(parsed.paragraphs.map(\.chapter), ["Chapter 1", "Chapter 2"])
    }

    func testAnEPUBIsNotConvertedAgain() throws {
        let url = folder.appendingPathComponent("book.epub")
        try EPUBFixture.write(to: url)
        XCTAssertNil(EPUBConverter.kind(of: url))
        XCTAssertThrowsError(try EPUBConverter.convertedBook(url))
        XCTAssertEqual(try FileStaging.convertedIfNeeded(url), url)
    }

    func testConvertedFilesAreNamedAfterTheFileAndNeverOverwrite() throws {
        let url = folder.appendingPathComponent("Notes.txt")
        try Data("Chapter 1\n\n\(prose("bee"))\n\nChapter 2\n\n\(prose("ant"))\n\nEnd.".utf8).write(to: url)
        let out = folder.appendingPathComponent("out", isDirectory: true)
        let first = try EPUBConverter.convert(url, into: out)
        let second = try EPUBConverter.convert(url, into: out)
        XCTAssertEqual(first.lastPathComponent, "Notes.epub")
        XCTAssertEqual(second.lastPathComponent, "Notes 2.epub")
    }

    func testFileKinds() {
        func kind(_ name: String) -> EPUBConverter.Kind? { EPUBConverter.kind(of: URL(fileURLWithPath: "/tmp/\(name)")) }
        XCTAssertEqual(kind("a.MOBI"), .kindle)
        XCTAssertEqual(kind("a.azw3"), .kindle)
        XCTAssertEqual(kind("a.azw"), .kindle)
        XCTAssertEqual(kind("a.prc"), .kindle)
        XCTAssertEqual(kind("a.docx"), .word)
        XCTAssertEqual(kind("a.odt"), .openDocument)
        XCTAssertEqual(kind("a.fbz"), .fictionBook)
        XCTAssertEqual(kind("a.rtfd"), .rtfd)
        XCTAssertEqual(kind("a.md"), .markdown)
        XCTAssertEqual(kind("a.pdf"), .pdf)
        XCTAssertNil(kind("a.doc"), "Old Word files cannot be converted")
        XCTAssertNil(kind("a.pages"))
        XCTAssertNil(kind("a.jpg"))
        XCTAssertEqual(EPUBConverter.summary(of: [URL(fileURLWithPath: "/tmp/a.mobi"), URL(fileURLWithPath: "/tmp/b.mobi"), URL(fileURLWithPath: "/tmp/c.docx")]),
                       "2 \(EPUBConverter.Kind.kindle.label), 1 \(EPUBConverter.Kind.word.label)")
    }

    // MARK: Staging and the prompt

    func testStagingConvertsAWordFileToAnEPUB() throws {
        let document = """
        <?xml version="1.0" encoding="UTF-8"?>
        <w:document xmlns:w="http://schemas.openxmlformats.org/wordprocessingml/2006/main"><w:body>
        <w:p><w:r><w:t>\(prose("crow"))</w:t></w:r></w:p></w:body></w:document>
        """
        let url = folder.appendingPathComponent("Crow.docx")
        try ZipWriter.write(entries: [("word/document.xml", Data(document.utf8))], to: url)
        let staged = try FileStaging.convertedIfNeeded(url)
        XCTAssertEqual(staged.lastPathComponent, "Crow.epub")
        let parsed = try BookImporter.parse(url: staged) { _ in }
        XCTAssertEqual(parsed.title, "Crow", "No title in the document: the file name")
        XCTAssertEqual(parsed.paragraphs.map(\.text), [prose("crow")])
    }

    func testTheConversionPromptFollowsTheSetting() throws {
        let defaults = try XCTUnwrap(UserDefaults(suiteName: "ConverterTests"))
        defaults.removePersistentDomain(forName: "ConverterTests")
        let app = AppModel(container: try Fixtures.makeContainer())
        let files = [folder.appendingPathComponent("a.mobi"), folder.appendingPathComponent("b.docx")]
        var answers: [Bool] = []

        XCTAssertEqual(ConversionChoice.current(defaults), .ask)
        app.confirmConversion(of: files, defaults: defaults) { answers.append($0) }
        XCTAssertEqual(app.conversionPrompts.count, 1, "Ask Each Time shows a pop-up")
        XCTAssertEqual(answers, [])
        let prompt = try XCTUnwrap(app.conversionPrompts.first)
        XCTAssertEqual(prompt.title, "Convert 2 Files to EPUB?")
        XCTAssertTrue(prompt.message.contains(EPUBConverter.Kind.kindle.label))

        app.answerConversion(prompt, convert: true, always: true, defaults: defaults)
        XCTAssertEqual(answers, [true])
        XCTAssertTrue(app.conversionPrompts.isEmpty)
        XCTAssertEqual(ConversionChoice.current(defaults), .always, "Always Convert stops the asking")

        app.confirmConversion(of: files, defaults: defaults) { answers.append($0) }
        XCTAssertEqual(answers, [true, true])
        XCTAssertTrue(app.conversionPrompts.isEmpty)

        defaults.set(ConversionChoice.never.rawValue, forKey: ConversionChoice.key)
        app.confirmConversion(of: files, defaults: defaults) { answers.append($0) }
        XCTAssertEqual(answers, [true, true, false])

        app.confirmConversion(of: [], defaults: defaults) { answers.append($0) }
        XCTAssertEqual(answers.count, 3, "No files: nothing is asked")

        defaults.removeObject(forKey: ConversionChoice.key)
        app.confirmConversion(of: [files[0]], defaults: defaults) { answers.append($0) }
        XCTAssertEqual(app.conversionPrompts.first?.title, "Convert \u{201C}a.mobi\u{201D} to EPUB?")
        app.answerConversion(try XCTUnwrap(app.conversionPrompts.first), convert: false, defaults: defaults)
        XCTAssertEqual(answers, [true, true, false, false])
        XCTAssertEqual(ConversionChoice.current(defaults), .ask, "Don\u{2019}t Import keeps asking")
        defaults.removePersistentDomain(forName: "ConverterTests")
    }
}

private extension Data {
    mutating func appendBE16(_ value: UInt16) {
        append(UInt8(value >> 8))
        append(UInt8(value & 0xFF))
    }

    mutating func appendBE32(_ value: UInt32) {
        appendBE16(UInt16(value >> 16))
        appendBE16(UInt16(value & 0xFFFF))
    }
}
