import Foundation
import UIKit
import ZIPFoundation

/// The files inside a ZIP-based document (DOCX, ODT, FBZ).
struct ZipDocument {
    private let archive: Archive
    private var entries: [String: Entry] = [:]
    private let limit: UnpackLimit

    init(url: URL, kind: String, limit: UnpackLimit = UnpackLimit()) throws {
        self.limit = limit
        do {
            archive = try Archive(url: url, accessMode: .read, pathEncoding: nil)
        } catch {
            throw BookImportError.unreadable("It is not a valid \(kind) file (it should be a ZIP archive).")
        }
        for entry in archive where entry.type == .file {
            entries[entry.path.precomposedStringWithCanonicalMapping.lowercased()] = entry
            let utf8 = entry.path(using: .utf8)
            if !utf8.isEmpty { entries[utf8.precomposedStringWithCanonicalMapping.lowercased()] = entries[utf8.precomposedStringWithCanonicalMapping.lowercased()] ?? entry }
        }
    }

    var paths: [String] { Array(entries.keys) }

    func data(_ path: String) -> Data? {
        guard let entry = entries[path.precomposedStringWithCanonicalMapping.lowercased()] else { return nil }
        // The converter keeps every picture until the EPUB is written.
        return try? limit.read(isKept: true) { consumer in
            _ = try archive.extract(entry, skipCRC32: false) { chunk in try consumer(chunk) }
        }
    }
}

/// The local part of an XML name ("w:p" gives "p").
private func localName(_ name: String) -> String {
    name.split(separator: ":").last.map(String.init) ?? name
}

/// An attribute by its local name ("r:embed", "xlink:href").
private func attribute(_ attributes: [String: String], _ name: String) -> String? {
    attributes.first { localName($0.key) == name }?.value
}

private func parse(_ data: Data, with delegate: XMLParserDelegate) {
    let parser = XMLParser(data: data)
    parser.shouldResolveExternalEntities = false
    parser.delegate = delegate
    parser.parse()
}

/// The text of the first element with each of the given local names (document metadata).
private final class MetadataReader: NSObject, XMLParserDelegate {
    private let names: Set<String>
    private(set) var values: [String: String] = [:]
    private var current: String?
    private var text = ""

    init(names: Set<String>) { self.names = names }

    func parser(_ parser: XMLParser, didStartElement elementName: String, namespaceURI: String?, qualifiedName qName: String?, attributes attributeDict: [String: String] = [:]) {
        let name = localName(elementName)
        if names.contains(name), values[name] == nil { current = name; text = "" }
    }

    func parser(_ parser: XMLParser, foundCharacters string: String) {
        if current != nil { text += string }
    }

    func parser(_ parser: XMLParser, didEndElement elementName: String, namespaceURI: String?, qualifiedName qName: String?) {
        if let name = current, localName(elementName) == name {
            let value = TextUtils.singleLine(text)
            if !value.isEmpty { values[name] = value }
            current = nil
        }
    }

    static func read(_ data: Data?, _ names: Set<String>) -> [String: String] {
        guard let data else { return [:] }
        let reader = MetadataReader(names: names)
        parse(data, with: reader)
        return reader.values
    }
}

// MARK: Word (DOCX)

/// Word documents: paragraphs, headings (by style or outline level), line breaks and
/// pictures. Deleted text and field codes are left out.
enum DOCXConverter {
    static func convert(_ url: URL, fallbackTitle: String) throws -> ConvertedBook {
        let zip = try ZipDocument(url: url, kind: "Word")
        guard let document = zip.data("word/document.xml") else {
            throw BookImportError.unreadable("It is not a Word document (word/document.xml is missing). Old .doc files cannot be converted: save it as .docx in Word or Pages first.")
        }
        let core = MetadataReader.read(zip.data("docProps/core.xml"), ["title", "creator"])
        var book = ConvertedBook(title: core["title"] ?? fallbackTitle, author: core["creator"] ?? "")

        let styles = StyleReader()
        if let data = zip.data("word/styles.xml") { parse(data, with: styles) }
        let relations = RelationReader()
        if let data = zip.data("word/_rels/document.xml.rels") { parse(data, with: relations) }

        var imageIndex: [String: Int] = [:]
        let reader = DocumentReader(styleLevels: styles.levels) { id in
            if let index = imageIndex[id] { return index }
            guard let target = relations.targets[id] else { return nil }
            let path = EPUBPath.resolve(target, relativeTo: "word")
            guard let data = zip.data(path), let index = book.addImage(data) else { return nil }
            imageIndex[id] = index
            return index
        }
        parse(document, with: reader)
        book.chapters = ConvertedBook.chapters(from: reader.blocks)
        guard book.hasText else { throw BookImportError.noText }
        return book
    }

