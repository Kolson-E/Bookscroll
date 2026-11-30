import CoreGraphics
import Foundation
import XCTest
@testable import Bookscroll

/// Property tests: each test states a rule that must hold for every input, then checks it on
/// many random inputs from a fixed seed (so a failure is repeatable). Most rules come from a
/// bug fixed earlier; the comment on each test names it.
///
/// On a failure the log has `PROPERTY: <name> failed at case <n> seed <s>`; the test stops at
/// the first failing case so the log shows one counterexample.
@MainActor
final class PropertyTests: XCTestCase {
    // MARK: Harness

    private func property(
        _ name: String,
        cases: Int = 200,
        seed: UInt64 = 0xB00C_5C40_11,
        file: StaticString = #filePath,
        line: UInt = #line,
        _ body: (inout SeededGenerator) throws -> Void
    ) rethrows {
        for n in 0..<cases {
            let caseSeed = seed &+ UInt64(n) &* 0x9E37_79B9_7F4A_7C15
            var rng = SeededGenerator(seed: caseSeed)
            let failuresBefore = testRun?.totalFailureCount ?? 0
            try body(&rng)
            if (testRun?.totalFailureCount ?? 0) > failuresBefore {
                print("PROPERTY: \(name) failed at case \(n) seed \(caseSeed)")
                return
            }
        }
    }

    // MARK: Generators

    private static let words = [
        "river", "stone", "bridge", "a", "I", "naïve", "Ünïcödé", "日本語の本", "😀", "👩‍👩‍👧",
        "e\u{0301}", "Dr.", "U.S.", "3.14", "—", "…", "\u{201C}Quoted\u{201D}", "it\u{2019}s",
        "(paren)", "x", "Mr.", "e.g.", "!!!", "*", "§12", "مرحبا", "Привет",
    ]
    private static let gaps = [
        " ", " ", " ", " ", "  ", "\t", "\n", "\r\n", "\r", "\u{2028}", "\u{0085}", "\u{00A0}",
        ". ", ". ", "! ", "? ", ", ", "; ", ".\n", "\u{2029}",
    ]

    private static func pick<T>(_ items: [T], _ rng: inout SeededGenerator) -> T {
        items[Int.random(in: 0..<items.count, using: &rng)]
    }

    /// Random text: words, punctuation, emoji, combining marks, CJK, every kind of line break.
    private static func text(_ rng: inout SeededGenerator, maxTokens: Int = 60) -> String {
        let count = Int.random(in: 0...maxTokens, using: &rng)
        var result = Bool.random(using: &rng) ? pick(gaps, &rng) : ""
        for _ in 0..<count {
            result += pick(words, &rng)
            result += pick(gaps, &rng)
        }
        return result
    }

    /// Random paragraphs: some with no letters (dropped by the importer), chapters that change,
    /// images after some paragraphs. Image numbers are unique, as the parsers give them.
    private static func paragraphs(_ rng: inout SeededGenerator, maxCount: Int = 14) -> [ParsedParagraph] {
        let count = Int.random(in: 0...maxCount, using: &rng)
        var chapter = pick(["", "One", "Two"], &rng)
        var nextImage = 0
        var result: [ParsedParagraph] = []
        for _ in 0..<count {
            if Int.random(in: 0..<5, using: &rng) == 0 { chapter = pick(["", "One", "Two", "Three"], &rng) }
            let text: String
            switch Int.random(in: 0..<10, using: &rng) {
            case 0: text = pick(["* * *", "", "   ", "\n\n", "—", "\u{2028}"], &rng)
            case 1: text = Fixtures.paragraphs(count: 1, seed: Int.random(in: 1...1000, using: &rng))[0].text
            default: text = Self.text(&rng)
            }
            var images: [Int] = []
            for _ in 0..<Int.random(in: 0...2, using: &rng) where Int.random(in: 0..<3, using: &rng) == 0 {
                images.append(nextImage)
                nextImage += 1
            }
            result.append(ParsedParagraph(text: text, chapter: chapter, images: images))
        }
        return result
    }

    private static func slice(_ text: NSString, _ draft: SegmentDraft) -> String {
        TextUtils.substring(text, from: draft.charStart, to: draft.charEnd)
    }

    // MARK: Segmenter

