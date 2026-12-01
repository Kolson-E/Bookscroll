import Foundation

/// Puts picked files and folders in reading order (for a reading plan).
///
/// - A folder's book files that sit directly in it are one step each.
/// - Each subfolder is one step named after it, holding its books.
/// - Order is by name as the Files app sorts it ("2 Dune" before "10 Emma").
/// - Several picked items: the same rules, as if they were the contents of one folder.
enum ReadingListImport {
    struct Step: Equatable {
        /// Empty: the set is called by its place ("Set 3").
        var name: String
        var files: [URL]
        /// The picked item that grants access to the files.
        var scope: URL?
    }

    /// Steps for one picked folder, from its book files (any depth, as `FolderScan` lists them).
    static func steps(folder: URL, files: [URL]) -> [Step] {
        var groups: [(key: String, step: Step)] = []
        var groupIndex: [String: Int] = [:]
        for file in files {
            // Symlinked paths ("/var" and "/private/var") are resolved; a file that is not
            // under the folder after all is a step of its own, never dropped.
            let relative = FolderScan.relativePath(of: file, in: folder).split(separator: "/").map(String.init)
            if relative.count <= 1 {
                groups.append((file.lastPathComponent, Step(name: "", files: [file], scope: folder)))
            } else {
                let sub = relative[0]
                if let index = groupIndex[sub] {
                    groups[index].step.files.append(file)
                } else {
                    groupIndex[sub] = groups.count
                    groups.append((sub, Step(name: sub, files: [file], scope: folder)))
                }
            }
        }
        return sortedSteps(groups)
    }

    /// Steps for several picked items. `folderFiles` gives a picked folder's book files; it is
    /// nil for a picked file.
    static func steps(picked: [URL], folderFiles: (URL) -> [URL]?) -> [Step] {
        if picked.count == 1, let files = folderFiles(picked[0]) {
            return steps(folder: picked[0], files: files)
        }
        var groups: [(key: String, step: Step)] = []
        for url in picked {
            let name = url.lastPathComponent
            if let files = folderFiles(url) {
                if !files.isEmpty { groups.append((name, Step(name: name, files: files, scope: url))) }
            } else {
                groups.append((name, Step(name: "", files: [url], scope: nil)))
            }
        }
        return sortedSteps(groups)
    }

    /// A file name without its leading order number: "01 Dune.epub", "1. Dune.epub",
    /// "001 - Dune.epub" and "01_Dune.epub" become "Dune.epub". A name that is only a number,
    /// or a number with no separator after it ("1984.txt"), stays as it is.
    static func withoutOrderNumber(_ fileName: String) -> String {
        guard let range = fileName.range(of: #"^\d+\s*[.)_\-–—:]*\s+|^\d+\s*[.)_\-–—:]+\s*"#, options: .regularExpression) else {
            return fileName
        }
        let rest = String(fileName[range.upperBound...])
        let stem = (rest as NSString).deletingPathExtension
        let sameExtension = (rest as NSString).pathExtension == (fileName as NSString).pathExtension
        return sameExtension && stem.contains(where: { $0.isLetter || $0.isNumber }) ? rest : fileName
    }

    /// Every file of `steps`, in reading plan order: the steps in order, and the files of a
    /// subfolder by name as the Files app sorts it. Each file once.
    static func planOrder(_ steps: [Step]) -> [(file: URL, scope: URL?)] {
        var seen = Set<URL>()
        return steps.flatMap { step in
            step.files
                .sorted { $0.path.localizedStandardCompare($1.path) == .orderedAscending }
                .map { (file: $0, scope: step.scope) }
        }
        .filter { seen.insert($0.file.standardizedFileURL).inserted }
    }

    private static func sortedSteps(_ groups: [(key: String, step: Step)]) -> [Step] {
        groups
            .enumerated()
            .sorted { a, b in
                switch a.element.key.localizedStandardCompare(b.element.key) {
                case .orderedAscending: return true
                case .orderedDescending: return false
                case .orderedSame: return a.offset < b.offset
                }
            }
            .map(\.element.step)
    }
}

