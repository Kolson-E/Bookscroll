import Foundation

enum BookImportError: LocalizedError, Equatable {
    case unsupportedFormat
    case unreadable(String)
    case drmProtected
    case passwordProtected
    case scannedPDF
    case noText
    /// The same book is already in the library: its title, and its id when known.
    case duplicate(String, existingID: UUID? = nil)
    /// Replace File: the new version is in the library, but the reader's place and marks are not on it.
    case stateNotMoved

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
        case .stateNotMoved:
            return "The new version was imported, but your place and marks could not be moved to it. Both versions are in your library."
        }
    }
}