    /// Segments of each style tile the text, and a post's text is what the stored text gives
    /// for its range (the reader and the feed read the same words). The old check trimmed
    /// paragraph text with `.whitespacesAndNewlines`, which is not the rule the store uses.
    func testSegmentsTileTheTextAndMatchTheStoredText() {
        property("segments tile") { rng in
            let book = Segmenter.segment(Self.paragraphs(&rng))
            let text = book.normalizedText as NSString
            XCTAssertEqual(book.totalCharacters, text.length)
            let styles: [(PostStyle, [SegmentDraft])] = [(.paragraph, book.paragraphs), (.passage, book.passages)]
            for (style, drafts) in styles {
                if text.length == 0 {
                    XCTAssertTrue(drafts.isEmpty)
                    continue
                }
                XCTAssertEqual(drafts.first?.charStart, 0, "\(style)")
                XCTAssertEqual(drafts.last?.charEnd, text.length, "\(style)")
                for (i, draft) in drafts.enumerated() {
                    XCTAssertEqual(draft.index, i)
                    XCTAssertEqual(draft.style, style)
                    XCTAssertLessThan(draft.charStart, draft.charEnd, "Empty \(style) \(i)")
                    if i > 0 { XCTAssertEqual(drafts[i - 1].charEnd, draft.charStart, "Gap before \(style) \(i)") }
                    XCTAssertEqual(draft.text, BookTextStore.postText(style: style, range: Self.slice(text, draft)), "\(style) \(i) text")
                    XCTAssertTrue(TextUtils.hasLetterOrDigit(draft.text), "\(style) \(i) has no words: \(draft.text.debugDescription)")
                }
            }
            // A paragraph never holds a blank line, so the separator is unambiguous.
            for paragraph in book.paragraphs {
                XCTAssertFalse(paragraph.text.contains("\n\n"))
            }
        }
    }

    /// Passages: never across a chapter change; at most 130 words unless one sentence is
    /// longer; each ends at an image.
    func testPassagesKeepToChaptersAndEndAtImages() {
        property("passages") { rng in
            let input = Self.paragraphs(&rng)
            let book = Segmenter.segment(input)
            for passage in book.passages {
                let inside = book.paragraphs.filter { $0.charStart < passage.charEnd && passage.charStart < $0.charEnd }
                XCTAssertEqual(Set(inside.map(\.chapter)).count, 1, "Passage \(passage.index) crosses a chapter")
                XCTAssertEqual(passage.chapter, inside.first?.chapter)
            }
            for anchor in book.imageAnchors {
                let holders = book.passages.filter { $0.charStart < anchor.offset && anchor.offset <= $0.charEnd }
                XCTAssertEqual(holders.count, 1, "Exactly one passage shows image \(anchor.image)")
                let paragraph = book.paragraphs.first { $0.charStart < anchor.offset && anchor.offset <= $0.charEnd }
                XCTAssertEqual(holders.first?.charEnd, paragraph?.charEnd, "The passage ends at image \(anchor.image)")
            }
        }
    }

    /// No image is lost or doubled by the importer's text step, and each sits at the end of a
    /// paragraph's text, in exactly one paragraph post (the EPUB pictures that went missing).
    func testEveryImageIsKeptOnceAtAParagraphEnd() {
        property("images kept") { rng in
            let input = Self.paragraphs(&rng)
            let book = Segmenter.segment(input)
            let given = input.flatMap(\.images)
            if book.paragraphs.isEmpty {
                XCTAssertTrue(book.imageAnchors.isEmpty)
                return
            }
            XCTAssertEqual(book.imageAnchors.map(\.image).sorted(), given.sorted(), "Images lost or doubled")
            for anchor in book.imageAnchors {
                let holders = book.paragraphs.filter { $0.charStart < anchor.offset && anchor.offset <= $0.charEnd }
                XCTAssertEqual(holders.count, 1, "Exactly one post holds image \(anchor.image)")
                if let paragraph = holders.first {
                    XCTAssertEqual(anchor.offset, paragraph.charStart + paragraph.text.utf16.count, "Image \(anchor.image) is at the paragraph's end")
                }
            }
            XCTAssertEqual(book.imageAnchors.map(\.offset), book.imageAnchors.map(\.offset).sorted(), "Anchors are in book order")
        }
    }

    // MARK: Splitting and chunking

    /// Word limit parts: they tile the text, each has 1 to `limit` words, and a text within the
    /// limit stays whole (the split paragraph that lost words, and parts out of order).
    func testWordLimitPartsTileAndKeepToTheLimit() {
        let splitter = SentenceSplitter()
        property("post parts") { rng in
            let text = Self.text(&rng, maxTokens: 120)
            let limit = Int.random(in: 1...40, using: &rng)
            let length = (text as NSString).length
            let parts = PostSplitter.parts(of: text, limit: limit, splitter: splitter)
            XCTAssertEqual(parts.first?.lowerBound, 0)
            XCTAssertEqual(parts.last?.upperBound, length)
            for i in parts.indices.dropFirst() {
                XCTAssertEqual(parts[i - 1].upperBound, parts[i].lowerBound, "Gap before part \(i)")
            }
            if TextUtils.wordCount(text) <= limit {
                XCTAssertEqual(parts.count, 1)
                return
            }
            for (i, part) in parts.enumerated() {
                let words = TextUtils.wordCount(TextUtils.substring(text as NSString, from: part.lowerBound, to: part.upperBound))
                XCTAssertLessThanOrEqual(words, limit, "Part \(i) of \(parts.count) is over the limit")
                XCTAssertGreaterThanOrEqual(words, 1, "Part \(i) of \(parts.count) has no words")
            }
        }
    }

