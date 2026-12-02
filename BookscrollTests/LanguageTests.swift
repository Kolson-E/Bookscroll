import XCTest
@testable import Bookscroll

/// Books in Spanish and Japanese: their encodings, file names inside EPUBs, line breaks,
/// furigana, chapter headings, word counts and search.
final class LanguageTests: XCTestCase {
    private var folder: URL!

    override func setUpWithError() throws {
        folder = try Fixtures.temporaryDirectory()
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: folder)
    }

    private func write(_ data: Data, name: String) throws -> URL {
        let url = folder.appendingPathComponent(name)
        try data.write(to: url)
        return url
    }

    private let japanese = """
    第一章　旅立ち

    吾輩は猫である。名前はまだ無い。どこで生れたかとんと見当がつかぬ。

    何でも薄暗いじめじめした所でニャーニャー泣いていた事だけは記憶している。

    第二章　出会い

    吾輩はここで始めて人間というものを見た。
    """

    private let spanish = """
    Capítulo 1

    En un lugar de la Mancha, de cuyo nombre no quiero acordarme, no ha mucho tiempo que vivía un hidalgo.

    ¿Qué año era? ¡Nadie lo sabía! El niño comió piña con señora Muñoz.

    CAPÍTULO SEGUNDO

    Limpias, pues, sus armas, hecho del morrión celada, no quiso aguardar más tiempo.
    """

    // MARK: Encodings

    func testJapaneseTextInEveryCommonEncodingImports() throws {
        for (encoding, name) in [(String.Encoding.utf8, "utf8.txt"), (.shiftJIS, "sjis.txt"), (.japaneseEUC, "euc.txt"),
                                 (.iso2022JP, "jis.txt"), (.utf16LittleEndian, "utf16.txt")] {
            let url = try write(try XCTUnwrap(japanese.data(using: encoding), name), name: name)
            XCTAssertEqual(try BookImporter.detectFormat(url), .text, name)
            let parsed = try BookImporter.parse(url: url) { _ in }
            XCTAssertEqual(parsed.paragraphs.first?.text, "吾輩は猫である。名前はまだ無い。どこで生れたかとんと見当がつかぬ。", name)
            XCTAssertEqual(parsed.paragraphs.first?.chapter, "第一章 旅立ち", name)
            XCTAssertEqual(parsed.paragraphs.last?.chapter, "第二章 出会い", name)
        }
    }

    /// The first bytes of a file decide whether it is text. A Japanese character cut in two at
    /// the end of those bytes does not make the file "not text".
    func testAFileWhoseFirstBytesEndInsideACharacterIsText() throws {
        var text = ""
        while text.utf8.count < 1023 { text += "あ" }
        text = "ab" + text + "\n\n終わり。"
        XCTAssertEqual(Data(text.utf8).prefix(1024).last.map { $0 & 0xC0 }, 0x80, "The 1024th byte is inside a character")
        let url = try write(Data(text.utf8), name: "long.txt")
        XCTAssertEqual(try BookImporter.detectFormat(url), .text)
        XCTAssertNotNil(TextBookParser.decode(Data(text.utf8).prefix(1024), isPrefix: true))
        let markdown = try write(Data(("# 題名\n\n" + text).utf8), name: "long.md")
        XCTAssertEqual(try BookImporter.detectFormat(markdown), .markdown)
    }

    func testSpanishTextInWindowsAndLatinEncodingsIsNotReadAsJapanese() throws {
        for (encoding, name) in [(String.Encoding.utf8, "utf8.txt"), (.windowsCP1252, "cp1252.txt"), (.isoLatin1, "latin1.txt")] {
            let url = try write(try XCTUnwrap(spanish.data(using: encoding), name), name: name)
            let parsed = try BookImporter.parse(url: url) { _ in }
            XCTAssertEqual(parsed.paragraphs.count, 3, name)
            XCTAssertEqual(parsed.paragraphs[1].text, "¿Qué año era? ¡Nadie lo sabía! El niño comió piña con señora Muñoz.", name)
            XCTAssertEqual(parsed.paragraphs[0].chapter, "Capítulo 1", name)
            XCTAssertEqual(parsed.paragraphs[2].chapter, "CAPÍTULO SEGUNDO", name)
        }
    }

    func testDeclaredEncodingsAreUsed() throws {
        let html = "<?xml version=\"1.0\" encoding=\"Shift_JIS\"?><html><body><p>日本語の本。</p></body></html>"
        let data = try XCTUnwrap(html.data(using: .shiftJIS))
        XCTAssertEqual(TextDecoding.declaredEncoding(data), .shiftJIS)
        XCTAssertEqual(EPUBArchive.decodeText(data)?.contains("日本語の本。"), true)
        let meta = "<html><head><meta charset=\"EUC-JP\"></head><body><p>日本語</p></body></html>"
        XCTAssertEqual(TextDecoding.declaredEncoding(try XCTUnwrap(meta.data(using: .japaneseEUC))), .japaneseEUC)
        XCTAssertNil(TextDecoding.declaredEncoding(Data("Plain text with charset=EUC-JP in it".utf8)))
    }

    func testBinaryDataIsStillNotText() {
        XCTAssertNil(TextBookParser.decode(Data([0x41, 0x00, 0x42])))
        XCTAssertNil(TextBookParser.decode(Data([0x89, 0x50, 0x4E, 0x47, 0x00, 0x00, 0x00, 0x0D, 0xFF, 0x00, 0x13, 0x00])))
    }

    // MARK: Text

    func testHardWrappedJapaneseLinesJoinWithoutSpaces() {
        // Paragraphs split on blank lines once there are three of them.
        let parsed = TextBookParser.parsePlain("吾輩は猫で\nある。名前は\nまだ無い。\n\nThe cat\nspoke.\n\n終わり。", title: nil, author: nil, fallbackTitle: "猫", format: .text)
        XCTAssertEqual(parsed.paragraphs.map(\.text), ["吾輩は猫である。名前はまだ無い。", "The cat spoke.", "終わり。"])
        XCTAssertEqual(PDFParagraphDetector.joinLines(["吾輩は猫で", "ある。"]), "吾輩は猫である。")
        XCTAssertEqual(PDFParagraphDetector.joinLines(["猫は", "Tama と言う。"]), "猫は Tama と言う。")
        XCTAssertTrue(PDFParagraphDetector.endsWithTerminalPunctuation("名前はまだ無い。"))
        XCTAssertTrue(PDFParagraphDetector.endsWithTerminalPunctuation("「そうか！」"))
    }

    func testRubyReadingsAreLeftOutOfTheText() {
        let html = "<p><ruby>吾輩<rt>わがはい</rt></ruby>は<ruby>猫<rp>(</rp><rt>ねこ</rt><rp>)</rp></ruby>である。</p><p><ruby>名<rt>な</ruby>前</p>"
        XCTAssertEqual(HTMLTextExtractor.blocks(from: html).map(\.text), ["吾輩は猫である。", "名前"])
        XCTAssertEqual(HTMLTextExtractor.blocks(from: "<p>吾輩は\n猫である。</p><p>The\ncat</p>").map(\.text), ["吾輩は猫である。", "The cat"])
    }

    func testSpanishAndJapaneseChapterHeadings() {
        for heading in ["Capítulo 3", "CAPÍTULO PRIMERO", "Libro I", "Parte segunda", "Prólogo", "Epílogo.", "Tomo II",
                        "第一章", "第十二章　別れ", "第2部", "第３巻", "第一話 始まり", "序章", "終章", "あとがき", "プロローグ"] {
            XCTAssertTrue(TextBookParser.isChapterHeading(heading), heading)
        }
        // NFD: "í" written as "i" and an accent.
        XCTAssertTrue(TextBookParser.isChapterHeading("Capi\u{0301}tulo 4"))
        for sentence in ["Parte de mí lo sabía.", "第一章で彼は言った。", "Libro, cuaderno y lápiz;", "猫である。"] {
            XCTAssertFalse(TextBookParser.isChapterHeading(sentence), sentence)
        }
    }

    func testJapaneseWordsAreCountedByCharacters() {
        XCTAssertEqual(TextUtils.wordCount("吾輩は猫である"), 4, "Seven characters, about four words")
        XCTAssertEqual(TextUtils.wordCount("猫 cat 犬"), 2)
        XCTAssertEqual(TextUtils.wordCount("El niño comió piña."), 4)
        XCTAssertEqual(TextUtils.wordCount("吾輩は\n猫である"), TextUtils.wordCount("吾輩は猫である"))
        // Passages of Japanese text are cut to a readable length, not one passage per paragraph.
        let long = String(repeating: "吾輩は猫である。名前はまだ無い。", count: 60)
        let segmented = Segmenter.segment([ParsedParagraph(text: long, chapter: "")])
        XCTAssertGreaterThan(segmented.passages.count, 3)
    }

    // MARK: EPUB

    private func epub(chapterPath: String, href: String, utf8Flag: Bool, text: String) throws -> URL {
        let opf = """
        <?xml version="1.0" encoding="UTF-8"?>
        <package xmlns="http://www.idpf.org/2007/opf" version="3.0" unique-identifier="id">
          <metadata xmlns:dc="http://purl.org/dc/elements/1.1/">
            <dc:identifier id="id">urn:uuid:language-test</dc:identifier>
            <dc:title>\(text.prefix(4))</dc:title>
            <dc:creator>Autor</dc:creator>
            <dc:language>ja</dc:language>
          </metadata>
          <manifest><item id="c1" href="\(href)" media-type="application/xhtml+xml"/></manifest>
          <spine><itemref idref="c1"/></spine>
        </package>
        """
        // Six paragraphs: a document under 40 words is taken as a cover or contents page.
        let paragraphs = String(repeating: "<p>\(text)</p>", count: 6)
        let chapter = "<?xml version=\"1.0\" encoding=\"UTF-8\"?><html xmlns=\"http://www.w3.org/1999/xhtml\"><body>\(paragraphs)</body></html>"
        let url = folder.appendingPathComponent(UUID().uuidString + ".epub")
        try ZipWriter.write(entries: [
            ("mimetype", Data("application/epub+zip".utf8)),
            ("META-INF/container.xml", Data(EPUBFixture.container.utf8)),
            ("OEBPS/content.opf", Data(opf.utf8)),
            ("OEBPS/" + chapterPath, Data(chapter.utf8)),
        ], to: url, utf8Flag: utf8Flag)
        return url
    }

    func testEPUBFilesWithSpanishAndJapaneseNamesAreFound() throws {
        let cases: [(path: String, href: String, flag: Bool)] = [
            ("Texto/capítulo 1.xhtml", "Texto/cap%C3%ADtulo%201.xhtml", false),
            ("Texto/capítulo 1.xhtml", "Texto/capítulo 1.xhtml", true),
            ("本文/第一章.xhtml", "本文/第一章.xhtml", false),
            ("Texto/capi\u{0301}tulo.xhtml", "Texto/cap%C3%ADtulo.xhtml", true),
        ]
        for item in cases {
            let url = try epub(chapterPath: item.path, href: item.href, utf8Flag: item.flag, text: "吾輩は猫である。名前はまだ無い。")
            let parsed = try BookImporter.parse(url: url) { _ in }
            XCTAssertEqual(parsed.paragraphs.first?.text, "吾輩は猫である。名前はまだ無い。", item.path)
        }
    }

    // MARK: Search

    func testJapaneseSearchFindsWordsInsideSentences() throws {
        XCTAssertEqual(SearchIndex.matchExpression(for: "猫"), "\"猫\"")
        XCTAssertEqual(SearchIndex.matchExpression(for: "名前 cat"), "\"名 前\" cat*")
        XCTAssertEqual(SearchIndex.matchExpression(for: "Tokyo 東京"), "tokyo \"東 京\"")
        XCTAssertEqual(SearchIndex.matchExpression(for: "Stone bridge"), "stone bridge*", "Other languages are as before")

        let book = UUID()
        for contentless in [true, false] where !contentless || SearchIndex.supportsContentless {
            let index = try SearchIndex.inMemory(contentless: contentless)
            try index.add(bookID: book, ordinal: 1, paragraphs: [
                SegmentRecord(bookID: book, style: .paragraph, index: 0, charStart: 0, charEnd: 20, chapter: "", text: "吾輩は猫である。名前はまだ無い。"),
                SegmentRecord(bookID: book, style: .paragraph, index: 1, charStart: 21, charEnd: 40, chapter: "", text: "前の名は無い。"),
                SegmentRecord(bookID: book, style: .paragraph, index: 2, charStart: 41, charEnd: 90, chapter: "", text: "El niño comió piña con la señora."),
            ])
            XCTAssertEqual(index.search("名前").map(\.index), [0], "The characters must be next to each other")
            XCTAssertEqual(Set(index.search("無い").map(\.index)), [0, 1])
            XCTAssertEqual(index.search("pina").map(\.index), [2], "Accents do not matter")
            if !contentless {
                let snippet = try XCTUnwrap(index.search("猫").first?.snippet)
                XCTAssertFalse(snippet.contains(" "), "No spaces between Japanese characters: \(snippet)")
                XCTAssertTrue(snippet.contains("\(SearchIndex.markStart)猫\(SearchIndex.markEnd)"), snippet)
            }
        }
        let made = SearchSnippet.make(text: "吾輩は猫である。", query: "猫")
        XCTAssertEqual(made, "吾輩は\(SearchIndex.markStart)猫\(SearchIndex.markEnd)である。")
    }
}
