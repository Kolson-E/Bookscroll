# Bookscroll invariants

Each rule the code depends on, and how it is checked.

- **Z3**: proved for all inputs by `tools/formal/prove.py` (a model of the Swift logic).
- **Exhaustive**: every input up to a small size, in `BookscrollTests/ExhaustiveTests.swift`.
- **Property**: random inputs from a fixed seed, in `BookscrollTests/PropertyTests.swift`.

| # | Invariant | Where | Check | Result |
|---|-----------|-------|-------|--------|
| 1 | Paragraph and passage segments tile the normalized text (contiguous, in order, non-empty, cover it exactly) | `Segmenter` | Property | Holds |
| 2 | A post's text equals `BookTextStore.postText` of its range (feed and reader show the same words) | `Segmenter`, `BookTextStore` | Property | Holds. The old test helper used a stricter trim; fixed |
| 3 | Every post has a letter or digit | `Segmenter` | Property | Holds |
| 4 | No paragraph holds a blank line (the separator is unambiguous) | `Segmenter.clean` | Property | Holds |
| 5 | Each image is kept exactly once, at the end of a paragraph's text, in exactly one paragraph post and one passage post | `Segmenter` | Property | Holds |
| 6 | A passage never crosses a chapter, ends at an image, closes at a paragraph end at 40+ words | `PassageChunker` | Exhaustive (1.7 M lists), Property | Holds |
| 7 | A passage is at most 130 words unless it is one sentence | `PassageChunker` | Z3, Exhaustive, Property | Proved |
| 8 | Word-limit parts tile the post, each has 1 to `limit` words, a post within the limit stays whole | `PostSplitter` | Z3 (packing step), Exhaustive (all texts ≤ 7 chars), Property | Proved / holds |
| 9 | The segment search returns the last start at or before the offset | `SegmentLocator` | Z3 (loop invariant), Exhaustive | Proved |
| 10 | Mix never holds a post twice, never shows a finished, hidden or snoozed book, keeps a split paragraph's parts together and in order | `FeedEngine` | Property | Holds |
| 11 | Within a book the feed skips and repeats no text, starts where the reader stopped, and reaches the book's end | `FeedEngine` | Property | Holds |
| 12 | `loadMore(n)` adds `n` posts or reaches the end (the feed freeze) | `FeedEngine` | Property | Holds |
| 13 | Positions only move forward through `markShown` | `FeedEngine` | Property | Holds |
| 14 | A refresh never shows an already shown post | `FeedEngine` | Property | Holds |
| 15 | Deferred feed writes (the dwell-lag fix) see the same positions and leave the same library as immediate writes | `FeedViewModel` | Z3 (5 steps, any books and offsets) | Proved |
| 16 | The bars stay between shown and hidden | `ScrollChromeMotion` | Z3, Property | **Counterexample found, fixed**: a speed pointing away from a changed ease goal pushed them out (−256 pt). Proved after the fix |
| 17 | An ease never passes its goal and arrives | `ScrollChromeMotion.settle` | Z3, Property | Proved |
| 18 | Flick coupling is 0 or 1…4 | `ScrollChromeMotion` | Property | Holds |
| 19 | Each reading step counts its characters once (read + skimmed); timed ≤ read; no negative time | `ReadingStats` | Z3 (one step), Property (sequences) | Proved / holds |
| 20 | A post's reading time never goes down and never exceeds the time passed | `ReadingExposure` | Property | Holds |
| 21 | The compressed text store returns exactly the stored text for any range, across chunk ends | `BookTextStore` | Property | Holds |
| 22 | Resolved EPUB paths have no `.`, `..` or empty parts and are stable | `EPUBPath` | Property | Holds |
| 23 | The decoration rule is symmetric, keeps both-sides-≥24, keeps a kept picture at any larger whole scale | `BookImageStore.isDecoration` | Z3, Exhaustive (≤ 400 × 400) | Proved |
| 24 | `data:` pictures give back their bytes (also line-wrapped base64) | `EPUBBookParser.dataURIBytes` | Property | Holds |
| 25 | A reader picture is never wider than the page or its own size, never taller than 1.5 page widths, never empty | `ReaderDocument.pictureSize` | Property | **Two counterexamples found, fixed**: a 24 × 2000 picture was 0 pt wide; a 4000 × 24 picture was drawn out of shape |
| 26 | `singleLine` is idempotent and keeps the words; `percent` is in 0…100 and monotone | `TextUtils` | Property | Holds |
| 27 | The HTML reader never fails on broken markup and keeps the words of escaped text | `HTMLTextExtractor` | Property | Holds |
| 28 | A post whose text a long session took out of memory is equal to the one that was there once its text is read again, in every mode, and positions do not depend on it | `FeedEngine.setTextAside`, `whole` | Unit (`LongSessionTests`, 5 modes, with and without the word limit) | Holds |

Not modelled: SwiftUI and UIKit behaviour (tab bar touches, scroll physics), SwiftData
storage, and timing. The UI tests and the main-thread watchdog cover those.
