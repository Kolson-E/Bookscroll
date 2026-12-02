import Foundation

enum TextUtils {
    /// Counts runs of non-whitespace characters. Japanese and Chinese have no spaces between
    /// words: two of their characters (kanji, kana) count as one word, about the length of a
    /// word. Used for every word count in the app and tests.
    static func wordCount<S: StringProtocol>(_ text: S) -> Int {
        var count = 0
        var ideographs = 0
        var inWord = false
        for scalar in text.unicodeScalars {
            if scalar.properties.isWhitespace {
                inWord = false
            } else if isCJK(scalar) {
                ideographs += 1
                inWord = false
            } else if !inWord {
                inWord = true
                count += 1
            }
        }
        return count + (ideographs + 1) / 2
    }

    /// Kanji, hiragana, katakana (also half-width) and the CJK marks that belong to words
    /// (々, 〆, ー): characters written without spaces between words.
    static func isCJK(_ scalar: Unicode.Scalar) -> Bool {
        switch scalar.value {
        case 0x3005...0x3007, 0x3021...0x3029, 0x3040...0x30FF, 0x31F0...0x31FF,
             0x3400...0x4DBF, 0x4E00...0x9FFF, 0xF900...0xFAFF, 0xFF66...0xFF9F,
             0x20000...0x2FFFF:
            return true
        default:
            return false
        }
    }

    /// Japanese and Chinese punctuation (。、「」！？ and full-width forms): no space is put
    /// next to it when lines are joined.
    static func isCJKPunctuation(_ scalar: Unicode.Scalar) -> Bool {
        switch scalar.value {
        case 0x3000...0x3004, 0x3008...0x3020, 0x30FB, 0xFF01...0xFF65:
            return true
        default:
            return false
        }
    }

    /// True for a character that is written without spaces around it.
    static func isSpaceless(_ character: Character) -> Bool {
        character.unicodeScalars.first.map { isCJK($0) || isCJKPunctuation($0) } ?? false
    }

    /// Joins the lines of a hard-wrapped paragraph: with a space, but with none between
    /// Japanese or Chinese characters, which have no spaces between words.
    static func joinWrappedLines<S: StringProtocol>(_ lines: [S]) -> String {
        var output = ""
        for raw in lines {
            let line = raw.trimmingCharacters(in: .whitespaces)
            guard !line.isEmpty else { continue }
            if let last = output.last, let first = line.first {
                if !(isSpaceless(last) && isSpaceless(first)) { output += " " }
            }
            output += line
        }
        return output
    }

    /// True when the text holds at least one letter or digit. Scene breaks such as `* * *` fail.
    static func hasLetterOrDigit<S: StringProtocol>(_ text: S) -> Bool {
        text.unicodeScalars.contains { $0.properties.isAlphabetic || $0.properties.numericType != nil }
    }

    /// Collapses all whitespace, including line breaks, to single spaces and trims the ends.
    static func singleLine(_ text: String) -> String {
        var output = String.UnicodeScalarView()
        var pendingSpace = false
        for scalar in text.unicodeScalars {
            if scalar.properties.isWhitespace {
                pendingSpace = true
            } else {
                if pendingSpace && !output.isEmpty { output.append(" ") }
                pendingSpace = false
                output.append(scalar)
            }
        }
        return String(output)
    }

    /// Substring by UTF-16 offsets. Offsets are clamped to the text.
    static func substring(_ text: NSString, from start: Int, to end: Int) -> String {
        let lower = max(0, min(start, text.length))
        let upper = max(lower, min(end, text.length))
        return text.substring(with: NSRange(location: lower, length: upper - lower))
    }

    static func median(_ values: [Double]) -> Double {
        guard !values.isEmpty else { return 0 }
        let sorted = values.sorted()
        let mid = sorted.count / 2
        if sorted.count % 2 == 0 {
            return (sorted[mid - 1] + sorted[mid]) / 2
        }
        return sorted[mid]
    }

    /// Percentage (0...100, rounded down) of `offset` in `total`.
    static func percent(_ offset: Int, of total: Int) -> Int {
        guard total > 0 else { return 0 }
        return min(100, max(0, Int((Double(offset) / Double(total) * 100).rounded(.down))))
    }
}
