import Foundation

/// Each book's text, stored once, compressed (LZFSE), beside the library:
/// `Application Support/BookText/<book id>/text.lzfse` with `chunks.json` listing its parts.
///
/// Before, every post row held its own copy of its text, and both post styles (Paragraphs and
/// Passages) held the whole book again. Now a post row holds only where its text is (its
/// offsets) and an empty `text`; the words come from here. A post is defined by words and
/// sentences, not by the screen, so changing the text size never cuts posts again.
///
/// The text is cut into parts of about `chunkTarget` UTF-16 units (about 3,000 words), always
/// at the start of a paragraph. A part is decompressed when a post needs it and kept in
/// memory; its neighbours are decompressed in the background, so the next and the previous
/// part are ready before the feed or the reader reaches them.
///
/// Thread-safe.
final class BookTextStore: @unchecked Sendable {
    static let shared = BookTextStore()

    /// Size of one part, in UTF-16 units. Parts end at a paragraph start.
    static let chunkTarget = 16_384
    static let manifestName = "chunks.json"
    static let dataName = "text.lzfse"

    /// UI tests use a temporary folder (set before anything reads it).
    static var directory = URL.applicationSupportDirectory.appendingPathComponent("BookText", isDirectory: true)

    struct Chunk: Codable, Equatable, Sendable {
        /// The part's range in the book's normalized text, in UTF-16 units.
        var start: Int
        var end: Int
        /// Where its bytes are in the data file.
        var offset: Int
        var length: Int
        /// LZFSE; false when compression would not make it smaller (then plain UTF-8).
        var compressed: Bool
    }

    struct Manifest: Codable, Equatable, Sendable {
        var version = 1
        var total: Int
        var chunks: [Chunk]
    }

    static func folder(bookID: UUID, in root: URL = directory) -> URL {
        root.appendingPathComponent(bookID.uuidString, isDirectory: true)
    }

    // MARK: Writing

    /// Writes a book's normalized text. `paragraphStarts` are the offsets where paragraphs
    /// start; parts are cut only there. The folder is written aside and then moved into place,
    /// so a book's folder is always complete.
    @discardableResult
    static func write(text: String, paragraphStarts: [Int], bookID: UUID, in root: URL = directory) throws -> Manifest {
        let manager = FileManager.default
        try manager.createDirectory(at: root, withIntermediateDirectories: true)
        let staging = root.appendingPathComponent(".staging-\(UUID().uuidString)", isDirectory: true)
        try manager.createDirectory(at: staging, withIntermediateDirectories: true)
        defer { try? manager.removeItem(at: staging) }

        let full = text as NSString
        let total = full.length
        var bounds: [Int] = [0]
        for start in paragraphStarts where start > bounds[bounds.count - 1] && start < total {
            if start - bounds[bounds.count - 1] >= chunkTarget { bounds.append(start) }
        }
        bounds.append(total)

        var data = Data()
        var chunks: [Chunk] = []
        for (start, end) in zip(bounds, bounds.dropFirst()) where end > start || total == 0 {
            let raw = Data(full.substring(with: NSRange(location: start, length: end - start)).utf8)
            var bytes = raw
            var compressed = false
            if let packed = try? (raw as NSData).compressed(using: .lzfse) as Data, packed.count < raw.count {
                bytes = packed
                compressed = true
            }
            chunks.append(Chunk(start: start, end: end, offset: data.count, length: bytes.count, compressed: compressed))
            data.append(bytes)
        }
        let manifest = Manifest(total: total, chunks: chunks)
        try data.write(to: staging.appendingPathComponent(dataName), options: .atomic)
        try JSONEncoder().encode(manifest).write(to: staging.appendingPathComponent(manifestName), options: .atomic)

        let target = folder(bookID: bookID, in: root)
        if manager.fileExists(atPath: target.path) { try manager.removeItem(at: target) }
        try manager.moveItem(at: staging, to: target)
        shared.forget(bookID: bookID, root: root)
        return manifest
    }

    static func remove(bookID: UUID, in root: URL = directory) {
        try? FileManager.default.removeItem(at: folder(bookID: bookID, in: root))
        shared.forget(bookID: bookID, root: root)
    }

