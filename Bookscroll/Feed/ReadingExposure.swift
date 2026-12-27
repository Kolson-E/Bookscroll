import SwiftUI
import UIKit

/// How long each post has been on screen while the feed was still or moving slowly: the time
/// someone could have spent reading it. A post counts as read when that time is long enough to
/// read it at `fastestReadingWordsPerMinute`; a post that went by faster was skimmed, and adds
/// neither words nor time to the reading stats.
///
/// Times are seconds on one monotonic clock (`CACurrentMediaTime` in the app).
@MainActor
final class ReadingExposure {
    /// Faster than this, a post was skimmed. Typical silent reading is about 240 to 260 words
    /// a minute, and understanding falls clearly above 500 to 600.
    static let fastestReadingWordsPerMinute: Double = 800
    /// Text that moves faster than this (points a second, about 10 lines) cannot be read: the
    /// time does not count.
    static let readableScrollSpeed: Double = 300
    /// After the last movement, the feed counts as still after this long.
    static let stillAfter: TimeInterval = 0.1

    /// Seconds a post of `characters` must be on screen to count as read.
    nonisolated static func minimumSeconds(characters: Int) -> TimeInterval {
        Double(max(0, characters)) / (fastestReadingWordsPerMinute * ReadingStats.charactersPerWord) * 60
    }

    private var visible: Set<String> = []
    private var seconds: [String: TimeInterval] = [:]
    private var lastTime: TimeInterval?
    /// Speed of the last movement, in points a second.
    private var speed: Double = 0
    private var lastMove: TimeInterval = -.infinity
    private var lastOffset: CGFloat?
    private var lastOffsetTime: TimeInterval?
    private var isCovered = false

    /// Another tab, or another app, covers the feed: the time does not count until it is back.
    func setCovered(_ covered: Bool, at time: TimeInterval) {
        advance(to: time)
        isCovered = covered
    }

    /// A post came on screen or went off it.
    func setVisible(_ id: String, _ isVisible: Bool, at time: TimeInterval) {
        advance(to: time)
        if isVisible { visible.insert(id) } else { visible.remove(id) }
    }

    /// The feed's scroll position is now `offset` (points).
    func scrolled(to offset: CGFloat, at time: TimeInterval) {
        advance(to: time)
        defer {
            lastOffset = offset
            lastOffsetTime = time
        }
        guard let lastOffset, let lastOffsetTime, offset != lastOffset else { return }
        let interval = time - lastOffsetTime
        speed = interval > 0 ? Double(abs(offset - lastOffset)) / interval : .infinity
        lastMove = time
    }

    /// Seconds `id` has been on screen while the feed was still or slow, up to `time`.
    func seconds(of id: String, at time: TimeInterval) -> TimeInterval {
        advance(to: time)
        return seconds[id] ?? 0
    }

    /// True when `id`, with `characters` of text, was on screen long enough to read.
    func wasRead(_ id: String, characters: Int, at time: TimeInterval) -> Bool {
        seconds(of: id, at: time) >= Self.minimumSeconds(characters: characters)
    }

    /// Posts the reader has moved past: their times are no longer needed.
    func forget(_ ids: some Sequence<String>) {
        for id in ids { seconds[id] = nil }
    }

    /// A new feed: nothing has been on screen yet.
    func reset() {
        visible = []
        seconds = [:]
        lastTime = nil
        speed = 0
        lastMove = -.infinity
        lastOffset = nil
        lastOffsetTime = nil
    }

    private func advance(to time: TimeInterval) {
        defer { lastTime = max(lastTime ?? time, time) }
        guard !isCovered, let lastTime, time > lastTime, !visible.isEmpty else { return }
        // Fast movement: only the time after it stopped counts.
        let start = speed <= Self.readableScrollSpeed ? lastTime : max(lastTime, lastMove + Self.stillAfter)
        let still = time - start
        guard still > 0 else { return }
        for id in visible { seconds[id, default: 0] += still }
    }
}

extension ReadingExposure {
    /// True when enough of a post is inside the scroll view to read: half of it, or 60 points of
    /// a tall one. Without a scroll view the post counts as shown.
    static func isVisible(_ proxy: GeometryProxy) -> Bool {
        guard let viewport = proxy.bounds(of: .scrollView) else { return true }
        let shown = CGRect(origin: .zero, size: proxy.size).intersection(viewport)
        guard !shown.isNull, proxy.size.height > 0 else { return false }
        return shown.height >= min(60, proxy.size.height / 2)
    }
}

/// Reports the feed's scroll position as it changes, for `ReadingExposure`. Always on, also
/// with VoiceOver and when the bars do not hide.
struct ScrollMotionObserver: UIViewRepresentable {
    let onOffset: (CGFloat) -> Void

    func makeUIView(context: Context) -> ScrollMotionView {
        let view = ScrollMotionView()
        view.isUserInteractionEnabled = false
        return view
    }

    func updateUIView(_ view: ScrollMotionView, context: Context) {
        view.onOffset = onOffset
        view.attach()
    }
}

final class ScrollMotionView: UIView {
    var onOffset: ((CGFloat) -> Void)?
    private weak var scrollView: UIScrollView?
    private var observation: NSKeyValueObservation?

    override func didMoveToSuperview() {
        super.didMoveToSuperview()
        attach()
    }

    override func didMoveToWindow() {
        super.didMoveToWindow()
        attach()
    }

    func attach() {
        var candidate = superview
        while let view = candidate, !(view is UIScrollView) { candidate = view.superview }
        guard let found = candidate as? UIScrollView, found !== scrollView else { return }
        scrollView = found
        #if DEBUG
        if FeedProbe.isRequested { FeedProbe.shared.scrollView = found }
        #endif
        observation = found.observe(\.contentOffset, options: [.new]) { [weak self] _, change in
            guard let offset = change.newValue?.y else { return }
            MainActor.assumeIsolated { self?.onOffset?(offset) }
        }
    }
}
