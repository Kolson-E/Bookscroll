import Foundation
import UniformTypeIdentifiers

/// Converts e-books and documents to EPUB.
///
/// Formats Bookscroll reads only after conversion: Kindle books without DRM (MOBI, AZW,
/// AZW3, PRC), PalmDOC (PDB), Word (DOCX), OpenDocument (ODT), FictionBook (FB2, FBZ) and
/// RTFD. Formats it also reads directly can be converted too, to use them in other apps:
/// text, Markdown, HTML, RTF and PDF.
enum EPUBConverter {
    enum Kind: String, CaseIterable, Sendable {
        case kindle, word, openDocument, fictionBook, rtfd
        case text, markdown, html, rtf, pdf

        var label: String {
            switch self {
            case .kindle: return String(localized: "Kindle (MOBI, AZW3)")
            case .word: return String(localized: "Word (DOCX)")
            case .openDocument: return String(localized: "OpenDocument (ODT)")
            case .fictionBook: return String(localized: "FictionBook (FB2)")
            case .rtfd: return String(localized: "RTFD")
            case .text: return String(localized: "Text")
            case .markdown: return String(localized: "Markdown")
            case .html: return String(localized: "HTML")
            case .rtf: return String(localized: "RTF")
            case .pdf: return String(localized: "PDF")
            }
        }

        /// Bookscroll reads this format only after conversion.
        var needsConversion: Bool {
            switch self {
            case .kindle, .word, .openDocument, .fictionBook, .rtfd: return true
            case .text, .markdown, .html, .rtf, .pdf: return false
            }
        }
    }

    /// File extensions of formats that need conversion. ".fb2.zip" is known by its full name.
    static let conversionExtensions: Set<String> = [
        "mobi", "azw", "azw3", "kf8", "prc", "pdb", "docx", "docm", "dotx", "dotm", "odt", "ott", "fb2", "fbz", "rtfd",
    ]

    /// The kind of file by its name (and, for ".pdb", its first bytes).
    static func kind(of url: URL) -> Kind? {
        let name = url.lastPathComponent.lowercased()
        if name.hasSuffix(".fb2.zip") { return .fictionBook }
        switch url.pathExtension.lowercased() {
        case "mobi", "azw", "azw3", "kf8", "prc": return .kindle
        case "pdb":
            guard let handle = try? FileHandle(forReadingFrom: url) else { return nil }
            defer { try? handle.close() }
            return MOBIConverter.isPalmDatabase((try? handle.read(upToCount: 78)) ?? Data()) ? .kindle : nil
        case "docx", "docm", "dotx", "dotm": return .word
        case "odt", "ott": return .openDocument
        case "fb2", "fbz": return .fictionBook
        case "rtfd": return .rtfd
        default:
            switch BookFormat.fromExtension(url.pathExtension) {
            case .text: return .text
            case .markdown: return .markdown
            case .html: return .html
            case .rtf: return .rtf
            case .pdf: return .pdf
            case .epub, nil: return nil
            }
        }
    }

    /// True for a file Bookscroll can import only by converting it to EPUB (by its name).
    static func needsConversion(_ url: URL) -> Bool {
        let name = url.lastPathComponent.lowercased()
        return name.hasSuffix(".fb2.zip") || conversionExtensions.contains(url.pathExtension.lowercased())
    }

    /// A short list of the kinds of `urls`: "2 Kindle (MOBI, AZW3), 1 Word (DOCX)".
    static func summary(of urls: [URL]) -> String {
        var counts: [Kind: Int] = [:]
        for url in urls { if let kind = kind(of: url) { counts[kind, default: 0] += 1 } }
        return Kind.allCases.compactMap { kind in counts[kind].map { "\($0) \(kind.label)" } }.joined(separator: ", ")
    }

    // MARK: Picker types