/// A reading list written as text, for example one copied from a chat:
///
///     1. Dune by Frank Herbert
///     2. The Hobbit | The Silmarillion
///     # Summer
///     Emma
///     Persuasion
///
/// - Each line is one set of one book, read in the order of the lines.
/// - " | " puts several books on one line in one set (read together).
/// - A line starting with "#" starts a named set: the lines under it, up to an empty line or
///   the next "#", are its books.
/// - List marks ("1.", "2)", "-", "*", "•") are ignored. "Title by Author" and
///   "Title — Author" help to tell books with the same title apart.
enum ReadingListText {
    struct Entry: Equatable {
        /// The line as written, without its list mark.
        var text: String
        var title: String
        var author: String?
    }

    struct ParsedSet: Equatable {
        var name: String
        var entries: [Entry]
    }

    struct LibraryBook: Equatable, Sendable {
        var id: UUID
        var title: String
        var author: String
    }

    static func parse(_ text: String) -> [ParsedSet] {
        var sets: [ParsedSet] = []
        var named: ParsedSet?
        func closeNamed() {
            if let set = named, !set.entries.isEmpty { sets.append(set) }
            named = nil
        }
        for raw in text.components(separatedBy: .newlines) {
            let line = raw.trimmingCharacters(in: .whitespaces)
            if line.isEmpty {
                closeNamed()
                continue
            }
            if line.hasPrefix("#") {
                closeNamed()
                let name = line.drop { $0 == "#" }.trimmingCharacters(in: .whitespaces)
                named = ParsedSet(name: name, entries: [])
                continue
            }
            let entries = line.components(separatedBy: " | ").compactMap(entry)
            guard !entries.isEmpty else { continue }
            if named != nil {
                named?.entries += entries
            } else {
                sets.append(ParsedSet(name: "", entries: entries))
            }
        }
        closeNamed()
        return sets
    }

    /// One book as written: the list mark goes; "by" or a dash splits off the author.
    static func entry(_ raw: String) -> Entry? {
        var text = raw.trimmingCharacters(in: .whitespaces)
        if let mark = text.range(of: #"^(\d+[.)]|[-*•–—])(\s+|$)"#, options: .regularExpression) {
            text.removeSubrange(mark)
        }
        text = text.trimmingCharacters(in: .whitespaces)
        guard text.contains(where: { $0.isLetter || $0.isNumber }) else { return nil }
        var title = text
        var author: String?
        for separator in [" — ", " – ", " - ", " by "] {
            if let range = text.range(of: separator, options: [.backwards, .caseInsensitive]) {
                let before = text[..<range.lowerBound].trimmingCharacters(in: .whitespaces)
                let after = text[range.upperBound...].trimmingCharacters(in: .whitespaces)
                if !before.isEmpty && !after.isEmpty {
                    title = before
                    author = after
                    break
                }
            }
        }
        title = title.trimmingCharacters(in: CharacterSet(charactersIn: "\"“”'‘’*_ "))
        return Entry(text: text, title: title, author: author)
    }

