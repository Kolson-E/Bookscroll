import Foundation

/// Reads Kindle books without DRM (MOBI, AZW, AZW3/KF8, PRC) and PalmDOC e-books (PDB).
///
/// A Palm database holds records. Record 0 has the PalmDOC header (compression, text length,
/// number of text records, encryption) and, in a Kindle book, the MOBI header (encoding,
/// title, first image record, version, KF8 flow table) and the EXTH metadata (author, cover).
/// The text records hold the book's HTML, compressed with PalmDOC (LZ77) or HUFF/CDIC.
enum MOBIConverter {
    static func isPalmDatabase(_ data: Data) -> Bool {
        guard data.count >= 78 else { return false }
        let type = data.subdata(in: 60..<68)
        return type == Data("BOOKMOBI".utf8) || type == Data("TEXtREAd".utf8)
    }

    static func convert(_ data: Data, fallbackTitle: String) throws -> ConvertedBook {
        guard isPalmDatabase(data) else {
            throw BookImportError.unreadable("It is not a Kindle (MOBI) or PalmDOC book.")
        }
        let records = try recordRanges(data)
        guard let first = records.first, first.count >= 16 else {
            throw BookImportError.unreadable("The Kindle book is damaged (it has no header).")
        }
        let record0 = data.subdata(in: first)
        let compression = record0.uint16(at: 0)
        let textLength = Int(record0.uint32(at: 4))
        let textRecordCount = Int(record0.uint16(at: 8))
        let encryption = record0.uint16(at: 12)
        guard encryption == 0 else {
            throw BookImportError.unreadable("It is protected by DRM (a book bought from the Kindle store). Bookscroll cannot remove DRM, so it cannot convert it.")
        }

        let isMOBI = record0.count >= 24 && record0.subdata(in: 16..<20) == Data("MOBI".utf8)
        let headerLength = isMOBI ? Int(record0.uint32(at: 20)) : 0
        func field(_ offset: Int) -> UInt32? {
            guard isMOBI, offset + 4 <= 16 + headerLength, offset + 4 <= record0.count else { return nil }
            return record0.uint32(at: offset)
        }
        let encoding: String.Encoding = field(28) == 1252 ? .windowsCP1252 : .utf8
        let version = field(36) ?? 0
        let firstImage = field(108).map(Int.init) ?? Int.max
        let extraFlags: UInt16 = isMOBI && headerLength >= 0xE4 && record0.count >= 0xF4 ? record0.uint16(at: 0xF2) : 0
        let exth = isMOBI && (field(128) ?? 0) & 0x40 != 0 ? readEXTH(record0, at: 16 + headerLength) : [:]

        // The text.
        let decompress: (Data) throws -> Data
        switch compression {
        case 1: decompress = { $0 }
        case 2: decompress = { palmDOCDecompress($0) }
        case 17480:
            guard let offset = field(112), let count = field(116) else {
                throw BookImportError.unreadable("The Kindle book is damaged (its HUFF/CDIC tables are missing).")
            }
            // Both numbers come from the file: only records that exist are read.
            let firstTable = min(Int(offset), records.count)
            let tables = records[firstTable..<min(firstTable + Int(count), records.count)].map { data.subdata(in: $0) }
            var reader = try HuffCDICReader(tables)
            decompress = { try reader.unpack($0) }
        default:
            throw BookImportError.unreadable("The Kindle book uses a compression Bookscroll does not know (\(compression)).")
        }
        var text = Data()
        for index in 1...max(1, textRecordCount) where index < records.count {
            var record = data.subdata(in: records[index])
            record = record.prefix(record.count - trailingEntriesSize(record, flags: extraFlags))
            text.append(try decompress(record))
        }
        if textLength > 0, text.count > textLength { text = text.prefix(textLength) }

        // KF8 (AZW3): the HTML is the first "flow"; the others are style sheets and pictures.
        if version >= 8, let fdst = field(192).map(Int.init), fdst < records.count {
            let table = data.subdata(in: records[fdst])
            // "FDST", the offset of the table, the number of flows, then (start, end) pairs.
            let tableOffset = Int(table.uint32(at: 4))
            if table.count >= 12, table.prefix(4) == Data("FDST".utf8), table.uint32(at: 8) > 0, tableOffset + 8 <= table.count {
                let start = Int(table.uint32(at: tableOffset))
                let end = Int(table.uint32(at: tableOffset + 4))
                if start < end, end <= text.count { text = text.subdata(in: start..<end) }
            }
        }

        let html = String(data: text, encoding: encoding) ?? String(decoding: text, as: UTF8.self)
        var title = exth[503].flatMap { String(data: $0, encoding: encoding) } ?? ""
        if title.isEmpty, isMOBI, let offset = field(84), let length = field(88),
           Int(offset) + Int(length) <= record0.count, length > 0 {
            title = String(data: record0.subdata(in: Int(offset)..<(Int(offset) + Int(length))), encoding: encoding) ?? ""
        }
        if title.isEmpty, !isMOBI {
            title = String(data: data.prefix(32).prefix { $0 != 0 }, encoding: .windowsCP1252) ?? ""
        }
        var book = ConvertedBook(
            title: TextUtils.singleLine(title.isEmpty ? fallbackTitle : title),
            author: exth[100].flatMap { String(data: $0, encoding: encoding) }.map(TextUtils.singleLine) ?? ""
        )
        if let language = exth[524].flatMap({ String(data: $0, encoding: encoding) }) { book.language = language }

        // Pictures: "recindex" (MOBI) and "kindle:embed:" (KF8) count from the first image record.
        func imageRecord(_ number: Int) -> Int? {
            guard number >= 0, number < records.count, firstImage < records.count - number else { return nil }
            return firstImage + number
        }
        var imageIndex: [Int: Int] = [:]
        func image(_ source: String) -> Int? {
            var number: Int?
            if source.hasPrefix("recindex:") {
                number = Int(source.dropFirst("recindex:".count)).flatMap { $0 > 0 ? $0 - 1 : nil }
            } else if let range = source.range(of: "kindle:embed:") {
                let code = source[range.upperBound...].prefix { $0.isLetter || $0.isNumber }
                number = Int(code, radix: 32).map { $0 - 1 }
            }
            guard let number, let record = imageRecord(number) else { return nil }
            if let index = imageIndex[record] { return index }
            let index = book.addImage(data.subdata(in: records[record]))
            imageIndex[record] = index
            return index
        }
        if let cover = exth[201], cover.count >= 4, let record = imageRecord(Int(cover.uint32(at: 0))) {
            book.cover = book.addImage(data.subdata(in: records[record]))
        }

        let found = Self.chapters(fromHTML: html, isPlainText: !isMOBI, image: image)
        book.chapters = found
        guard book.hasText else { throw BookImportError.noText }
        return book
    }

