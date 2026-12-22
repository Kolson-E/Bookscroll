import SwiftUI
import UIKit

#if DEBUG

/// UI tests: measures how smoothly the feed's posts move on screen. Started with the
/// `-UITestFeedProbe` launch argument; the tests read it from the hidden `debug.feedProbe`
/// element. Compiled into debug builds only.
///
/// - `jumps`: frames in which posts on screen moved by different amounts, so one of them grew
///   or shrank under the reader's eyes. In a plain scroll every post moves by the same amount.
/// - `gaps`: frames that came late while the feed moved.
/// - `dropped`: posts a long session took off the top of the list; `dropShift`: the most a post
///   on screen moved when that happened, in points; `restored`: posts put back.
/// - `rows`, `lists`: how many times a post row and the feed's list were built again.
@MainActor
final class FeedProbe {
    static let argument = "-UITestFeedProbe"
    nonisolated static let isRequested = ProcessInfo.processInfo.arguments.contains(argument)
    static let shared = FeedProbe()

    private var tops: [String: CGRect] = [:]
    private var lastTops: [String: CGRect] = [:]
    private var link: CADisplayLink?
    private var lastTimestamp: CFTimeInterval = 0
    private(set) var frames = 0
    private(set) var jumps = 0
    private(set) var largestJump: CGFloat = 0
    private(set) var gaps = 0
    private(set) var longestGap: CFTimeInterval = 0
    private(set) var rows = 0
    private(set) var lists = 0
    private(set) var dropped = 0
    private(set) var dropShift: CGFloat = 0
    private(set) var restored = 0
    /// Frames in which `dropShift` was measured.
    private(set) var dropFrames = 0
    private var dropBefore: [String: CGRect] = [:]
    private var dropStart: CFTimeInterval = 0
    private var lastDropShift: CGFloat = 0
    private var dropLog: [String] = []
    /// The feed's scroll view (`ScrollMotionView` sets it).
    weak var scrollView: UIScrollView?
    /// The last jumps: rows and lists built by then, and the place and height of each post before and after.
    private(set) var jumpLog: [String] = []

    static func rowBuilt() { if isRequested { shared.rows += 1 } }
    static func listBuilt() { if isRequested { shared.lists += 1 } }

    static func postsRestored(_ count: Int) { if isRequested { shared.restored += count } }

    static func postsDropped(_ count: Int) {
        guard isRequested else { return }
        shared.dropped += count
        // Where the posts on screen are now. `watchDrop` follows them while the shorter list is drawn.
        let height = UIScreen.main.bounds.height
        shared.dropStart = CACurrentMediaTime()
        shared.dropBefore = shared.tops.filter { $0.value.maxY > 0 && $0.value.minY < height }
        shared.noteDrop("start")
    }

    /// One second long, or until the reader touches the feed: from then on the posts move
    /// because the finger moves them.
    private func watchDrop() {
        guard !dropBefore.isEmpty else { return }
        guard CACurrentMediaTime() - dropStart < 1 else { return endDrop("end") }
        guard scrollView?.isTracking != true, scrollView?.isDragging != true else { return endDrop("touch") }
        dropFrames += 1
        var most: CGFloat = 0
        for (id, frame) in dropBefore {
            // A post that is gone from the list moved at least by the screen.
            most = max(most, tops[id].map { abs($0.minY - frame.minY) } ?? UIScreen.main.bounds.height)
        }
        if abs(most - lastDropShift) > 0.5 {
            lastDropShift = most
            noteDrop("moved\(Int(most))")
        }
        dropShift = max(dropShift, most)
    }

    private func endDrop(_ reason: String) {
        noteDrop(reason)
        dropBefore = [:]
        lastDropShift = 0
    }

    /// What happened, when (ms after the drop), the scroll offset and the height of the list.
    private func noteDrop(_ what: String) {
        let time = Int((CACurrentMediaTime() - dropStart) * 1000)
        let offset = Int(scrollView?.contentOffset.y ?? -1), height = Int(scrollView?.contentSize.height ?? -1)
        dropLog = (dropLog + ["\(what)@\(time):\(offset)/\(height)"]).suffix(12)
    }

