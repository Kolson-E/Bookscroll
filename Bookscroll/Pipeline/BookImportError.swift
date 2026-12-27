import Foundation

enum BookImportError: LocalizedError, Equatable {
    static let replacedBookGone = BookImportError.unreadable("The book it replaces is no longer in the library.")

    case unsupportedFormat
    case unreadable(String)
    case drmProtected
    case passwordProtected
    case scannedPDF
    case noText
    /// The same book is already in the library: its title, and its id when known.
    case duplicate(String, existingID: UUID? = nil)
    /// The file that holds the text of a book in the library is gone or damaged.
    case textMissing(String)

    var errorDescription: String? {
        switch self {
        case .unsupportedFormat:
            return "Bookscroll imports EPUB, PDF, plain text, Markdown, HTML and RTF files, and converts Kindle (MOBI, AZW3), Word (DOCX), OpenDocument (ODT), FictionBook (FB2) and RTFD files to EPUB. This file is none of these."
        case let .unreadable(detail):
            return "The file could not be read. \(detail)"
        case .drmProtected:
            return "This book is DRM-protected. Bookscroll can only import DRM-free books."
        case .passwordProtected:
            return "This PDF is password-protected or encrypted. Bookscroll can only import unlocked files."
        case .scannedPDF:
            return "This PDF has no text layer. It looks like a scan, so there is no text to show."
        case .noText:
            return "No readable text was found in this book."
        case let .duplicate(title, _):
            return "\u{201C}\(title)\u{201D} is already in your library."
        case let .textMissing(title):
            return "The text of \u{201C}\(title)\u{201D} is missing. Import the same file again to get it back."
        }
    }
}
