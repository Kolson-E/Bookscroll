import Foundation

/// Finds the text encoding of a file and decodes it: UTF-8 and UTF-16 (with or without a byte
/// order mark), an encoding the file declares (`<?xml encoding=…?>`, `<meta charset=…>`), the
/// Japanese encodings Shift_JIS, EUC-JP and ISO-2022-JP, else Windows-1252 (Spanish and other
/// Western European text saved in the old Windows or Latin-1 encodings).
enum TextDecoding {
    /// `isPrefix`: the data is the start of a longer file, so a character cut in two at its
    /// end is not an error. `fallback` decodes text that fits no other encoding; nil means
    /// such data is not text. Nil for data that looks binary.
    static func decode(_ data: Data, isPrefix: Bool = false, fallback: String.Encoding? = .windowsCP1252) -> String? {
        if data.starts(with: [0xEF, 0xBB, 0xBF]) {
            return utf8(data.dropFirst(3), isPrefix: isPrefix) ?? String(decoding: data.dropFirst(3), as: UTF8.self)
        }
        if data.starts(with: [0xFF, 0xFE]) { return utf16(data.dropFirst(2), .utf16LittleEndian, isPrefix: isPrefix) }
        if data.starts(with: [0xFE, 0xFF]) { return utf16(data.dropFirst(2), .utf16BigEndian, isPrefix: isPrefix) }

        let head = data.prefix(4096)
        if head.contains(0) {
            // UTF-16 without a byte order mark has a zero in every other byte of its ASCII
            // characters; other data with zero bytes is not text.
            if let encoding = utf16WithoutMark(head) { return utf16(data, encoding, isPrefix: isPrefix) }
            // Japanese UTF-16 has few zero bytes (only its ASCII has them): it counts when the
            // whole file has an even length and decodes to text without control characters.
            guard isPrefix || data.count % 2 == 0 else { return nil }
            for encoding in [String.Encoding.utf16LittleEndian, .utf16BigEndian] {
                if let text = utf16(data, encoding, isPrefix: isPrefix), looksLikeText(text) { return text }
            }
            return nil
        }
        // ISO-2022-JP is 7-bit, so it is also valid UTF-8: its escape sequences decide first.
        if let text = iso2022JP(data, isPrefix: isPrefix) { return text }
        if let declared = declaredEncoding(head), declared != .utf8,
           let text = String(data: data, encoding: declared) ?? (isPrefix ? trimmed(data, declared) : nil) {
            return text
        }
        if let text = utf8(data, isPrefix: isPrefix) { return text }
        if let text = japanese(data, isPrefix: isPrefix) { return text }
        guard let fallback else { return nil }
        return String(data: data, encoding: fallback) ?? String(data: data, encoding: .isoLatin1)
    }

    // MARK: Encodings

    private static func utf8(_ data: Data, isPrefix: Bool) -> String? {
        if let text = String(data: data, encoding: .utf8) { return text }
        return isPrefix ? trimmed(data, .utf8) : nil
    }

    private static func utf16(_ data: Data, _ encoding: String.Encoding, isPrefix: Bool) -> String? {
        var bytes = data
        if isPrefix, bytes.count % 2 == 1 { bytes = bytes.dropLast() }
        return (String(data: bytes, encoding: encoding) ?? (isPrefix ? trimmed(bytes, encoding, step: 2) : nil))
            .map { $0.replacingOccurrences(of: "\u{FEFF}", with: "") }
    }

    /// Decodes `data` with up to three bytes cut from its end (a character cut in two).
    private static func trimmed(_ data: Data, _ encoding: String.Encoding, step: Int = 1) -> String? {
        var cut = step
        while cut <= 3 * step, cut < data.count {
            if let text = String(data: data.dropLast(cut), encoding: encoding) { return text }
            cut += step
        }
        return nil
    }

    /// No control characters but line breaks and tabs, and some letters.
    private static func looksLikeText(_ text: String) -> Bool {
        var letters = 0
        for scalar in text.unicodeScalars.prefix(4096) {
            if scalar.value < 0x20 && scalar != "\n" && scalar != "\r" && scalar != "\t" { return false }
            if (0xE000...0xF8FF).contains(scalar.value) || scalar.properties.generalCategory == .unassigned { return false }
            if scalar.properties.isAlphabetic { letters += 1 }
        }
        return letters > 0
    }

    static func utf16WithoutMark(_ data: Data) -> String.Encoding? {
        guard data.count >= 4 else { return nil }
        var evenZeros = 0
        var oddZeros = 0
        for (offset, byte) in data.enumerated() where byte == 0 {
            if offset % 2 == 0 { evenZeros += 1 } else { oddZeros += 1 }
        }
        let pairs = data.count / 2
        if oddZeros * 10 >= pairs * 3, evenZeros * 20 <= pairs { return .utf16LittleEndian }
        if evenZeros * 10 >= pairs * 3, oddZeros * 20 <= pairs { return .utf16BigEndian }
        return nil
    }