    /// The passage chunker's rules on random sentence lists.
    func testPassageChunksFollowTheirRules() {
        property("chunker", cases: 1000) { rng in
            let count = Int.random(in: 0...40, using: &rng)
            var units: [PassageChunker.Unit] = []
            var chapter = "A"
            for _ in 0..<count {
                if Int.random(in: 0..<8, using: &rng) == 0 { chapter = Self.pick(["A", "B", "C"], &rng) }
                let ends = Bool.random(using: &rng)
                units.append(PassageChunker.Unit(
                    words: Int.random(in: 0...(Int.random(in: 0..<10, using: &rng) == 0 ? 200 : 50), using: &rng),
                    endsParagraph: ends,
                    chapter: chapter,
                    imageFollows: ends && Int.random(in: 0..<4, using: &rng) == 0
                ))
            }
            let chunks = PassageChunker.chunk(units)
            XCTAssertEqual(chunks.first?.lowerBound ?? 0, 0)
            XCTAssertEqual(chunks.last?.upperBound ?? 0, units.count)
            for (k, chunk) in chunks.enumerated() {
                XCTAssertFalse(chunk.isEmpty)
                if k > 0 { XCTAssertEqual(chunks[k - 1].upperBound, chunk.lowerBound) }
                let members = units[chunk]
                XCTAssertEqual(Set(members.map(\.chapter)).count, 1, "Chunk \(k) crosses a chapter")
                let words = members.map(\.words).reduce(0, +)
                XCTAssertTrue(words <= PassageChunker.maximumWords || chunk.count == 1, "Chunk \(k) has \(words) words")
                var running = 0
                for i in chunk.dropLast() {
                    running += units[i].words
                    XCTAssertFalse(units[i].imageFollows, "Chunk \(k) runs past an image")
                    XCTAssertFalse(units[i].endsParagraph && running >= PassageChunker.minimumWordsAtParagraphEnd, "Chunk \(k) runs past a paragraph end at \(running) words")
                }
            }
        }
    }

    /// The binary search agrees with a plain scan.
    func testSegmentLocatorAgreesWithAScan() {
        property("locator", cases: 2000) { rng in
            var starts: [Int] = [0]
            for _ in 0..<Int.random(in: 0...30, using: &rng) {
                starts.append(starts.last! + Int.random(in: 1...20, using: &rng))
            }
            let offset = Int.random(in: -5...(starts.last! + 25), using: &rng)
            let expected = starts.lastIndex { $0 <= offset } ?? 0
            XCTAssertEqual(SegmentLocator.index(containing: offset, starts: starts), expected, "starts \(starts) offset \(offset)")
        }
        XCTAssertNil(SegmentLocator.index(containing: 3, starts: []))
    }

    // MARK: Feed engine

    private struct FeedSetup {
        let source = InMemorySegmentSource()
        var books: [FeedBook] = []
        var segmented: [UUID: SegmentedBook] = [:]
    }

    private static func feedSetup(_ rng: inout SeededGenerator, now: Date) -> FeedSetup {
        var setup = FeedSetup()
        for ordinal in 0..<Int.random(in: 1...4, using: &rng) {
            let paragraphs = Bool.random(using: &rng)
                ? Fixtures.paragraphs(count: Int.random(in: 1...60, using: &rng), chapterEvery: Int.random(in: 1...12, using: &rng), seed: Int.random(in: 1...10_000, using: &rng))
                : Self.paragraphs(&rng, maxCount: 30)
            let segmented = Segmenter.segment(paragraphs)
            guard segmented.totalCharacters > 0 else { continue }
            let id = UUID()
            setup.source.add(bookID: id, segmented: segmented)
            setup.segmented[id] = segmented
            let position = Bool.random(using: &rng) ? 0 : Int.random(in: 0..<segmented.totalCharacters, using: &rng)
            var book = Fixtures.feedBook(id: id, ordinal: ordinal, title: "Book \(ordinal)", segmented: segmented, position: position)
            switch Int.random(in: 0..<8, using: &rng) {
            case 0: book.finishedAt = now
            case 1: book.hiddenFromMix = true
            case 2: book.snoozedUntil = now.addingTimeInterval(3600)
            case 3: book.snoozedUntil = now.addingTimeInterval(-3600)
            default: break
            }
            book.feedWeight = Self.pick([0, 0.5, 1, 1, 3, 20], &rng)
            setup.books.append(book)
        }
        return setup
    }