    /// The library book `entry` names, or nil when none fits well enough. Tries, in order: the
    /// same title; the same title without its subtitle; the whole line as a title; one title
    /// that holds the other; the closest title by words (at least 60 % of words shared).
    static func match(_ entry: Entry, in books: [LibraryBook]) -> UUID? {
        let keyed = books.map { (book: $0, key: key($0.title), short: key(mainTitle($0.title))) }
        let authorKey = entry.author.map(key)
        func pick(_ candidates: [LibraryBook]) -> UUID? {
            guard !candidates.isEmpty else { return nil }
            if let authorKey, !authorKey.isEmpty {
                let byAuthor = candidates.filter { authorFits(key($0.author), authorKey) }
                if let first = byAuthor.first { return first.id }
            }
            return candidates.first?.id
        }
        let wanted = key(entry.title)
        let whole = key(entry.text)
        guard !wanted.isEmpty || !whole.isEmpty else { return nil }

        if let id = pick(keyed.filter { $0.key == wanted }.map(\.book)) { return id }
        let wantedShort = key(mainTitle(entry.title))
        if !wantedShort.isEmpty, let id = pick(keyed.filter { $0.short == wantedShort || $0.key == wantedShort }.map(\.book)) { return id }
        if whole != wanted, let id = pick(keyed.filter { $0.key == whole || $0.short == whole }.map(\.book)) { return id }

        if wanted.count >= 4 {
            let holding = keyed.filter { $0.key.contains(wanted) || (wanted.contains($0.key) && $0.key.count >= 4) }.map(\.book)
            if holding.count == 1 { return holding[0].id }
            if holding.count > 1, let authorKey {
                let byAuthor = holding.filter { authorFits(key($0.author), authorKey) }
                if byAuthor.count == 1 { return byAuthor[0].id }
            }
        }

        let wantedWords = Set(wanted.split(separator: " "))
        guard !wantedWords.isEmpty else { return nil }
        var best: (id: UUID, score: Double)?
        var tied = false
        for item in keyed {
            let words = Set(item.key.split(separator: " "))
            guard !words.isEmpty else { continue }
            var score = Double(words.intersection(wantedWords).count) / Double(words.union(wantedWords).count)
            if let authorKey, authorFits(key(item.book.author), authorKey) { score += 0.15 }
            if score > (best?.score ?? 0) + 0.001 {
                best = (item.book.id, score)
                tied = false
            } else if let current = best, abs(score - current.score) <= 0.001 {
                tied = true
            }
        }
        guard let best, best.score >= 0.6, !tied else { return nil }
        return best.id
    }

    /// Lowercase letters and digits, single spaces, no accents, "&" as "and", without a
    /// leading "the", "a" or "an".
    static func key(_ text: String) -> String {
        let folded = text
            .folding(options: [.diacriticInsensitive, .caseInsensitive, .widthInsensitive], locale: Locale(identifier: "en_US_POSIX"))
            .replacingOccurrences(of: "&", with: " and ")
        var words: [String] = []
        var current = ""
        for scalar in folded.unicodeScalars {
            if CharacterSet.alphanumerics.contains(scalar) {
                current.unicodeScalars.append(scalar)
            } else if scalar == "'" || scalar == "\u{2019}" {
                continue
            } else if !current.isEmpty {
                words.append(current)
                current = ""
            }
        }
        if !current.isEmpty { words.append(current) }
        if words.count > 1, ["the", "a", "an"].contains(words[0]) { words.removeFirst() }
        return words.joined(separator: " ")
    }

    /// The title before a subtitle ("Dune: Deluxe Edition" → "Dune").
    static func mainTitle(_ title: String) -> String {
        for separator in [":", " (", " — ", " – "] {
            if let range = title.range(of: separator), range.lowerBound > title.startIndex {
                return String(title[..<range.lowerBound])
            }
        }
        return title
    }

    private static func authorFits(_ bookAuthor: String, _ wanted: String) -> Bool {
        guard !bookAuthor.isEmpty, !wanted.isEmpty else { return false }
        if bookAuthor.contains(wanted) || wanted.contains(bookAuthor) { return true }
        // "Herbert" or "F. Herbert" for "Frank Herbert": the last names agree.
        return bookAuthor.split(separator: " ").last == wanted.split(separator: " ").last
    }

    enum Resolution: Equatable {
        case found(UUID)
        case notFound
        /// An earlier line already names this book (a book is in one set only).
        case repeated(UUID)

        var bookID: UUID? {
            if case let .found(id) = self { return id }
            return nil
        }
    }

    struct ResolvedSet: Equatable {
        var name: String
        var entries: [(entry: Entry, resolution: Resolution)]

        static func == (a: ResolvedSet, b: ResolvedSet) -> Bool {
            a.name == b.name && a.entries.map(\.entry) == b.entries.map(\.entry)
                && a.entries.map(\.resolution) == b.entries.map(\.resolution)
        }

        var bookIDs: [UUID] { entries.compactMap(\.resolution.bookID) }
    }

    /// Each entry with its library book.
    static func resolve(_ sets: [ParsedSet], in books: [LibraryBook]) -> [ResolvedSet] {
        var used = Set<UUID>()
        return sets.map { set in
            ResolvedSet(name: set.name, entries: set.entries.map { entry in
                guard let id = match(entry, in: books) else { return (entry, .notFound) }
                return (entry, used.insert(id).inserted ? .found(id) : .repeated(id))
            })
        }
    }
}
