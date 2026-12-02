import Foundation
import NaturalLanguage

/// A book read from another format, ready to be written as an EPUB.
struct ConvertedBook {
    enum Block: Equatable {
        /// 1...6.
        case heading(level: Int, text: String)
        /// Text; "\n" is a line break inside the paragraph.
        case paragraph(String)
        /// An index into `images`.
        case image(Int, alt: String)
    }

    struct Chapter: Equatable {
        var title: String
        var blocks: [Block]
    }

    struct Image: Equatable {
        var data: Data
        var fileExtension: String
        var mediaType: String

        /// The image `data` holds (JPEG, PNG, GIF, WebP or SVG), known by its first bytes.
        init?(data: Data) {
            if data.starts(with: [0xFF, 0xD8, 0xFF]) {
                (fileExtension, mediaType) = ("jpg", "image/jpeg")
            } else if data.starts(with: [0x89, 0x50, 0x4E, 0x47]) {
                (fileExtension, mediaType) = ("png", "image/png")
            } else if data.starts(with: Array("GIF8".utf8)) {
                (fileExtension, mediaType) = ("gif", "image/gif")
            } else if data.count > 12, data.starts(with: Array("RIFF".utf8)), data[8..<12] == Data("WEBP".utf8) {
                (fileExtension, mediaType) = ("webp", "image/webp")
            } else if let head = String(data: data.prefix(512), encoding: .utf8), head.contains("<svg") {
                (fileExtension, mediaType) = ("svg", "image/svg+xml")
            } else {
                return nil
            }
            self.data = data
        }
    }

    var title: String
    var author: String
    /// A BCP 47 code ("en", "es", "ja"); empty: found from the text when written.
    var language = ""
    var chapters: [Chapter] = []
    var images: [Image] = []
    /// An index into `images`.
    var cover: Int?

    /// Adds an image once and returns its index; nil for data that is not an image.
    mutating func addImage(_ data: Data) -> Int? {
        guard let image = Image(data: data) else { return nil }
        if let index = images.firstIndex(where: { $0.data == data }) { return index }
        images.append(image)
        return images.count - 1
    }

    var hasText: Bool {
        chapters.contains { chapter in
            chapter.blocks.contains { block in
                switch block {
                case let .paragraph(text), let .heading(_, text): return TextUtils.hasLetterOrDigit(text)
                case .image: return false
                }
            }
        }
    }

    /// Cuts blocks into chapters at the highest heading level used (h1 if there are any,
    /// else h2, and so on, down to h3). Each chapter is titled by its heading. Text before the
    /// first heading is a chapter of its own.
    static func chapters(from blocks: [Block]) -> [Chapter] {
        let levels = blocks.compactMap { block -> Int? in
            if case let .heading(level, text) = block, TextUtils.hasLetterOrDigit(text) { return level }
            return nil
        }
        guard let top = levels.min(), top <= 3 else {
            return blocks.isEmpty ? [] : [Chapter(title: "", blocks: blocks)]
        }
        var chapters: [Chapter] = []
        var current = Chapter(title: "", blocks: [])
        for block in blocks {
            if case let .heading(level, text) = block, level == top, TextUtils.hasLetterOrDigit(text) {
                if !current.blocks.isEmpty { chapters.append(current) }
                current = Chapter(title: text, blocks: [block])
            } else {
                current.blocks.append(block)
            }
        }
        if !current.blocks.isEmpty { chapters.append(current) }
        return chapters
    }

    /// Chapters from parsed paragraphs: a new chapter where the paragraphs' chapter changes.
    static func chapters(fromParagraphs paragraphs: [ParsedParagraph], images: [Int: Int] = [:]) -> [Chapter] {
        var chapters: [Chapter] = []
        for paragraph in paragraphs {
            if chapters.isEmpty || chapters[chapters.count - 1].title != paragraph.chapter {
                let heading: [Block] = paragraph.chapter.isEmpty ? [] : [.heading(level: 1, text: paragraph.chapter)]
                chapters.append(Chapter(title: paragraph.chapter, blocks: heading))
            }
            chapters[chapters.count - 1].blocks.append(.paragraph(paragraph.text))
            for image in paragraph.images {
                if let index = images[image] { chapters[chapters.count - 1].blocks.append(.image(index, alt: "")) }
            }
        }
        return chapters
    }

    /// Blocks from (X)HTML. `image` gives the index of an image source in `images`.
    static func blocks(fromHTML html: String, image: (String) -> Int?) -> [Block] {
        HTMLTextExtractor.blocks(from: html, images: true).compactMap { block in
            if let picture = block.image {
                return image(picture.source).map { .image($0, alt: picture.alt) }
            }
            if let level = block.headingLevel { return .heading(level: level, text: block.text) }
            return .paragraph(block.text)
        }
    }
}