    /// Mix mode over random libraries, word limits and reading: no post twice, finished and
    /// hidden books left out, the parts of a paragraph together and in order, no text skipped
    /// or repeated within a book, each book starts where the reader stopped, positions only go
    /// forward, and loading always moves on or reaches the end (the feed that froze).
    func testMixFeedRules() {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        property("mix feed", cases: 120) { rng in
            let setup = Self.feedSetup(&rng, now: now)
            let limit: WordLimit = Bool.random(using: &rng) ? .off : .words(Int.random(in: 3...60, using: &rng))
            let style: PostStyle = Bool.random(using: &rng) ? .paragraph : .passage
            let engine = FeedEngine(source: setup.source, books: setup.books, style: style, mode: .mix, seed: rng.next(), wordLimit: limit, now: { now })
            let included = Set(setup.books.filter { !$0.isExcludedFromMix(now: now) }.map(\.id))
            var positions = Dictionary(uniqueKeysWithValues: setup.books.map { ($0.id, $0.positionOffset) })
            var rounds = 0
            while !engine.isAtEnd && rounds < 400 {
                rounds += 1
                let before = engine.posts.count
                let asked = Int.random(in: 1...30, using: &rng)
                engine.loadMore(asked)
                let added = engine.posts.count - before
                XCTAssertTrue(added == asked || (added < asked && engine.isAtEnd), "loadMore(\(asked)) added \(added) without reaching the end")
                if !engine.posts.isEmpty, Bool.random(using: &rng) {
                    let through = engine.posts[Int.random(in: 0..<engine.posts.count, using: &rng)].id
                    for (book, offset) in engine.markShown(through: through) {
                        XCTAssertGreaterThan(offset, positions[book] ?? 0, "A position moved back")
                        positions[book] = offset
                    }
                }
            }
            XCTAssertTrue(engine.isAtEnd, "The feed never reached its end")

            let posts = engine.posts
            XCTAssertEqual(Set(posts.map(\.id)).count, posts.count, "A post is in the list twice")
            for post in posts {
                XCTAssertTrue(included.contains(post.bookID), "A finished, hidden or snoozed book is in Mix")
                XCTAssertEqual(engine.index(ofPost: post.id).map { posts[$0].id }, post.id)
            }
            for (i, post) in posts.enumerated() where post.part < post.partCount {
                guard i + 1 < posts.count else { continue }
                let next = posts[i + 1]
                XCTAssertTrue(next.bookID == post.bookID && next.segment.index == post.segment.index && next.part == post.part + 1, "Part \(post.part)/\(post.partCount) is not followed by the next part")
                XCTAssertEqual(next.segment.charStart, post.segment.charEnd, "Parts do not tile")
            }
            for book in setup.books where included.contains(book.id) {
                let own = posts.filter { $0.bookID == book.id }
                guard book.positionOffset < book.totalCharacters else { continue }
                guard let first = own.first, let last = own.last else {
                    XCTFail("Book \(book.ordinal) never appeared")
                    continue
                }
                XCTAssertTrue(first.segment.charStart <= book.positionOffset && book.positionOffset < first.segment.charEnd, "Book \(book.ordinal) does not start where the reader stopped")
                XCTAssertEqual(last.segment.charEnd, book.totalCharacters, "Book \(book.ordinal) stops before its end")
                for (a, b) in zip(own, own.dropFirst()) {
                    XCTAssertEqual(a.segment.charEnd, b.segment.charStart, "Text skipped or repeated in book \(book.ordinal)")
                }
            }
        }
    }

    /// Rebuilding the feed (a new shuffle) never shows a post again that was already shown.
    func testRefreshNeverShowsAShownPostAgain() {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        property("refresh", cases: 80) { rng in
            let setup = Self.feedSetup(&rng, now: now)
            let limit: WordLimit = Bool.random(using: &rng) ? .off : .words(Int.random(in: 3...60, using: &rng))
            let engine = FeedEngine(source: setup.source, books: setup.books, style: .paragraph, mode: .mix, seed: rng.next(), wordLimit: limit, now: { now })
            var shown: Set<String> = []
            for _ in 0..<Int.random(in: 1...6, using: &rng) {
                engine.loadMore(Int.random(in: 1...40, using: &rng))
                if !engine.posts.isEmpty {
                    let last = Int.random(in: 0..<engine.posts.count, using: &rng)
                    engine.markShown(through: engine.posts[last].id)
                    for post in engine.posts[0...last] {
                        XCTAssertFalse(shown.contains(post.id), "Post shown again after a refresh")
                    }
                    shown.formUnion(engine.posts[0...last].map(\.id))
                }
                engine.refresh(seed: rng.next())
            }
            XCTAssertTrue(shown.isSubset(of: engine.shownIDs))
        }
    }