    /// Chapters from the book's HTML: at each page break (MOBI), each HTML file (KF8), and
    /// each top-level heading.
    static func chapters(fromHTML html: String, isPlainText: Bool, image: (String) -> Int?) -> [ConvertedBook.Chapter] {
        if isPlainText {
            let parsed = TextBookParser.parsePlain(html, title: nil, author: nil, fallbackTitle: "", format: .text)
            return ConvertedBook.chapters(fromParagraphs: parsed.paragraphs)
        }
        // `<img recindex="00012">` names its picture record; make it a `src` the extractor reads.
        var source = html.replacingOccurrences(of: #"recindex\s*=\s*["']?0*(\d+)["']?"#, with: "src=\"recindex:$1\"", options: [.regularExpression, .caseInsensitive])
        source = source.replacingOccurrences(of: #"<mbp:pagebreak[^>]*>"#, with: "\u{0001}", options: [.regularExpression, .caseInsensitive])
        source = source.replacingOccurrences(of: #"<html"#, with: "\u{0001}<html", options: [.caseInsensitive])
        var chapters: [ConvertedBook.Chapter] = []
        for part in source.split(separator: "\u{0001}") {
            let blocks = ConvertedBook.blocks(fromHTML: String(part), image: image)
            guard blocks.contains(where: { if case .image = $0 { return true }; return false }) || blocks.contains(where: {
                if case let .paragraph(text) = $0 { return TextUtils.hasLetterOrDigit(text) }
                if case let .heading(_, text) = $0 { return TextUtils.hasLetterOrDigit(text) }
                return false
            }) else { continue }
            chapters += ConvertedBook.chapters(from: blocks)
        }
        return chapters
    }

    // MARK: Palm database

    /// The byte range of each record.
    static func recordRanges(_ data: Data) throws -> [Range<Int>] {
        let count = Int(data.uint16(at: 76))
        guard count > 0, data.count >= 78 + count * 8 else {
            throw BookImportError.unreadable("The Kindle book is damaged (its record list is cut short).")
        }
        let offsets = (0..<count).map { Int(data.uint32(at: 78 + $0 * 8)) }
        var ranges: [Range<Int>] = []
        for (index, start) in offsets.enumerated() {
            let end = index + 1 < count ? offsets[index + 1] : data.count
            guard start <= end, end <= data.count else {
                throw BookImportError.unreadable("The Kindle book is damaged (a record lies outside the file).")
            }
            ranges.append(start..<end)
        }
        return ranges
    }

    /// EXTH records by type: 100 author, 201 cover offset, 503 title, 524 language.
    static func readEXTH(_ record0: Data, at offset: Int) -> [Int: Data] {
        guard offset + 12 <= record0.count, record0.subdata(in: offset..<(offset + 4)) == Data("EXTH".utf8) else { return [:] }
        let count = Int(record0.uint32(at: offset + 8))
        var result: [Int: Data] = [:]
        var position = offset + 12
        for _ in 0..<count {
            guard position + 8 <= record0.count else { break }
            let type = Int(record0.uint32(at: position))
            let length = Int(record0.uint32(at: position + 4))
            guard length >= 8, position + length <= record0.count else { break }
            if result[type] == nil { result[type] = record0.subdata(in: (position + 8)..<(position + length)) }
            position += length
        }
        return result
    }

    /// Bytes at the end of a text record that are not text (the "extra data" the header's
    /// flags announce): one size, written backwards, for each flag above the first; then, for
    /// the first flag, the multibyte overlap.
    static func trailingEntriesSize(_ record: Data, flags: UInt16) -> Int {
        let bytes = [UInt8](record)
        var size = 0
        var remaining = flags >> 1
        while remaining != 0 {
            if remaining & 1 != 0 {
                var end = bytes.count - size
                var value = 0
                var shift = 0
                var available = end
                while end > 0 {
                    let byte = bytes[end - 1]
                    value |= Int(byte & 0x7F) << shift
                    shift += 7
                    available -= 1
                    if byte & 0x80 != 0 || shift >= 28 || available == 0 { break }
                    end -= 1
                }
                size += value
            }
            remaining >>= 1
        }
        if flags & 1 != 0, size < bytes.count {
            size += Int(bytes[bytes.count - size - 1] & 0x3) + 1
        }
        return min(size, bytes.count)
    }

    /// PalmDOC compression: literal bytes, runs of literals, a space plus a letter, and
    /// back references of 3 to 10 bytes.
    static func palmDOCDecompress(_ data: Data) -> Data {
        let input = [UInt8](data)
        var output: [UInt8] = []
        output.reserveCapacity(input.count * 2)
        var index = 0
        while index < input.count {
            let byte = input[index]
            index += 1
            switch byte {
            case 1...8:
                let end = min(index + Int(byte), input.count)
                output.append(contentsOf: input[index..<end])
                index = end
            case 0x00, 0x09...0x7F:
                output.append(byte)
            case 0xC0...0xFF:
                output.append(0x20)
                output.append(byte ^ 0x80)
            default:
                guard index < input.count else { break }
                let pair = Int(byte) << 8 | Int(input[index])
                index += 1
                let distance = (pair >> 3) & 0x7FF
                let length = (pair & 0x7) + 3
                guard distance > 0, distance <= output.count else { continue }
                for _ in 0..<length { output.append(output[output.count - distance]) }
            }
        }
        return Data(output)
    }
}

/// HUFF/CDIC decompression (Kindle books made by Amazon's tools).
struct HuffCDICReader {
    private var dict1: [(length: Int, terminal: Bool, maxCode: UInt64)] = []
    private var minCodes: [UInt64] = []
    private var maxCodes: [UInt64] = []
    private var dictionary: [(data: Data, done: Bool)?] = []
    /// A text record holds 4 to 64 KB; phrases of a damaged table can double without end.
    static let maximumRecordSize = 1 << 20

    init(_ tables: [Data]) throws {
        guard let huff = tables.first, huff.count >= 16, huff.prefix(8) == Data([0x48, 0x55, 0x46, 0x46, 0, 0, 0, 0x18]) else {
            throw BookImportError.unreadable("The Kindle book is damaged (its HUFF table is missing).")
        }
        let offset1 = Int(huff.uint32(at: 8))
        let offset2 = Int(huff.uint32(at: 12))
        guard offset1 + 256 * 4 <= huff.count, offset2 + 64 * 4 <= huff.count else {
            throw BookImportError.unreadable("The Kindle book is damaged (its HUFF table is cut short).")
        }
        for n in 0..<256 {
            let value = huff.uint32(at: offset1 + n * 4)
            let length = Int(value & 0x1F)
            let terminal = value & 0x80 != 0
            let maxCode = length == 0 ? 0 : ((UInt64(value >> 8) + 1) << (32 - UInt64(length))) &- 1
            dict1.append((length, terminal, maxCode))
        }
        minCodes = [0]
        maxCodes = [0]
        for length in 1...32 {
            let minimum = UInt64(huff.uint32(at: offset2 + (length - 1) * 8))
            let maximum = UInt64(huff.uint32(at: offset2 + (length - 1) * 8 + 4))
            minCodes.append(minimum << (32 - UInt64(length)))
            maxCodes.append(((maximum + 1) << (32 - UInt64(length))) &- 1)
        }
        for cdic in tables.dropFirst() {
            guard cdic.count >= 16, cdic.prefix(8) == Data([0x43, 0x44, 0x49, 0x43, 0, 0, 0, 0x10]) else {
                throw BookImportError.unreadable("The Kindle book is damaged (a CDIC table is missing).")
            }
            let phrases = Int(cdic.uint32(at: 8))
            let bits = Int(cdic.uint32(at: 12))
            let count = min(1 << bits, phrases - dictionary.count)
            guard count > 0 else { continue }
            for n in 0..<count {
                guard 16 + n * 2 + 2 <= cdic.count else { break }
                let offset = Int(cdic.uint16(at: 16 + n * 2))
                guard 16 + offset + 2 <= cdic.count else { dictionary.append(nil); continue }
                let header = cdic.uint16(at: 16 + offset)
                let length = Int(header & 0x7FFF)
                let start = 18 + offset
                let end = min(start + length, cdic.count)
                dictionary.append((cdic.subdata(in: start..<end), header & 0x8000 != 0))
            }
        }
    }

    mutating func unpack(_ data: Data, depth: Int = 0) throws -> Data {
        guard depth < 32 else { throw BookImportError.unreadable("The Kindle book is damaged (its compressed text loops).") }
        var bytes = [UInt8](data)
        var bitsLeft = bytes.count * 8
        bytes += [UInt8](repeating: 0, count: 8)
        func word(_ position: Int) -> UInt64 {
            var value: UInt64 = 0
            for n in 0..<8 { value = value << 8 | UInt64(bytes[position + n]) }
            return value
        }
        var position = 0
        var x = word(0)
        var n = 32
        var output = Data()
        while true {
            if n <= 0 {
                position += 4
                guard position + 8 <= bytes.count else { break }
                x = word(position)
                n += 32
            }
            let code = (x >> UInt64(n)) & 0xFFFF_FFFF
            var (length, terminal, maxCode) = dict1[Int(code >> 24)]
            if !terminal {
                while length < 32, code < minCodes[length] { length += 1 }
                maxCode = maxCodes[length]
            }
            guard length > 0 else { throw BookImportError.unreadable("The Kindle book is damaged (bad compressed text).") }
            n -= length
            bitsLeft -= length
            if bitsLeft < 0 { break }
            guard code <= maxCode, let index = Int(exactly: (maxCode - code) >> (32 - UInt64(length))),
                  index < dictionary.count, let entry = dictionary[index] else {
                throw BookImportError.unreadable("The Kindle book is damaged (bad compressed text).")
            }
            if entry.done {
                output.append(entry.data)
            } else {
                dictionary[index] = nil
                let expanded = try unpack(entry.data, depth: depth + 1)
                dictionary[index] = (expanded, true)
                output.append(expanded)
            }
            guard output.count <= Self.maximumRecordSize else { throw BookImportError.unreadable("The Kindle book is damaged (its compressed text never ends).") }
        }
        return output
    }
}

extension Data {
    func uint16(at offset: Int) -> UInt16 {
        guard offset >= 0, offset + 2 <= count else { return 0 }
        let start = startIndex + offset
        return UInt16(self[start]) << 8 | UInt16(self[start + 1])
    }

    func uint32(at offset: Int) -> UInt32 {
        guard offset >= 0, offset + 4 <= count else { return 0 }
        let start = startIndex + offset
        return UInt32(self[start]) << 24 | UInt32(self[start + 1]) << 16 | UInt32(self[start + 2]) << 8 | UInt32(self[start + 3])
    }
}