    static let mobiType = UTType(importedAs: "com.amazon.mobi-ebook", conformingTo: .data)
    static let azw3Type = UTType(importedAs: "com.amazon.azw3-ebook", conformingTo: .data)
    static let azwType = UTType(importedAs: "com.amazon.azw-ebook", conformingTo: .data)
    static let pdbType = UTType(importedAs: "com.palm.pdb-ebook", conformingTo: .data)
    static let fb2Type = UTType(importedAs: "org.gribuser.fictionbook", conformingTo: .xml)
    static let fbzType = UTType(importedAs: "org.gribuser.fictionbook-zip", conformingTo: .zip)
    static let docxType = UTType("org.openxmlformats.wordprocessingml.document") ?? UTType(filenameExtension: "docx") ?? .data
    static let odtType = UTType("org.oasis-open.opendocument.text") ?? UTType(filenameExtension: "odt") ?? .data

    /// Types of the formats that need conversion (for the Files picker and drag and drop).
    static let conversionTypes: [UTType] = [mobiType, azw3Type, azwType, pdbType, docxType, odtType, fb2Type, fbzType, .rtfd, .flatRTFD]

    /// Every type the converter takes.
    static let convertibleTypes: [UTType] = conversionTypes + [.pdf, .plainText, BookFormat.markdownType, .html, .rtf]

    // MARK: Converting

    /// The book in `url`, read for writing as an EPUB.
    static func convertedBook(_ url: URL, fallbackTitle: String? = nil) throws -> ConvertedBook {
        let title = fallbackTitle ?? url.deletingPathExtension().lastPathComponent
        guard let kind = kind(of: url) else {
            if url.pathExtension.lowercased() == "epub" {
                throw BookImportError.unreadable("It is an EPUB already.")
            }
            throw BookImportError.unsupportedFormat
        }
        switch kind {
        case .kindle:
            let data: Data
            do { data = try Data(contentsOf: url) } catch { throw BookImportError.unreadable("The file could not be opened.") }
            return try MOBIConverter.convert(data, fallbackTitle: title)
        case .word: return try DOCXConverter.convert(url, fallbackTitle: title)
        case .openDocument: return try ODTConverter.convert(url, fallbackTitle: title)
        case .fictionBook: return try FB2Converter.convert(url, fallbackTitle: title)
        case .rtfd: return try RTFDConverter.convert(url, fallbackTitle: title)
        case .text, .markdown, .html, .rtf, .pdf: return try fromReadable(url)
        }
    }

    /// A format Bookscroll reads: its parsed paragraphs, chapters, pictures and cover.
    private static func fromReadable(_ url: URL) throws -> ConvertedBook {
        let parsed = try BookImporter.parse(url: url) { _ in }
        defer {
            for folder in Set(parsed.images.map { $0.file.deletingLastPathComponent() }) {
                try? FileManager.default.removeItem(at: folder)
            }
        }
        var book = ConvertedBook(title: parsed.title, author: parsed.author == "Unknown author" ? "" : parsed.author)
        var images: [Int: Int] = [:]
        for (index, image) in parsed.images.enumerated() {
            if let data = try? Data(contentsOf: image.file), let added = book.addImage(data) { images[index] = added }
        }
        if let cover = parsed.cover { book.cover = book.addImage(cover) }
        book.chapters = ConvertedBook.chapters(fromParagraphs: parsed.paragraphs, images: images)
        return book
    }

    /// Converts `url` and writes the EPUB into `folder`, named after the file
    /// ("Republic.mobi" gives "Republic.epub"). Returns the EPUB's location.
    @discardableResult
    static func convert(_ url: URL, into folder: URL, fallbackTitle: String? = nil) throws -> URL {
        let book = try convertedBook(url, fallbackTitle: fallbackTitle)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        var name = url.lastPathComponent
        if name.lowercased().hasSuffix(".fb2.zip") { name = String(name.dropLast(4)) }
        let stem = (name as NSString).deletingPathExtension
        var destination = folder.appendingPathComponent(stem + ".epub")
        var number = 2
        while FileManager.default.fileExists(atPath: destination.path) {
            destination = folder.appendingPathComponent("\(stem) \(number).epub")
            number += 1
        }
        try EPUBWriter.write(book, to: destination)
        return destination
    }
}