    // MARK: Bars

    /// The bars stay inside their range whatever the scroll view, the flick and the ease do,
    /// and an ease never goes past its goal.
    func testBarsStayInRangeAndEasesNeverOvershoot() {
        property("bars", cases: 500) { rng in
            var motion = ScrollChromeMotion(navigationDistance: CGFloat.random(in: 0...80, using: &rng), tabDistance: CGFloat.random(in: 0...120, using: &rng))
            for _ in 0..<60 {
                let wild: [CGFloat] = [.infinity, -.infinity, .nan, 1e9, -1e9]
                let value = Int.random(in: 0..<12, using: &rng) == 0 ? Self.pick(wild, &rng) : CGFloat.random(in: -400...400, using: &rng)
                switch Int.random(in: 0..<7, using: &rng) {
                case 0: motion.scroll(by: value)
                case 1: motion.guide(by: value)
                case 2: motion.carry(velocity: value * 50, toward: CGFloat.random(in: -50...200, using: &rng))
                case 3: motion.place(value)
                case 4: motion.setDistances(navigation: CGFloat.random(in: 0...80, using: &rng), tab: CGFloat.random(in: 0...120, using: &rng))
                default:
                    let target = CGFloat.random(in: -50...200, using: &rng)
                    let goal = min(motion.fullDistance, max(0, target))
                    let side = motion.hidden - goal
                    motion.settle(toward: target, dt: Double.random(in: -0.05...0.2, using: &rng))
                    XCTAssertGreaterThanOrEqual((motion.hidden - goal) * side, 0, "An ease went past its goal")
                }
                XCTAssertTrue(motion.hidden.isFinite)
                XCTAssertTrue(motion.hidden >= 0 && motion.hidden <= motion.fullDistance, "hidden \(motion.hidden) outside 0...\(motion.fullDistance)")
            }
        }
    }

    /// An ease reaches its goal, from any place and speed toward it, within a second.
    func testAnEaseArrives() {
        property("ease arrives", cases: 500) { rng in
            var motion = ScrollChromeMotion()
            motion.place(CGFloat.random(in: 0...motion.fullDistance, using: &rng))
            let target: CGFloat = Bool.random(using: &rng) ? 0 : motion.fullDistance
            motion.carry(velocity: CGFloat.random(in: -3000...3000, using: &rng), toward: target)
            var arrived = false
            for _ in 0..<60 where !arrived {
                arrived = motion.settle(toward: target, dt: 1.0 / 60)
            }
            XCTAssertTrue(arrived)
            XCTAssertEqual(motion.hidden, target)
        }
    }

    /// A flick couples the bars to the content at 1 to 4 points per point, or not at all.
    func testFlickCouplingStaysInRange() {
        property("coupling", cases: 2000) { rng in
            let coupling = ScrollChromeMotion.flickCoupling(
                from: CGFloat.random(in: -10...150, using: &rng),
                to: CGFloat.random(in: -10...150, using: &rng),
                remaining: Int.random(in: 0..<20, using: &rng) == 0 ? .nan : CGFloat.random(in: -2000...2000, using: &rng)
            )
            XCTAssertTrue(coupling == 0 || (coupling >= 1 && coupling <= ScrollChromeMotion.largestFlickCoupling), "coupling \(coupling)")
        }
    }

    // MARK: Reading stats and exposure

    /// Every accepted step is counted once, as read or as skimmed; time never goes negative;
    /// timed characters never exceed read characters (deferred stats replay the same steps).
    func testReadingStatsAddUp() {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC")!
        property("stats", cases: 150) { rng in
            let stats = ReadingStats(fileURL: nil, calendar: calendar)
            var time = Date(timeIntervalSince1970: 1_800_000_000)
            var accepted = 0
            for _ in 0..<Int.random(in: 1...80, using: &rng) {
                time = time.addingTimeInterval(Double.random(in: 0...(Bool.random(using: &rng) ? 30 : 40_000), using: &rng))
                if Int.random(in: 0..<10, using: &rng) == 0 {
                    stats.pause()
                    continue
                }
                let characters = Int.random(in: -10...(ReadingStats.largestStep + 100), using: &rng)
                let read: Int? = Bool.random(using: &rng) ? nil : Int.random(in: -50...25_000, using: &rng)
                stats.record(characters: characters, readCharacters: read, at: time)
                if characters > 0 && characters <= ReadingStats.largestStep { accepted += characters }
            }
            let total = stats.days.reduce(0) { $0 + $1.characters + $1.skimmedCharacters }
            XCTAssertEqual(total, accepted)
            for day in stats.days {
                XCTAssertGreaterThanOrEqual(day.seconds, 0)
                XCTAssertGreaterThanOrEqual(day.characters, 0)
                XCTAssertGreaterThanOrEqual(day.skimmedCharacters, 0)
                XCTAssertLessThanOrEqual(day.timedCharacters, day.characters)
            }
            XCTAssertEqual(stats.days.map(\.day), stats.days.map(\.day).sorted())
            XCTAssertEqual(Set(stats.days.map(\.day)).count, stats.days.count, "A day is listed twice")
        }
    }

