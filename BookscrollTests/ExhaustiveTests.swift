import Foundation
import XCTest
@testable import Bookscroll

/// Bounded exhaustive checks: every input up to a small size, not a sample. Small inputs
/// hold most edge cases (empty, one item, a boundary exactly at a limit).
final class ExhaustiveTests: XCTestCase {
    /// Every list of up to 4 sentences, each with 0, 1, 40, 41, 90 or 131 words, ending a
    /// paragraph or not, with an image after or not, in chapter A or B (1.7 million lists).
    func testEveryShortSentenceListChunksByTheRules() {
        var kinds: [PassageChunker.Unit] = []
        for words in [0, 1, 40, 41, 90, 131] {
            for chapter in ["A", "B"] {
                kinds.append(.init(words: words, endsParagraph: false, chapter: chapter))
                kinds.append(.init(words: words, endsParagraph: true, chapter: chapter))
                kinds.append(.init(words: words, endsParagraph: true, chapter: chapter, imageFollows: true))
            }
        }
        var checked = 0
        var failure: String?
        var units: [PassageChunker.Unit] = []
        func visit() {
            guard failure == nil else { return }
            checked += 1
            if let broken = Self.chunkRuleBroken(units) {
                failure = "\(broken): \(units.map { "\($0.words)\($0.endsParagraph ? "¶" : "")\($0.imageFollows ? "+image" : "")\($0.chapter)" })"
                return
            }
            guard units.count < 4 else { return }
            for kind in kinds {
                units.append(kind)
                visit()
                units.removeLast()
            }
        }
        visit()
        XCTAssertNil(failure)
        XCTAssertEqual(checked, 1 + 36 + 36 * 36 + 36 * 36 * 36 + 36 * 36 * 36 * 36)
    }

    private static func chunkRuleBroken(_ units: [PassageChunker.Unit]) -> String? {
        let chunks = PassageChunker.chunk(units)
        if (chunks.first?.lowerBound ?? 0) != 0 || (chunks.last?.upperBound ?? 0) != units.count { return "Does not cover" }
        for (k, chunk) in chunks.enumerated() {
            if chunk.isEmpty { return "Empty chunk" }
            if k > 0 && chunks[k - 1].upperBound != chunk.lowerBound { return "Gap" }
            let members = units[chunk]
            if Set(members.map(\.chapter)).count != 1 { return "Crosses a chapter" }
            let words = members.reduce(0) { $0 + $1.words }
            if words > PassageChunker.maximumWords && chunk.count > 1 { return "Over 130 words" }
            var running = 0
            for i in chunk.dropLast() {
                running += units[i].words
                if units[i].imageFollows { return "Runs past an image" }
                if units[i].endsParagraph && running >= PassageChunker.minimumWordsAtParagraphEnd { return "Runs past a paragraph end" }
            }
        }
        return nil
    }

    /// Every text of up to 7 characters from "a", " ", "." and a line break, with limits 1 to 3:
    /// parts tile the text and keep to the limit.
    func testEveryShortTextSplitsByTheRules() {
        let alphabet: [Character] = ["a", " ", ".", "\n"]
        let splitter = SentenceSplitter()
        var texts = [""]
        for _ in 0...7 {
            for text in texts {
                for limit in 1...3 {
                    let parts = PostSplitter.parts(of: text, limit: limit, splitter: splitter)
                    let length = (text as NSString).length
                    let tiles = parts.first?.lowerBound == 0 && parts.last?.upperBound == length
                        && zip(parts, parts.dropFirst()).allSatisfy { $0.upperBound == $1.lowerBound }
                    XCTAssertTrue(tiles, "\(text.debugDescription) limit \(limit): \(parts)")
                    if TextUtils.wordCount(text) <= limit {
                        XCTAssertEqual(parts.count, 1, "\(text.debugDescription) limit \(limit)")
                    } else {
                        for part in parts {
                            let words = TextUtils.wordCount(TextUtils.substring(text as NSString, from: part.lowerBound, to: part.upperBound))
                            XCTAssertTrue((1...limit).contains(words), "\(text.debugDescription) limit \(limit): part \(part) has \(words) words")
                        }
                    }
                }
            }
            texts = texts.flatMap { text in alphabet.map { text + String($0) } }
        }
    }

    /// Every strictly increasing list of starts in 0..<10 that begins at 0, every offset.
    func testTheLocatorOnEveryShortList() {
        for mask in 0..<(1 << 9) {
            let starts = [0] + (1..<10).filter { mask & (1 << ($0 - 1)) != 0 }
            for offset in -1...11 {
                let expected = starts.lastIndex { $0 <= offset } ?? 0
                XCTAssertEqual(SegmentLocator.index(containing: offset, starts: starts), expected, "\(starts) at \(offset)")
            }
        }
    }

    /// Every picture size up to 400 × 400: the decoration rule as documented.
    func testTheDecorationRuleOnEverySmallSize() {
        for width in 0...400 {
            for height in 0...400 {
                let longest = max(width, height), shortest = min(width, height)
                let expected = longest < 24 || shortest < 8 || (shortest < 24 && longest >= shortest * 12)
                if BookImageStore.isDecoration(width: width, height: height) != expected {
                    XCTFail("\(width)×\(height)")
                    return
                }
            }
        }
    }
}