    /// Heading levels of paragraph styles: "heading 1"…"heading 6", "Title", or an outline level.
    private final class StyleReader: NSObject, XMLParserDelegate {
        var levels: [String: Int] = [:]
        private var styleID: String?

        func parser(_ parser: XMLParser, didStartElement elementName: String, namespaceURI: String?, qualifiedName qName: String?, attributes: [String: String] = [:]) {
            switch localName(elementName) {
            case "style": styleID = attribute(attributes, "styleId")
            case "name":
                guard let id = styleID, let name = attribute(attributes, "val")?.lowercased() else { return }
                if name == "title" { levels[id] = 1 }
                if name.hasPrefix("heading "), let level = Int(name.dropFirst("heading ".count)), (1...6).contains(level) { levels[id] = level }
            case "outlineLvl":
                guard let id = styleID, levels[id] == nil, let level = attribute(attributes, "val").flatMap(Int.init), (0..<6).contains(level) else { return }
                levels[id] = level + 1
            default: break
            }
        }

        func parser(_ parser: XMLParser, didEndElement elementName: String, namespaceURI: String?, qualifiedName qName: String?) {
            if localName(elementName) == "style" { styleID = nil }
        }
    }

    /// Relationship ids and their targets ("rId5" → "media/image1.png").
    private final class RelationReader: NSObject, XMLParserDelegate {
        var targets: [String: String] = [:]

        func parser(_ parser: XMLParser, didStartElement elementName: String, namespaceURI: String?, qualifiedName qName: String?, attributes: [String: String] = [:]) {
            guard localName(elementName) == "Relationship", attribute(attributes, "TargetMode") != "External",
                  let id = attribute(attributes, "Id"), let target = attribute(attributes, "Target") else { return }
            targets[id] = target
        }
    }

    private final class DocumentReader: NSObject, XMLParserDelegate {
        private(set) var blocks: [ConvertedBook.Block] = []
        private let styleLevels: [String: Int]
        private let image: (String) -> Int?
        private var depth = 0
        private var text = ""
        private var level: Int?
        private var outline: Int?
        private var inText = false
        private var inProperties = 0
        private var skipped = 0
        private var images: [Int] = []

        init(styleLevels: [String: Int], image: @escaping (String) -> Int?) {
            self.styleLevels = styleLevels
            self.image = image
        }

        func parser(_ parser: XMLParser, didStartElement elementName: String, namespaceURI: String?, qualifiedName qName: String?, attributes: [String: String] = [:]) {
            switch localName(elementName) {
            case "p":
                depth += 1
                if depth == 1 { text = ""; level = nil; outline = nil; images = [] }
            case "pPr", "rPr": inProperties += 1
            case "pStyle" where depth > 0: level = attribute(attributes, "val").flatMap { styleLevels[$0] }
            case "outlineLvl" where depth > 0: outline = attribute(attributes, "val").flatMap(Int.init)
            case "t" where skipped == 0: inText = true
            case "tab" where depth > 0 && inProperties == 0: text += " "
            case "br", "cr": if depth > 0 { text += "\n" }
            case "blip": if let id = attribute(attributes, "embed"), let index = image(id) { images.append(index) }
            case "imagedata": if let id = attribute(attributes, "id"), let index = image(id) { images.append(index) }
            case "del", "delText", "instrText": skipped += 1
            default: break
            }
        }

        func parser(_ parser: XMLParser, foundCharacters string: String) {
            if inText && skipped == 0 { text += string }
        }