    /// A post's reading time never goes down while the clock goes forward.
    func testExposureTimeNeverGoesDown() {
        property("exposure", cases: 300) { rng in
            let exposure = ReadingExposure()
            let ids = ["a", "b", "c"]
            var time: TimeInterval = 100
            var last: [String: TimeInterval] = [:]
            for _ in 0..<80 {
                time += Double.random(in: 0...(Bool.random(using: &rng) ? 0.05 : 3), using: &rng)
                switch Int.random(in: 0..<3, using: &rng) {
                case 0: exposure.setVisible(Self.pick(ids, &rng), Bool.random(using: &rng), at: time)
                case 1: exposure.scrolled(to: CGFloat.random(in: 0...5000, using: &rng), at: time)
                default: break
                }
                for id in ids {
                    let seconds = exposure.seconds(of: id, at: time)
                    XCTAssertGreaterThanOrEqual(seconds, last[id] ?? 0, "Reading time went down")
                    XCTAssertLessThanOrEqual(seconds, time - 100 + 1e-9, "More reading time than time passed")
                    last[id] = seconds
                }
            }
        }
    }

    // MARK: Stored text

    /// The compressed text store gives back exactly the text it was given, for any range and
    /// across chunk ends, and each post's stored text is the post's text.
    func testTextStoreGivesBackTheText() throws {
        let root = try Fixtures.temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        try property("text store", cases: 30) { rng in
            var input = Self.paragraphs(&rng, maxCount: 30)
            if Bool.random(using: &rng) {
                // Long enough for several chunks.
                input += Fixtures.paragraphs(count: Int.random(in: 100...400, using: &rng), seed: Int.random(in: 1...999, using: &rng))
                input += Self.paragraphs(&rng, maxCount: 20)
            }
            let book = Segmenter.segment(input)
            let id = UUID()
            _ = try BookTextStore.write(text: book.normalizedText, paragraphStarts: book.paragraphs.map(\.charStart), bookID: id, in: root)
            let text = book.normalizedText as NSString
            XCTAssertEqual(BookTextStore.shared.fullText(bookID: id, root: root), book.normalizedText)
            for _ in 0..<40 {
                let a = Int.random(in: -3...(text.length + 3), using: &rng)
                let b = Int.random(in: -3...(text.length + 3), using: &rng)
                let (start, end) = (min(a, b), max(a, b))
                XCTAssertEqual(BookTextStore.shared.range(bookID: id, start: start, end: end, root: root), TextUtils.substring(text, from: start, to: end), "range \(start)..<\(end) of \(text.length)")
            }
            for draft in book.paragraphs + book.passages {
                XCTAssertEqual(BookTextStore.shared.text(bookID: id, style: draft.style, start: draft.charStart, end: draft.charEnd, root: root), draft.text)
            }
            BookTextStore.shared.forget(bookID: id, root: root)
        }
    }

    // MARK: EPUB paths and pictures

    /// A resolved path has no `.`, `..` or empty parts, never starts or ends with `/`, and
    /// resolving it again changes nothing.
    func testEPUBPathsResolveToCleanPaths() {
        let parts = ["a", "b", "OEBPS", "..", ".", "", "img.png", "x%20y", "%2E%2E", "ch1.xhtml"]
        property("epub path", cases: 2000) { rng in
            var href = (0..<Int.random(in: 0...6, using: &rng)).map { _ in Self.pick(parts, &rng) }.joined(separator: "/")
            if Int.random(in: 0..<5, using: &rng) == 0 { href = "/" + href }
            if Int.random(in: 0..<4, using: &rng) == 0 { href += Self.pick(["#p3", "?v=2", "#a/b"], &rng) }
            let base = (0..<Int.random(in: 0...3, using: &rng)).map { _ in Self.pick(["OEBPS", "Text", "a b"], &rng) }.joined(separator: "/")
            let resolved = EPUBPath.resolve(href, relativeTo: base)
            let components = resolved.split(separator: "/", omittingEmptySubsequences: false)
            if !resolved.isEmpty {
                XCTAssertFalse(components.contains { $0.isEmpty || $0 == "." || $0 == ".." }, "\(href) in \(base) gives \(resolved)")
            }
            XCTAssertEqual(EPUBPath.resolve(resolved.replacingOccurrences(of: " ", with: "%20"), relativeTo: ""), resolved)
            XCTAssertEqual(EPUBPath.resolve(EPUBPath.directory(of: resolved), relativeTo: ""), EPUBPath.directory(of: resolved))
        }
    }

