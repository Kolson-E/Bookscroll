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
/// - `aside`: posts whose text a long session took out of memory; `asideShift`: the most a post
///   on screen moved in the second after that, in points, and `asideFrames` in how many frames
///   that was measured; `again`: posts built again from the library; `blank`: posts without text.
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
    private(set) var aside = 0
    private(set) var asideShift: CGFloat = 0
    private var again: Set<String> = []
    private(set) var blank = 0
    /// Frames in which `asideShift` was measured.
    private(set) var asideFrames = 0
    private var asideBefore: [String: CGRect] = [:]
    private var asideStart: CFTimeInterval = 0
    private var lastAsideShift: CGFloat = 0
    private var asideLog: [String] = []
    /// The feed's scroll view (`ScrollMotionView` sets it).
    weak var scrollView: UIScrollView?
    /// The last jumps: rows and lists built by then, and the place and height of each post before and after.
    private(set) var jumpLog: [String] = []

    static func rowBuilt() { if isRequested { shared.rows += 1 } }
    static func listBuilt() { if isRequested { shared.lists += 1 } }

    static func postReadAgain(_ id: String, isBlank: Bool) {
        guard isRequested else { return }
        shared.again.insert(id)
        if isBlank { shared.blank += 1 }
    }

    static func textSetAside(_ count: Int) {
        guard isRequested else { return }
        shared.aside += count
        // Where the posts on screen are now. `watchAside` follows them while the list is drawn again.
        let height = UIScreen.main.bounds.height
        shared.asideStart = CACurrentMediaTime()
        shared.asideBefore = shared.tops.filter { $0.value.maxY > 0 && $0.value.minY < height }
        shared.noteAside("start")
    }

    /// One second long, or until the reader touches the feed: from then on the posts move
    /// because the finger moves them.
    private func watchAside() {
        guard !asideBefore.isEmpty else { return }
        guard CACurrentMediaTime() - asideStart < 1 else { return endAside("end") }
        guard scrollView?.isTracking != true, scrollView?.isDragging != true else { return endAside("touch") }
        asideFrames += 1
        var most: CGFloat = 0
        for (id, frame) in asideBefore {
            // A post that is gone from the list moved at least by the screen.
            most = max(most, tops[id].map { abs($0.minY - frame.minY) } ?? UIScreen.main.bounds.height)
        }
        if abs(most - lastAsideShift) > 0.5 {
            lastAsideShift = most
            noteAside("moved\(Int(most))")
        }
        asideShift = max(asideShift, most)
    }

    private func endAside(_ reason: String) {
        noteAside(reason)
        asideBefore = [:]
        lastAsideShift = 0
    }

    /// What happened, when (ms after the text left), the scroll offset and the height of the list.
    private func noteAside(_ what: String) {
        let time = Int((CACurrentMediaTime() - asideStart) * 1000)
        let offset = Int(scrollView?.contentOffset.y ?? -1), height = Int(scrollView?.contentSize.height ?? -1)
        asideLog = (asideLog + ["\(what)@\(time):\(offset)/\(height)"]).suffix(12)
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
        watchAside()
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
        "frames=\(frames) jumps=\(jumps) largest=\(Int(largestJump)) gaps=\(gaps) longest=\(Int(longestGap * 1000)) rows=\(rows) lists=\(lists) aside=\(aside) asideShift=\(Int(asideShift.rounded())) again=\(again.count) blank=\(blank) asideFrames=\(asideFrames) asideLog=\(asideLog.joined(separator: ",")) log=\(jumpLog.joined(separator: ";"))"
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

    @inline(__always) static func setAside(_ count: Int) {
        #if DEBUG
        FeedProbe.textSetAside(count)
        #endif
    }

    @inline(__always) static func readAgain(_ id: String, isBlank: Bool) {
        #if DEBUG
        FeedProbe.postReadAgain(id, isBlank: isBlank)
        #endif
    }
}