        func parser(_ parser: XMLParser, didEndElement elementName: String, namespaceURI: String?, qualifiedName qName: String?) {
            switch localName(elementName) {
            case "t": inText = false
            case "pPr", "rPr": inProperties = max(0, inProperties - 1)
            case "del", "delText", "instrText": skipped = max(0, skipped - 1)
            case "p":
                depth = max(0, depth - 1)
                guard depth == 0 else { return }
                let paragraph = text.split(separator: "\n", omittingEmptySubsequences: false)
                    .map { TextUtils.singleLine(String($0)) }
                    .joined(separator: "\n")
                    .trimmingCharacters(in: .whitespacesAndNewlines)
                let headingLevel = outline.map { min(max($0, 0), 9) + 1 } ?? level
                if !paragraph.isEmpty {
                    if let headingLevel, (1...6).contains(headingLevel), paragraph.count <= 200 {
                        blocks.append(.heading(level: headingLevel, text: paragraph.replacingOccurrences(of: "\n", with: " ")))
                    } else {
                        blocks.append(.paragraph(paragraph))
                    }
                }
                blocks += images.map { .image($0, alt: "") }
            default: break
            }
        }
    }
}

// MARK: OpenDocument (ODT)

/// OpenDocument text (LibreOffice, Google Docs downloads): headings, paragraphs, spaces,
/// line breaks and pictures. Notes, comments and tables of contents are left out.
enum ODTConverter {
    static func convert(_ url: URL, fallbackTitle: String) throws -> ConvertedBook {
        let zip = try ZipDocument(url: url, kind: "OpenDocument")
        guard let content = zip.data("content.xml") else {
            throw BookImportError.unreadable("It is not an OpenDocument text file (content.xml is missing).")
        }
        let meta = MetadataReader.read(zip.data("meta.xml"), ["title", "initial-creator", "creator"])
        var book = ConvertedBook(title: meta["title"] ?? fallbackTitle, author: meta["initial-creator"] ?? meta["creator"] ?? "")
        var imageIndex: [String: Int] = [:]
        let reader = Reader { href in
            if let index = imageIndex[href] { return index }
            guard let data = zip.data(EPUBPath.resolve(href, relativeTo: "")), let index = book.addImage(data) else { return nil }
            imageIndex[href] = index
            return index
        }
        parse(content, with: reader)
        book.chapters = ConvertedBook.chapters(from: reader.blocks)
        guard book.hasText else { throw BookImportError.noText }
        return book
    }

    private final class Reader: NSObject, XMLParserDelegate {
        private(set) var blocks: [ConvertedBook.Block] = []
        private let image: (String) -> Int?
        private var depth = 0
        private var level: Int?
        private var text = ""
        private var skipped = 0
        private var images: [Int] = []
        private static let skippedElements: Set<String> = ["note", "annotation", "tracked-changes", "table-of-content", "alphabetical-index", "illustration-index"]

        init(image: @escaping (String) -> Int?) { self.image = image }

        func parser(_ parser: XMLParser, didStartElement elementName: String, namespaceURI: String?, qualifiedName qName: String?, attributes: [String: String] = [:]) {
            let name = localName(elementName)
            if Self.skippedElements.contains(name) { skipped += 1; return }
            guard skipped == 0 else { return }
            switch name {
            case "p", "h":
                depth += 1
                if depth == 1 {
                    text = ""
                    images = []
                    level = name == "h" ? (attribute(attributes, "outline-level").flatMap(Int.init) ?? 1) : nil
                }
            case "s": if depth > 0 { text += String(repeating: " ", count: min(max(attribute(attributes, "c").flatMap(Int.init) ?? 1, 0), 100)) }
            case "tab": if depth > 0 { text += " " }
            case "line-break": if depth > 0 { text += "\n" }
            case "image":
                if let href = attribute(attributes, "href"), !href.hasPrefix("http"), let index = image(href) { images.append(index) }
            default: break
            }
        }

        func parser(_ parser: XMLParser, foundCharacters string: String) {
            if skipped == 0, depth > 0 { text += string }
        }