    /// The decoration rule: symmetric; both sides 24 or more is always kept; a longest side
    /// under 24 is always left out; a kept picture shown larger is still kept.
    func testDecorationRuleIsConsistent() {
        property("decoration", cases: 5000) { rng in
            let width = Int.random(in: 0...(Bool.random(using: &rng) ? 60 : 3000), using: &rng)
            let height = Int.random(in: 0...(Bool.random(using: &rng) ? 60 : 3000), using: &rng)
            let dropped = BookImageStore.isDecoration(width: width, height: height)
            XCTAssertEqual(dropped, BookImageStore.isDecoration(width: height, height: width))
            if min(width, height) >= BookImageStore.smallestKeptSide { XCTAssertFalse(dropped, "\(width)×\(height)") }
            if max(width, height) < BookImageStore.smallestKeptSide { XCTAssertTrue(dropped, "\(width)×\(height)") }
            if !dropped { XCTAssertFalse(BookImageStore.isDecoration(width: width * 2, height: height * 2), "\(width)×\(height) doubled") }
        }
    }

    /// Embedded (`data:`) pictures give back their bytes, also when the base64 is wrapped in
    /// lines; other `data:` links give nothing.
    func testDataLinksRoundTrip() {
        property("data links", cases: 300) { rng in
            let bytes = Data((0..<Int.random(in: 1...300, using: &rng)).map { _ in UInt8.random(in: 0...255, using: &rng) })
            let wrapped = Bool.random(using: &rng)
            let body = bytes.base64EncodedString(options: wrapped ? [.lineLength76Characters, .endLineWithLineFeed] : [])
            let type = Self.pick(["image/png", "image/jpeg", "IMAGE/GIF", "image/svg+xml;charset=utf-8"], &rng)
            XCTAssertEqual(EPUBBookParser.dataURIBytes("data:\(type);base64,\(body)"), bytes)
            XCTAssertEqual(EPUBBookParser.dataURIBytes("DATA:\(type);BASE64,\(body)"), bytes)
            XCTAssertNil(EPUBBookParser.dataURIBytes("data:\(type),\(body)"))
            XCTAssertNil(EPUBBookParser.dataURIBytes("images/\(body.prefix(8)).png"))
        }
    }

    /// A picture in the reader is never wider than the page or its own size, never taller than
    /// one and a half times the page's width, and never empty (a 24 × 2000 picture was 0
    /// points wide).
    func testReaderPictureSizeBounds() {
        property("picture size", cases: 3000) { rng in
            let width = Int.random(in: 1...4000, using: &rng)
            let height = Int.random(in: 1...4000, using: &rng)
            guard !BookImageStore.isDecoration(width: width, height: height) else { return }
            let page = CGFloat.random(in: 100...1400, using: &rng)
            let entry = BookImageEntry(offset: 0, file: "0.png", width: width, height: height, alt: "")
            let size = ReaderDocument.pictureSize(entry, width: page)
            let available = min(page, CGFloat(width))
            XCTAssertLessThanOrEqual(size.width, available.rounded(.up) + 1, "\(width)×\(height) on \(page)")
            XCTAssertLessThanOrEqual(size.height, (page * 1.5).rounded(.up) + 1)
            if height <= width { XCTAssertGreaterThanOrEqual(size.width, available.rounded(.down) - 1, "A wide picture fills what it can") }
            XCTAssertGreaterThan(size.width, 0)
            XCTAssertGreaterThan(size.height, 0)
        }
    }

    // MARK: Chapter under the title

