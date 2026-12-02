import Foundation

/// The line shown under a search result, made from the paragraph's own text (a contentless
/// index holds no text). It matches words the way the index does: by letters and digits
/// (each Japanese or Chinese character on its own),
/// ignoring case and accents, the last word of the query as the start of a word. The line is
/// up to `maximumWords` words around the best cluster of matches, with "…" where text is left
/// out, and every matched word wrapped in `SearchIndex.markStart` / `markEnd`.
enum SearchSnippet {
    static let maximumWords = 16

    static func make(text: String, query: String) -> String {
        let terms = queryTerms(query)
        let words = wordRanges(in: text)
        guard !words.isEmpty else { return text }
        let matched = words.map { range in
            let word = fold(String(text[range]))
            return terms.enumerated().contains { n, term in
                n == terms.count - 1 ? word.hasPrefix(term) : word == term
            }
        }
        // The window of `maximumWords` words with the most matches, the earliest on ties, then
        // moved on so that its first match has at most three words before it (the earliest
        // window often ends at the match).
        let size = min(maximumWords, words.count)
        var best = 0
        var bestCount = -1
        var count = matched[0..<size].filter { $0 }.count
        for start in 0...(words.count - size) {
            if start > 0 {
                if matched[start - 1] { count -= 1 }
                if matched[start + size - 1] { count += 1 }
            }
            if count > bestCount {
                bestCount = count
                best = start
            }
        }
        if let firstMatch = (best..<(best + size)).first(where: { matched[$0] }) {
            best = min(max(best, firstMatch - 3), words.count - size)
        }
        let end = min(words.count, best + size)

        var result = best > 0 ? "\u{2026}" : ""
        var cursor = best > 0 ? words[best].lowerBound : text.startIndex
        for n in best..<end {
            let range = words[n]
            result += text[cursor..<range.lowerBound]
            if matched[n] {
                result.append(SearchIndex.markStart)
                result += text[range]
                result.append(SearchIndex.markEnd)
            } else {
                result += text[range]
            }
            cursor = range.upperBound
        }
        if end == words.count {
            result += text[cursor...]
        } else {
            result += "\u{2026}"
        }
        return result
    }

    /// The query's words, folded, in order (as `SearchIndex.matchExpression` reads them).
    static func queryTerms(_ query: String) -> [String] {
        SearchText.indexable(query).components(separatedBy: CharacterSet.alphanumerics.inverted)
            .filter { !$0.isEmpty }
            .map(fold)
    }

    /// Ranges of the runs of letters and digits.
    static func wordRanges(in text: String) -> [Range<String.Index>] {
        var ranges: [Range<String.Index>] = []
        var start: String.Index?
        var index = text.startIndex
        while index < text.endIndex {
            let character = text[index]
            let isWordCharacter = character.unicodeScalars.allSatisfy { CharacterSet.alphanumerics.contains($0) }
            if character.unicodeScalars.first.map(TextUtils.isCJK) == true {
                // A Japanese or Chinese character is a word of its own, as in the index.
                if let first = start {
                    ranges.append(first..<index)
                    start = nil
                }
                ranges.append(index..<text.index(after: index))
            } else if isWordCharacter {
                if start == nil { start = index }
            } else if let first = start {
                ranges.append(first..<index)
                start = nil
            }
            index = text.index(after: index)
        }
        if let first = start { ranges.append(first..<text.endIndex) }
        return ranges
    }

    private static func fold(_ word: String) -> String {
        word.folding(options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive], locale: nil)
    }
}