    func place(_ id: String, _ frame: CGRect) {
        tops[id] = frame
        guard link == nil else { return }
        let link = CADisplayLink(target: self, selector: #selector(frame(_:)))
        link.add(to: .main, forMode: .common)
        self.link = link
    }

    func remove(_ id: String) {
        tops[id] = nil
        lastTops[id] = nil
    }

    @objc private func frame(_ link: CADisplayLink) {
        watchDrop()
        let height = UIScreen.main.bounds.height
        var shifts: [CGFloat] = []
        var moved: [String] = []
        for (id, now) in tops {
            guard let before = lastTops[id], before.maxY > 0, before.minY < height, now.maxY > 0, now.minY < height else { continue }
            shifts.append(now.minY - before.minY)
            moved.append("\(id.split(separator: "|").last ?? ""):\(Int(before.minY))>\(Int(now.minY))h\(Int(before.height))>\(Int(now.height))")
        }
        lastTops = tops
        let interval = link.timestamp - lastTimestamp
        lastTimestamp = link.timestamp
        guard let least = shifts.min(), let most = shifts.max(), max(abs(least), abs(most)) > 0.5 else { return }
        frames += 1
        if most - least > 1 {
            jumps += 1
            jumpLog = (jumpLog + ["\(rows)/\(lists)[" + moved.sorted().joined(separator: ",") + "]"]).suffix(6)
            largestJump = max(largestJump, most - least)
        }
        if interval > link.duration * 1.5 {
            gaps += 1
            longestGap = max(longestGap, interval)
        }
    }

    var report: String {
        "frames=\(frames) jumps=\(jumps) largest=\(Int(largestJump)) gaps=\(gaps) longest=\(Int(longestGap * 1000)) rows=\(rows) lists=\(lists) dropped=\(dropped) dropShift=\(Int(dropShift.rounded())) restored=\(restored) dropFrames=\(dropFrames) dropLog=\(dropLog.joined(separator: ",")) log=\(jumpLog.joined(separator: ";"))"
    }
}

/// The hidden element the UI tests read. Its value is read when asked, so nothing redraws.
private struct FeedProbeReadout: UIViewRepresentable {
    final class ReadoutView: UIView {
        override var isAccessibilityElement: Bool { get { true } set {} }
        override var accessibilityIdentifier: String? { get { "debug.feedProbe" } set {} }
        override var accessibilityLabel: String? { get { "Feed probe" } set {} }
        override var accessibilityValue: String? { get { FeedProbe.shared.report } set {} }
    }

    func makeUIView(context: Context) -> ReadoutView {
        let view = ReadoutView()
        view.backgroundColor = .clear
        view.isUserInteractionEnabled = false
        return view
    }

    func updateUIView(_ uiView: ReadoutView, context: Context) {}
}
#endif

extension View {
    /// Debug builds with `-UITestFeedProbe`: adds the probe's hidden readout. Otherwise nothing.
    @ViewBuilder
    func feedProbeReadout() -> some View {
        #if DEBUG
        if FeedProbe.isRequested {
            overlay(alignment: .topLeading) { FeedProbeReadout().frame(width: 2, height: 2) }
        } else {
            self
        }
        #else
        self
        #endif
    }

    /// Debug builds with `-UITestFeedProbe`: tells the probe where this post is on screen.
    @ViewBuilder
    func feedProbed(_ id: String) -> some View {
        #if DEBUG
        if FeedProbe.isRequested {
            background {
                GeometryReader { proxy in
                    let frame = proxy.frame(in: .global)
                    Color.clear
                        .onAppear { FeedProbe.shared.place(id, frame) }
                        .onChange(of: frame) { _, frame in FeedProbe.shared.place(id, frame) }
                        .onDisappear { FeedProbe.shared.remove(id) }
                }
                .accessibilityHidden(true)
            }
        } else {
            self
        }
        #else
        self
        #endif
    }
}

/// Counts a rebuild for the probe (debug builds with `-UITestFeedProbe`).
@MainActor
enum FeedBuildCount {
    @inline(__always) static func row() {
        #if DEBUG
        FeedProbe.rowBuilt()
        #endif
    }

    @inline(__always) static func list() {
        #if DEBUG
        FeedProbe.listBuilt()
        #endif
    }

    @inline(__always) static func dropped(_ count: Int) {
        #if DEBUG
        FeedProbe.postsDropped(count)
        #endif
    }

    @inline(__always) static func restored(_ count: Int) {
        #if DEBUG
        FeedProbe.postsRestored(count)
        #endif
    }
}