    /// One book mode's chapter line: the chapter that starts at or before the top post, and
    /// a place in it from 0 to 1 that only grows while the reader stays in that chapter.
    func testChapterPlaceRules() {
        let chapters = [
            ChapterEntry(title: "A", index: 0, charStart: 0),
            ChapterEntry(title: "B", index: 4, charStart: 100),
            ChapterEntry(title: "C", index: 9, charStart: 300),
        ]
        let place = ChapterPlace.at(offset: 150, chapters: chapters, total: 400, label: "B")
        XCTAssertEqual(place, ChapterPlace(title: "B", number: 2, count: 3, fraction: 0.25))
        XCTAssertEqual(place.progressText, "Chapter 2 of 3 \u{00B7} 25%")
        XCTAssertEqual(ChapterPlace.at(offset: 350, chapters: chapters, total: 400, label: "C").fraction, 0.5)
        let noTable = ChapterPlace.at(offset: 100, chapters: [], total: 400, label: "")
        XCTAssertNil(noTable.title)
        XCTAssertEqual(noTable.progressText, "25% of the book")

        property("chapter place", cases: 1000) { rng in
            var starts: [Int] = []
            var next = Int.random(in: 0...50, using: &rng)
            for _ in 0..<Int.random(in: 0...8, using: &rng) {
                starts.append(next)
                next += Int.random(in: 1...200, using: &rng)
            }
            let total = next + Int.random(in: 0...200, using: &rng)
            let table = starts.enumerated().map { ChapterEntry(title: "Chapter \($0.offset + 1)", index: $0.offset, charStart: $0.element) }
            var offset = 0
            var last: ChapterPlace?
            while offset < max(total, 1) {
                let place = ChapterPlace.at(offset: offset, chapters: table, total: total, label: "")
                XCTAssertTrue((0...1).contains(place.fraction), "fraction \(place.fraction)")
                let expected = table.lastIndex { $0.charStart <= offset }
                XCTAssertEqual(place.number, expected.map { $0 + 1 })
                if let last, last.number == place.number {
                    XCTAssertGreaterThanOrEqual(place.fraction, last.fraction, "The place went back within a chapter")
                }
                last = place
                offset += Int.random(in: 1...40, using: &rng)
            }
        }
    }

    // MARK: Text helpers and HTML

    /// One line: no line breaks or doubled spaces, no space at the ends, the same words, and
    /// the same result when done twice.
    func testSingleLineRules() {
        property("single line", cases: 1000) { rng in
            let text = Self.text(&rng)
            let line = TextUtils.singleLine(text)
            XCTAssertEqual(TextUtils.singleLine(line), line)
            XCTAssertFalse(line.unicodeScalars.contains { $0.properties.isWhitespace && $0 != " " })
            XCTAssertFalse(line.contains("  "))
            XCTAssertFalse(line.hasPrefix(" ") || line.hasSuffix(" "))
            XCTAssertEqual(TextUtils.wordCount(line), TextUtils.wordCount(text))
        }
    }

    /// Percent read is in 0...100 and never goes down as the reader moves forward.
    func testPercentIsBoundedAndMonotone() {
        property("percent", cases: 3000) { rng in
            let total = Int.random(in: -5...5_000_000, using: &rng)
            let a = Int.random(in: -10...max(10, total + 10), using: &rng)
            let b = a + Int.random(in: 0...1000, using: &rng)
            let pa = TextUtils.percent(a, of: total), pb = TextUtils.percent(b, of: total)
            XCTAssertTrue((0...100).contains(pa))
            XCTAssertLessThanOrEqual(pa, pb)
        }
    }

    /// The HTML reader never fails on broken markup, and the words of escaped plain text in a
    /// paragraph come out unchanged.
    func testHTMLExtractorKeepsTheWords() {
        let fragments = ["<p>", "</p>", "<div>", "</div>", "<br/>", "<b>", "</i>", "<", ">", "&amp;", "&#x41;", "&#99999999;", "&bogus;", "<!--", "-->", "<script>", "</script>", "<img src=\"a.png\">", "<![CDATA[", "]]>", "\"", "'", "<h2 class='x'>", "</h2>", "<p", "=", "&"]
        property("html", cases: 400) { rng in
            var markup = ""
            for _ in 0..<Int.random(in: 0...40, using: &rng) {
                markup += Bool.random(using: &rng) ? Self.pick(fragments, &rng) : Self.pick(Self.words, &rng) + " "
            }
            _ = HTMLTextExtractor.blocks(from: markup, images: Bool.random(using: &rng))

            let plain = Self.text(&rng, maxTokens: 30)
            guard TextUtils.hasLetterOrDigit(plain) else { return }
            let escaped = plain.replacingOccurrences(of: "&", with: "&amp;").replacingOccurrences(of: "<", with: "&lt;").replacingOccurrences(of: ">", with: "&gt;")
            let blocks = HTMLTextExtractor.blocks(from: "<html><body><p>\(escaped)</p></body></html>")
            let words = blocks.map(\.text).joined(separator: " ").split(whereSeparator: { $0.isWhitespace }).map(String.init)
            let expected = plain.split(whereSeparator: { $0.isWhitespace }).map(String.init)
            XCTAssertEqual(words, expected, "Words changed: \(plain.debugDescription)")
        }
    }
}
