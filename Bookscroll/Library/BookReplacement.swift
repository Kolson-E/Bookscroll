import Foundation
import SwiftUI

/// Tells a new version of a book from a different book.
enum BookComparison {
    /// Passages of the old text looked for in the new one.
    static let sampleCount = 40
    /// Length of a passage, in UTF-16 units: long enough not to occur in another book by
    /// chance, short enough to survive edits nearby.
    static let sampleLength = 24
    /// A new version has at least this share of the passages. A corrected file has nearly all
    /// of them; another book has almost none.
    static let threshold = 0.3

    /// The share of passages, taken evenly from `old`, that are somewhere in `new`.
    static func sharedText(old: String, new: String) -> Double {
        let old = old as NSString, new = new as NSString
        guard old.length > 0, new.length > 0 else { return 0 }
        let length = min(sampleLength, old.length)
        let count = min(sampleCount, max(1, old.length / length))
        var found = 0
        for sample in 0 ..< count {
            let start = count == 1 ? 0 : (old.length - length) * sample / (count - 1)
            let range = old.rangeOfComposedCharacterSequences(for: NSRange(location: start, length: length))
            if new.range(of: old.substring(with: range), options: [.literal]).location != NSNotFound { found += 1 }
        }
        return Double(found) / Double(count)
    }

    static func looksLikeTheSameBook(old: String, new: String) -> Bool {
        sharedText(old: old, new: new) >= threshold
    }
}

/// A file chosen with Replace File has a different text: the reader says whether it replaces
/// the book. Until then the old book stays as it is and the new one is hidden.
struct ReplacementPrompt: Identifiable, Equatable {
    let id = UUID()
    let oldID: UUID
    let newID: UUID
    let bookTitle: String
    let fileName: String

    var title: String {
        String(localized: "Replace \u{201C}\(bookTitle)\u{201D}?")
    }

    var message: String {
        String(localized: "The text of \u{201C}\(fileName)\u{201D} is different from this book. If you replace it, the old text is deleted, and your place, bookmarks and highlights can move to other words.")
    }
}

/// Shows the first waiting replacement prompt as an alert.
struct ReplacementPromptModifier: ViewModifier {
    @Environment(AppModel.self) private var app

    func body(content: Content) -> some View {
        // One alert at a time: the others on this screen go first.
        let prompt = app.conversionPrompts.isEmpty && app.errorMessage == nil ? app.replacementPrompts.first : nil
        content.alert(
            prompt?.title ?? "",
            isPresented: Binding(get: { prompt != nil }, set: { _ in }),
            presenting: prompt
        ) { prompt in
            Button(String(localized: "Replace"), role: .destructive) { app.answerReplacement(prompt, replace: true) }
                .accessibilityIdentifier("replacement.replace")
            Button(String(localized: "Keep Old Book"), role: .cancel) { app.answerReplacement(prompt, replace: false) }
                .accessibilityIdentifier("replacement.keep")
        } message: { prompt in
            Text(prompt.message)
        }
    }
}

extension View {
    /// Asks before a file with a different text replaces a book.
    func replacementPrompts() -> some View {
        modifier(ReplacementPromptModifier())
    }
}