        func parser(_ parser: XMLParser, didEndElement elementName: String, namespaceURI: String?, qualifiedName qName: String?) {
            let name = localName(elementName)
            if Self.skippedElements.contains(name) { skipped = max(0, skipped - 1); return }
            guard skipped == 0, name == "p" || name == "h" else { return }
            depth = max(0, depth - 1)
            guard depth == 0 else { return }
            let paragraph = text.split(separator: "\n", omittingEmptySubsequences: false)
                .map { TextUtils.singleLine(String($0)) }
                .joined(separator: "\n")
                .trimmingCharacters(in: .whitespacesAndNewlines)
            if !paragraph.isEmpty {
                if let level { blocks.append(.heading(level: min(max(level, 1), 6), text: paragraph.replacingOccurrences(of: "\n", with: " "))) }
                else { blocks.append(.paragraph(paragraph)) }
            }
            blocks += images.map { .image($0, alt: "") }
        }
    }
}

// MARK: FictionBook (FB2)

/// FictionBook 2: title, authors, language and cover from the description; sections as
/// chapters; paragraphs, poems, epigraphs and pictures (kept in the file as Base64). Notes
/// bodies are left out.
enum FB2Converter {
    static func convert(_ url: URL, fallbackTitle: String) throws -> ConvertedBook {
        var data = try Data(contentsOf: url)
        if data.starts(with: [0x50, 0x4B]) {
            // .fbz / .fb2.zip: the book is the .fb2 file inside.
            let zip = try ZipDocument(url: url, kind: "FictionBook")
            guard let path = zip.paths.first(where: { $0.hasSuffix(".fb2") }), let inner = zip.data(path) else {
                throw BookImportError.unreadable("The ZIP archive holds no .fb2 book.")
            }
            data = inner
        }
        let reader = Reader()
        let parser = XMLParser(data: data)
        parser.shouldResolveExternalEntities = false
        parser.delegate = reader
        guard parser.parse() || !reader.items.isEmpty else {
            throw BookImportError.unreadable("It is not a valid FictionBook file (\(parser.parserError?.localizedDescription ?? "bad XML")).")
        }
        var book = ConvertedBook(title: reader.title.isEmpty ? fallbackTitle : reader.title, author: reader.authors.joined(separator: ", "))
        book.language = reader.language
        var imageIndex: [String: Int] = [:]
        func image(_ id: String) -> Int? {
            if let index = imageIndex[id] { return index }
            guard let data = reader.binaries[id], let index = book.addImage(data) else { return nil }
            imageIndex[id] = index
            return index
        }
        if let cover = reader.coverID { book.cover = image(cover) }
        var blocks: [ConvertedBook.Block] = []
        for item in reader.items {
            switch item {
            case let .block(block): blocks.append(block)
            case let .image(id): if let index = image(id) { blocks.append(.image(index, alt: "")) }
            }
        }
        book.chapters = ConvertedBook.chapters(from: blocks)
        guard book.hasText else { throw BookImportError.noText }
        return book
    }

    private enum Item {
        case block(ConvertedBook.Block)
        case image(String)
    }

    private final class Reader: NSObject, XMLParserDelegate {
        var title = ""
        var authors: [String] = []
        var language = ""
        var coverID: String?
        var binaries: [String: Data] = [:]
        private(set) var items: [Item] = []

        private var path: [String] = []
        private var text = ""
        private var authorParts: [String] = []
        private var sectionDepth = 0
        private var titleParts: [String] = []
        private var inTitle = false
        private var skippedBody = false
        private var binaryID: String?
        private var binaryText = ""

        /// Elements inside a paragraph: their text is part of it.
        private static let inline: Set<String> = ["emphasis", "strong", "a", "style", "strikethrough", "sub", "sup", "code"]

        private func id(_ attributes: [String: String]) -> String? {
            guard let href = attribute(attributes, "href"), href.hasPrefix("#") else { return nil }
            return String(href.dropFirst())
        }

        func parser(_ parser: XMLParser, didStartElement elementName: String, namespaceURI: String?, qualifiedName qName: String?, attributes: [String: String] = [:]) {
            let name = localName(elementName)
            path.append(name)
            if !Self.inline.contains(name) { text = "" }
            switch name {
            case "body":
                let kind = attribute(attributes, "name") ?? ""
                skippedBody = kind == "notes" || kind == "comments"
            case "section" where !skippedBody: sectionDepth += 1
            case "title" where path.contains("body") && !skippedBody:
                inTitle = true
                titleParts = []
            case "image":
                guard let id = id(attributes) else { return }
                if path.contains("coverpage") { coverID = coverID ?? id }
                else if path.contains("body"), !skippedBody { items.append(.image(id)) }
            case "binary":
                binaryID = attribute(attributes, "id")
                binaryText = ""
            case "author" where path.contains("title-info"): authorParts = []
            default: break
            }
        }