    /// Bytes used by the text of all books.
    static func totalSize(in root: URL = directory) -> Int {
        guard let enumerator = FileManager.default.enumerator(at: root, includingPropertiesForKeys: [.fileSizeKey]) else { return 0 }
        var total = 0
        for case let url as URL in enumerator {
            total += (try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0
        }
        return total
    }

    // MARK: Post text

    /// The text of a post from its place in the book: a paragraph's text is its range without
    /// the blank line after it; a passage's is its range without the white space around it.
    /// These are the rules the importer cuts posts by (`Segmenter`).
    static func postText(style: PostStyle, range: String) -> String {
        switch style {
        case .paragraph:
            let text = range as NSString
            return text.hasSuffix(Segmenter.separator) ? text.substring(to: text.length - Segmenter.separatorLength) : range
        case .passage:
            return range.trimmingCharacters(in: .whitespacesAndNewlines)
        }
    }

    /// The text of a post of a book stored here; nil when the book's text is not here.
    func text(bookID: UUID, style: PostStyle, start: Int, end: Int, root: URL = BookTextStore.directory) -> String? {
        guard let range = range(bookID: bookID, start: start, end: end, root: root) else { return nil }
        return Self.postText(style: style, range: range)
    }

    /// The book's text from `start` to `end`; nil when the book's text is not here.
    func range(bookID: UUID, start: Int, end: Int, root: URL = BookTextStore.directory) -> String? {
        guard let manifest = manifest(bookID: bookID, root: root) else { return nil }
        let start = max(0, start)
        let end = min(manifest.total, end)
        guard start <= end else { return nil }
        guard start < end else { return "" }
        guard let first = Self.chunkIndex(containing: start, in: manifest) else { return nil }
        var result = ""
        var index = first
        while index < manifest.chunks.count, manifest.chunks[index].start < end {
            let chunk = manifest.chunks[index]
            guard let text = chunkText(bookID: bookID, index: index, manifest: manifest, root: root) else { return nil }
            let lower = max(start, chunk.start) - chunk.start
            let upper = min(end, chunk.end) - chunk.start
            result += text.substring(with: NSRange(location: lower, length: upper - lower))
            index += 1
        }
        prefetch(bookID: bookID, around: first ..< index, manifest: manifest, root: root)
        return result
    }

    /// The whole normalized text of a book stored here.
    func fullText(bookID: UUID, root: URL = BookTextStore.directory) -> String? {
        guard let manifest = manifest(bookID: bookID, root: root) else { return nil }
        return range(bookID: bookID, start: 0, end: manifest.total, root: root)
    }

    func hasText(bookID: UUID, root: URL = BookTextStore.directory) -> Bool {
        manifest(bookID: bookID, root: root) != nil
    }

    // MARK: Reading, uncached (verification)

    /// Reads a stored book straight from its files, bypassing memory, to check what was written.
    struct Reader {
        let manifest: Manifest
        private let parts: [NSString]

        init?(bookID: UUID, root: URL = BookTextStore.directory) {
            let folder = BookTextStore.folder(bookID: bookID, in: root)
            guard let manifestData = try? Data(contentsOf: folder.appendingPathComponent(BookTextStore.manifestName)),
                  let manifest = try? JSONDecoder().decode(Manifest.self, from: manifestData),
                  let data = try? Data(contentsOf: folder.appendingPathComponent(BookTextStore.dataName)) else { return nil }
            var parts: [NSString] = []
            for chunk in manifest.chunks {
                guard chunk.offset >= 0, chunk.length >= 0, chunk.offset + chunk.length <= data.count,
                      let text = BookTextStore.decode(data.subdata(in: chunk.offset ..< chunk.offset + chunk.length), chunk: chunk) else { return nil }
                parts.append(text)
            }
            self.manifest = manifest
            self.parts = parts
        }

        func range(start: Int, end: Int) -> String? {
            guard start >= 0, start <= end, end <= manifest.total else { return nil }
            var result = ""
            for (chunk, text) in zip(manifest.chunks, parts) where chunk.start < end && start < chunk.end {
                let lower = max(start, chunk.start) - chunk.start
                let upper = min(end, chunk.end) - chunk.start
                result += text.substring(with: NSRange(location: lower, length: upper - lower))
            }
            return result
        }

        /// True when every post's text, rebuilt from the stored text, is byte for byte the text
        /// it had.
        func matches(_ posts: [(style: PostStyle, start: Int, end: Int, text: String)]) -> Bool {
            for post in posts {
                guard let range = range(start: post.start, end: post.end) else { return false }
                let rebuilt = BookTextStore.postText(style: post.style, range: range)
                guard rebuilt.utf8.elementsEqual(post.text.utf8) else { return false }
            }
            return true
        }
    }

    // MARK: Memory

    private let lock = NSLock()
    /// Manifests read so far.
    private var manifests: [String: Manifest] = [:]
    private let parts: NSCache<NSString, NSString> = {
        let cache = NSCache<NSString, NSString>()
        // About 32 KB each: up to about 3 MB.
        cache.countLimit = 96
        return cache
    }()
    private let prefetchQueue = DispatchQueue(label: "BookTextStore.prefetch", qos: .utility)

    private func bookKey(_ bookID: UUID, _ root: URL) -> String { "\(root.path)|\(bookID.uuidString)" }

    private func partKey(_ bookID: UUID, _ index: Int, _ root: URL) -> NSString { "\(bookKey(bookID, root))#\(index)" as NSString }

    func forget(bookID: UUID, root: URL = BookTextStore.directory) {
        lock.lock()
        let manifest = manifests.removeValue(forKey: bookKey(bookID, root))
        lock.unlock()
        for index in 0 ..< (manifest?.chunks.count ?? 0) {
            parts.removeObject(forKey: partKey(bookID, index, root))
        }
    }

    private func manifest(bookID: UUID, root: URL) -> Manifest? {
        let key = bookKey(bookID, root)
        lock.lock()
        if let known = manifests[key] {
            lock.unlock()
            return known
        }
        lock.unlock()
        let url = Self.folder(bookID: bookID, in: root).appendingPathComponent(Self.manifestName)
        let manifest = (try? Data(contentsOf: url)).flatMap { try? JSONDecoder().decode(Manifest.self, from: $0) }
        lock.lock()
        // A missing book is not remembered: its text may be written in a moment (import).
        if manifest != nil { manifests[key] = manifest }
        lock.unlock()
        return manifest
    }

    private func chunkText(bookID: UUID, index: Int, manifest: Manifest, root: URL) -> NSString? {
        let key = partKey(bookID, index, root)
        if let cached = parts.object(forKey: key) { return cached }
        let chunk = manifest.chunks[index]
        let url = Self.folder(bookID: bookID, in: root).appendingPathComponent(Self.dataName)
        guard let handle = try? FileHandle(forReadingFrom: url) else { return nil }
        defer { try? handle.close() }
        guard (try? handle.seek(toOffset: UInt64(chunk.offset))) != nil,
              let bytes = try? handle.read(upToCount: chunk.length), bytes.count == chunk.length,
              let text = Self.decode(bytes, chunk: chunk) else { return nil }
        parts.setObject(text, forKey: key)
        return text
    }

    fileprivate static func decode(_ bytes: Data, chunk: Chunk) -> NSString? {
        let raw: Data
        if chunk.compressed {
            guard let unpacked = try? (bytes as NSData).decompressed(using: .lzfse) as Data else { return nil }
            raw = unpacked
        } else {
            raw = bytes
        }
        guard let string = String(data: raw, encoding: .utf8) else { return nil }
        let text = string as NSString
        guard text.length == chunk.end - chunk.start else { return nil }
        return text
    }

    /// Decompresses the parts before and after `range` in the background.
    private func prefetch(bookID: UUID, around range: Range<Int>, manifest: Manifest, root: URL) {
        let neighbours = [range.lowerBound - 1, range.upperBound].filter { manifest.chunks.indices.contains($0) }
        let missing = neighbours.filter { parts.object(forKey: partKey(bookID, $0, root)) == nil }
        guard !missing.isEmpty else { return }
        prefetchQueue.async { [self] in
            for index in missing { _ = chunkText(bookID: bookID, index: index, manifest: manifest, root: root) }
        }
    }

    static func chunkIndex(containing offset: Int, in manifest: Manifest) -> Int? {
        let chunks = manifest.chunks
        guard !chunks.isEmpty else { return nil }
        var low = 0
        var high = chunks.count - 1
        while low < high {
            let mid = (low + high + 1) / 2
            if chunks[mid].start <= offset { low = mid } else { high = mid - 1 }
        }
        return low
    }
}

extension Segment {
    /// The segment's text: its own copy, or for a book whose text is stored once
    /// (`BookTextStore`), the text at its place in the book.
    var resolvedText: String {
        let own = text
        guard own.isEmpty else { return own }
        return BookTextStore.shared.text(bookID: bookID, style: style, start: charStart, end: charEnd) ?? ""
    }
}