    /// Japanese text in Shift_JIS, EUC-JP or ISO-2022-JP. Text in other encodings can decode
    /// as Shift_JIS by chance (an accented letter and the letter after it make one kanji), so
    /// a candidate counts only when its non-ASCII characters are Japanese and some are kana:
    /// Japanese prose is about half hiragana.
    static func japanese(_ data: Data, isPrefix: Bool) -> String? {
        if let text = iso2022JP(data, isPrefix: isPrefix) { return text }
        var best: (text: String, score: Int)?
        for encoding in [String.Encoding.shiftJIS, .japaneseEUC] {
            guard let text = String(data: data, encoding: encoding) ?? (isPrefix ? trimmed(data, encoding) : nil) else { continue }
            var nonASCII = 0
            var japanese = 0
            var kana = 0
            for scalar in text.unicodeScalars where scalar.value > 0x7F {
                nonASCII += 1
                if TextUtils.isCJK(scalar) || TextUtils.isCJKPunctuation(scalar) { japanese += 1 }
                if (0x3041...0x30FA).contains(scalar.value) { kana += 1 }
            }
            guard nonASCII > 0, japanese * 10 >= nonASCII * 9, kana * 20 >= japanese, kana > 0 else { continue }
            if japanese > best?.score ?? -1 { best = (text, japanese) }
        }
        return best?.text
    }

    /// ISO-2022-JP: 7-bit text that switches to Japanese with "ESC $ B" or "ESC $ @".
    static func iso2022JP(_ data: Data, isPrefix: Bool) -> String? {
        guard data.range(of: Data([0x1B, 0x24, 0x42])) != nil || data.range(of: Data([0x1B, 0x24, 0x40])) != nil,
              !data.contains(where: { $0 >= 0x80 }) else { return nil }
        return String(data: data, encoding: .iso2022JP) ?? (isPrefix ? trimmed(data, .iso2022JP) : nil)
    }

    // MARK: Declared encodings

    /// The encoding an XML or HTML file names at its start: `<?xml … encoding="Shift_JIS"?>`,
    /// `<meta charset="EUC-JP">` or `<meta http-equiv="Content-Type" content="text/html; charset=…">`.
    static func declaredEncoding(_ data: Data) -> String.Encoding? {
        let head = String(decoding: data.prefix(1024).map { $0 < 0x80 ? $0 : 0x20 }, as: UTF8.self)
        let trimmedHead = head.drop { $0.isWhitespace }
        guard trimmedHead.hasPrefix("<") else { return nil }
        let patterns = [
            #"<\?xml[^>]*encoding\s*=\s*["']([A-Za-z0-9._:-]+)["']"#,
            #"<meta[^>]*charset\s*=\s*["']?([A-Za-z0-9._:-]+)"#,
        ]
        for pattern in patterns {
            guard let regex = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive]),
                  let match = regex.firstMatch(in: head, range: NSRange(head.startIndex..., in: head)),
                  let range = Range(match.range(at: 1), in: head) else { continue }
            if let encoding = encoding(ianaName: String(head[range])) { return encoding }
        }
        return nil
    }

    /// The encoding for an IANA name such as "Shift_JIS", "EUC-JP", "ISO-8859-1" or "UTF-8".
    static func encoding(ianaName: String) -> String.Encoding? {
        // Foundation's own constants first: Core Foundation maps "Shift_JIS" to an encoding
        // that is not `.shiftJIS`.
        switch ianaName.lowercased().replacingOccurrences(of: "-", with: "_") {
        case "utf_8", "utf8": return .utf8
        case "shift_jis", "sjis", "x_sjis", "ms_kanji", "csshiftjis": return .shiftJIS
        case "windows_31j", "cp932", "ms932": return .shiftJIS
        case "euc_jp", "eucjp", "x_euc_jp", "cseucpkdfmtjapanese": return .japaneseEUC
        case "iso_2022_jp", "csiso2022jp": return .iso2022JP
        case "iso_8859_1", "latin1", "l1", "iso8859_1": return .isoLatin1
        case "windows_1252", "cp1252": return .windowsCP1252
        case "utf_16", "utf16": return .utf16
        case "utf_16le": return .utf16LittleEndian
        case "utf_16be": return .utf16BigEndian
        case "us_ascii", "ascii": return .ascii
        default: break
        }
        let cfEncoding = CFStringConvertIANACharSetNameToEncoding(ianaName as CFString)
        guard cfEncoding != kCFStringEncodingInvalidId else { return nil }
        return String.Encoding(rawValue: CFStringConvertEncodingToNSStringEncoding(cfEncoding))
    }
}