        func parser(_ parser: XMLParser, foundCharacters string: String) {
            if binaryID != nil { binaryText += string } else { text += string }
        }

        func parser(_ parser: XMLParser, didEndElement elementName: String, namespaceURI: String?, qualifiedName qName: String?) {
            let name = localName(elementName)
            let value = TextUtils.singleLine(text)
            let inBody = path.contains("body") && !skippedBody
            let inTitleInfo = path.contains("title-info")
            switch name {
            case "book-title" where inTitleInfo: title = value
            case "lang" where inTitleInfo: language = value
            case "first-name", "middle-name", "last-name", "nickname":
                if inTitleInfo, path.contains("author"), !value.isEmpty { authorParts.append(value) }
            case "author" where inTitleInfo:
                if !authorParts.isEmpty { authors.append(authorParts.joined(separator: " ")) }
            case "p", "v", "text-author", "subtitle":
                guard inBody, !value.isEmpty else { break }
                if inTitle {
                    titleParts.append(value)
                } else if name == "subtitle" {
                    items.append(.block(.heading(level: min(sectionDepth + 1, 6), text: value)))
                } else {
                    items.append(.block(.paragraph(value)))
                }
            case "title" where inTitle:
                inTitle = false
                let heading = titleParts.joined(separator: " ")
                if !heading.isEmpty { items.append(.block(.heading(level: min(max(sectionDepth, 1), 6), text: heading))) }
            case "section" where inBody: sectionDepth = max(0, sectionDepth - 1)
            case "body": skippedBody = false
            case "binary":
                if let id = binaryID, let data = Data(base64Encoded: binaryText, options: .ignoreUnknownCharacters) { binaries[id] = data }
                binaryID = nil
            default: break
            }
            if !Self.inline.contains(name) { text = "" }
            if !path.isEmpty { path.removeLast() }
        }
    }
}

// MARK: RTFD

/// RTF with pictures, saved as a folder (TextEdit, Notes exports): its text by paragraph
/// and its pictures.
enum RTFDConverter {
    static func convert(_ url: URL, fallbackTitle: String) throws -> ConvertedBook {
        var attributes: NSDictionary?
        let options: [NSAttributedString.DocumentReadingOptionKey: Any] = [.documentType: NSAttributedString.DocumentType.rtfd]
        let attributed: NSAttributedString
        do {
            attributed = try NSAttributedString(url: url, options: options, documentAttributes: &attributes)
        } catch {
            throw BookImportError.unreadable("It is not a valid RTFD document.")
        }
        var book = ConvertedBook(
            title: (attributes?["NSTitleDocumentAttribute"] as? String).map(TextUtils.singleLine) ?? fallbackTitle,
            author: (attributes?["NSAuthorDocumentAttribute"] as? String).map(TextUtils.singleLine) ?? ""
        )
        var blocks: [ConvertedBook.Block] = []
        let string = attributed.string as NSString
        string.enumerateSubstrings(in: NSRange(location: 0, length: string.length), options: .byParagraphs) { paragraph, range, _, _ in
            let text = TextUtils.singleLine((paragraph ?? "").replacingOccurrences(of: "\u{FFFC}", with: ""))
            if !text.isEmpty {
                blocks.append(TextBookParser.isChapterHeading(text) ? .heading(level: 1, text: text) : .paragraph(text))
            }
            attributed.enumerateAttribute(.attachment, in: range) { value, _, _ in
                guard let attachment = value as? NSTextAttachment else { return }
                let data = attachment.fileWrapper?.regularFileContents ?? attachment.contents
                    ?? attachment.image.flatMap { $0.pngData() }
                if let data, let index = book.addImage(data) { blocks.append(.image(index, alt: "")) }
            }
        }
        book.chapters = ConvertedBook.chapters(from: blocks)
        guard book.hasText else { throw BookImportError.noText }
        return book
    }
}