/// Writes a `ConvertedBook` as an EPUB 3 file (with an EPUB 2 table of contents too, for
/// older readers): one XHTML page per chapter, the images, and a table of contents.
enum EPUBWriter {
    static func write(_ book: ConvertedBook, to url: URL) throws {
        guard book.hasText else { throw BookImportError.noText }
        let folder = FileManager.default.temporaryDirectory
            .appendingPathComponent("EPUBWriter-" + UUID().uuidString, isDirectory: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let manager = FileManager.default
        try manager.createDirectory(at: folder.appendingPathComponent("META-INF"), withIntermediateDirectories: true)
        try manager.createDirectory(at: folder.appendingPathComponent("OEBPS/text"), withIntermediateDirectories: true)

        func save(_ text: String, _ path: String) throws {
            try Data(text.utf8).write(to: folder.appendingPathComponent(path))
        }
        try save("application/epub+zip", "mimetype")
        try save("""
        <?xml version="1.0" encoding="UTF-8"?>
        <container version="1.0" xmlns="urn:oasis:names:tc:opendocument:xmlns:container">
          <rootfiles>
            <rootfile full-path="OEBPS/content.opf" media-type="application/oebps-package+xml"/>
          </rootfiles>
        </container>
        """, "META-INF/container.xml")

        let language = book.language.isEmpty ? detectLanguage(book) : book.language
        let title = book.title.isEmpty ? "Untitled" : book.title
        let chapters = book.chapters.filter { !$0.blocks.isEmpty }
        var manifest: [String] = []
        var spine: [String] = []
        var navItems: [String] = []
        var ncxPoints: [String] = []

        if !book.images.isEmpty {
            try manager.createDirectory(at: folder.appendingPathComponent("OEBPS/images"), withIntermediateDirectories: true)
        }
        for (index, image) in book.images.enumerated() {
            let name = "images/image\(index + 1).\(image.fileExtension)"
            try image.data.write(to: folder.appendingPathComponent("OEBPS/" + name))
            let properties = index == book.cover ? " properties=\"cover-image\"" : ""
            let id = index == book.cover ? "cover-image" : "image\(index + 1)"
            manifest.append("<item id=\"\(id)\" href=\"\(name)\" media-type=\"\(image.mediaType)\"\(properties)/>")
        }
        try save("p { margin: 0; text-indent: 1.2em; } h1, h2, h3, h4, h5, h6 { text-align: center; } figure { margin: 1em 0; text-align: center; } img { max-width: 100%; }", "OEBPS/style.css")
        manifest.append("<item id=\"style\" href=\"style.css\" media-type=\"text/css\"/>")

        for (index, chapter) in chapters.enumerated() {
            let number = index + 1
            let name = String(format: "text/chapter%03d.xhtml", number)
            let label = chapter.title.isEmpty ? (chapters.count == 1 ? title : "\(number)") : chapter.title
            try save(page(chapter, title: label, language: language, book: book), "OEBPS/" + name)
            manifest.append("<item id=\"chapter\(number)\" href=\"\(name)\" media-type=\"application/xhtml+xml\"/>")
            spine.append("<itemref idref=\"chapter\(number)\"/>")
            navItems.append("<li><a href=\"\(name)\">\(escape(label))</a></li>")
            ncxPoints.append("<navPoint id=\"point\(number)\" playOrder=\"\(number)\"><navLabel><text>\(escape(label))</text></navLabel><content src=\"\(name)\"/></navPoint>")
        }

        try save("""
        <?xml version="1.0" encoding="UTF-8"?>
        <!DOCTYPE html>
        <html xmlns="http://www.w3.org/1999/xhtml" xmlns:epub="http://www.idpf.org/2007/ops" lang="\(language)" xml:lang="\(language)">
        <head><meta charset="UTF-8"/><title>\(escape(title))</title></head>
        <body><nav epub:type="toc" id="toc"><h1>\(escape(title))</h1><ol>\(navItems.joined())</ol></nav></body>
        </html>
        """, "OEBPS/nav.xhtml")
        manifest.append("<item id=\"nav\" href=\"nav.xhtml\" media-type=\"application/xhtml+xml\" properties=\"nav\"/>")

        let identifier = "urn:uuid:" + UUID().uuidString.lowercased()
        try save("""
        <?xml version="1.0" encoding="UTF-8"?>
        <ncx xmlns="http://www.daisy.org/z3986/2005/ncx/" version="2005-1">
        <head><meta name="dtb:uid" content="\(identifier)"/></head>
        <docTitle><text>\(escape(title))</text></docTitle>
        <navMap>\(ncxPoints.joined())</navMap>
        </ncx>
        """, "OEBPS/toc.ncx")
        manifest.append("<item id=\"ncx\" href=\"toc.ncx\" media-type=\"application/x-dtbncx+xml\"/>")

        let modified = ISO8601DateFormatter().string(from: Date()).replacingOccurrences(of: #"\.\d+"#, with: "", options: .regularExpression)
        let coverMeta = book.cover.map { _ in "<meta name=\"cover\" content=\"cover-image\"/>" } ?? ""
        let author = book.author.isEmpty ? "" : "<dc:creator>\(escape(book.author))</dc:creator>"
        try save("""
        <?xml version="1.0" encoding="UTF-8"?>
        <package xmlns="http://www.idpf.org/2007/opf" version="3.0" unique-identifier="book-id" xml:lang="\(language)">
          <metadata xmlns:dc="http://purl.org/dc/elements/1.1/">
            <dc:identifier id="book-id">\(identifier)</dc:identifier>
            <dc:title>\(escape(title))</dc:title>
            \(author)
            <dc:language>\(language)</dc:language>
            <meta property="dcterms:modified">\(modified)</meta>
            \(coverMeta)
          </metadata>
          <manifest>
            \(manifest.joined(separator: "\n    "))
          </manifest>
          <spine toc="ncx">
            \(spine.joined(separator: "\n    "))
          </spine>
        </package>
        """, "OEBPS/content.opf")

        try? manager.removeItem(at: url)
        try FileStaging.zipEPUBFolder(folder, to: url)
    }

    private static func page(_ chapter: ConvertedBook.Chapter, title: String, language: String, book: ConvertedBook) -> String {
        var body = ""
        var blocks = chapter.blocks
        if chapter.title.isEmpty {
            // A chapter without a heading still has a title in the table of contents only.
        } else if case .heading = blocks.first {
        } else {
            blocks.insert(.heading(level: 1, text: chapter.title), at: 0)
        }
        for block in blocks {
            switch block {
            case let .heading(level, text):
                let tag = "h\(min(max(level, 1), 6))"
                body += "<\(tag)>\(escapeLines(text))</\(tag)>\n"
            case let .paragraph(text):
                guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { continue }
                body += "<p>\(escapeLines(text))</p>\n"
            case let .image(index, alt):
                guard index < book.images.count else { continue }
                body += "<figure><img src=\"../images/image\(index + 1).\(book.images[index].fileExtension)\" alt=\"\(escape(alt))\"/></figure>\n"
            }
        }
        return """
        <?xml version="1.0" encoding="UTF-8"?>
        <!DOCTYPE html>
        <html xmlns="http://www.w3.org/1999/xhtml" xmlns:epub="http://www.idpf.org/2007/ops" lang="\(language)" xml:lang="\(language)">
        <head><meta charset="UTF-8"/><title>\(escape(title))</title><link rel="stylesheet" type="text/css" href="../style.css"/></head>
        <body>
        \(body)</body>
        </html>
        """
    }

    /// XML text: & < > " escaped, and characters XML does not allow removed.
    static func escape(_ text: String) -> String {
        var output = ""
        output.reserveCapacity(text.utf8.count)
        for scalar in text.unicodeScalars {
            switch scalar {
            case "&": output += "&amp;"
            case "<": output += "&lt;"
            case ">": output += "&gt;"
            case "\"": output += "&quot;"
            case "\t", "\n", "\r": output.unicodeScalars.append(scalar)
            default:
                let value = scalar.value
                if value < 0x20 || (0xFFFE...0xFFFF).contains(value) { continue }
                output.unicodeScalars.append(scalar)
            }
        }
        return output
    }

    private static func escapeLines(_ text: String) -> String {
        text.split(separator: "\n", omittingEmptySubsequences: false).map { escape(String($0)) }.joined(separator: "<br/>")
    }

    /// The book's main language, from a sample of its text ("und" when it cannot be told).
    static func detectLanguage(_ book: ConvertedBook) -> String {
        var sample = ""
        outer: for chapter in book.chapters {
            for case let .paragraph(text) in chapter.blocks {
                sample += text + "\n"
                if sample.count > 4000 { break outer }
            }
        }
        return NLLanguageRecognizer.dominantLanguage(for: sample)?.rawValue ?? "und"
    }
}
