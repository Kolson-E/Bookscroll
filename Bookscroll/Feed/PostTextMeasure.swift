import UIKit

/// Counts the lines of a post's text at a width, with TextKit, and remembers the answer. A post
/// row asks it whether its text is longer than the collapsed post ("Show more"), instead of
/// laying out a hidden second copy of the text each time the row appears. The feed fills the
/// cache ahead, off the main thread, for posts that are about to come on screen (`prepare`).
enum PostTextMeasure {
    /// The width of post text last seen in the feed, for `prepare`.
    @MainActor static var lastWidth: CGFloat = 0

    private static let cache: NSCache<NSString, NSNumber> = {
        let cache = NSCache<NSString, NSNumber>()
        cache.countLimit = 4000
        return cache
    }()

    private static func key(_ text: String, font: UIFont, width: CGFloat) -> NSString {
        "\(text.utf16.count)|\(text.hashValue)|\(font.fontName)|\(font.pointSize)|\(Int((width * 2).rounded()))" as NSString
    }

    /// Lines of `text` in `font` at `width` points. Safe on any thread.
    static func lineCount(_ text: String, font: UIFont, width: CGFloat) -> Int {
        guard width > 0, !text.isEmpty else { return text.isEmpty ? 0 : 1 }
        let key = key(text, font: font, width: width)
        if let cached = cache.object(forKey: key) { return cached.intValue }
        let storage = NSTextStorage(string: text, attributes: [.font: font])
        let layout = NSLayoutManager()
        let container = NSTextContainer(size: CGSize(width: width, height: .greatestFiniteMagnitude))
        container.lineFragmentPadding = 0
        layout.addTextContainer(container)
        storage.addLayoutManager(layout)
        var lines = 0
        var glyph = 0
        let glyphs = layout.numberOfGlyphs
        while glyph < glyphs {
            var range = NSRange()
            layout.lineFragmentRect(forGlyphAt: glyph, effectiveRange: &range)
            glyph = max(NSMaxRange(range), glyph + 1)
            lines += 1
        }
        cache.setObject(NSNumber(value: lines), forKey: key)
        return lines
    }

    /// Counts the lines of upcoming posts in the background, so their rows find the answer.
    static func prepare(_ texts: [String], font: UIFont, width: CGFloat) {
        guard width > 0, !texts.isEmpty else { return }
        Task.detached(priority: .utility) {
            for text in texts { _ = lineCount(text, font: font, width: width) }
        }
    }
}
