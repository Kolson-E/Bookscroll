import QuartzCore
import SwiftUI
import UIKit

// X-style bars for the feed. While you read down, the navigation bar slides up (and fades) and
// the tab bar slides down, point for point with the content: they never move faster or slower
// than your finger. Scrolling up brings them back the same way. When a scroll stops part-way,
// the bars ease to the nearer end on a spring that starts from rest. At the top of the feed
// they always show. Scrolls the app makes itself (new posts above, Jump to) and sudden layout
// jumps of the feed do not move them.
//
// One motion, like sliding on ice: a flick decides where the bars go (down the feed: away; up:
// back), and while the content glides to a stop the bars move with it, a little faster when
// needed, so that they arrive at their end just as the content stops. Nothing moves again
// after the content has stopped.

/// The motion of the bars, with no UIKit in it, so tests can drive it.
struct ScrollChromeMotion: Equatable, Sendable {
    /// How far the navigation bar moves to hide: its height.
    private(set) var navigationDistance: CGFloat
    /// How far the tab bar moves to hide: its height and room for its shadow.
    private(set) var tabDistance: CGFloat
    /// How far the bars have moved away, in points: 0 is shown, `fullDistance` is hidden.
    /// Scrolling changes it point for point.
    private(set) var hidden: CGFloat = 0
    /// The speed of the ease, in points per second (0 when the content moves the bars).
    private(set) var settleVelocity: CGFloat = 0

    /// A larger change of the scroll position in one frame is a jump, not scrolling.
    static let largestStep: CGFloat = 250
    /// The ease to the nearer end is a critically damped spring with this rate (per second):
    /// it starts from rest, so the bars do not pop into motion when the content stops, speeds
    /// up smoothly, never overshoots, and settles in about 0.3 seconds.
    static let settleRate: Double = 20
    /// During a flick the bars move at most this many points per point of content.
    static let largestFlickCoupling: CGFloat = 4
    /// A flick brings the bars to their end when the content has this much glide left: the
    /// last points of a glide are too slow to carry them, and nothing should move after it.
    static let flickArrivalMargin: CGFloat = 6
    /// Room under the tab bar for its shadow, so nothing of it shows when it is hidden.
    static let tabShadowRoom: CGFloat = 16

    init(navigationDistance: CGFloat = 44, tabDistance: CGFloat = 83 + ScrollChromeMotion.tabShadowRoom) {
        self.navigationDistance = max(0, navigationDistance)
        self.tabDistance = max(0, tabDistance)
    }

    var fullDistance: CGFloat { max(navigationDistance, tabDistance, 1) }
    var navigationOffset: CGFloat { min(hidden, navigationDistance) }
    var tabOffset: CGFloat { min(hidden, tabDistance) }
    var navigationAlpha: CGFloat { navigationDistance > 0 ? 1 - navigationOffset / navigationDistance : 1 }
    var isHidden: Bool { hidden >= fullDistance - 0.5 }
    var isShown: Bool { hidden <= 0.5 }

    /// New bar sizes (first layout, rotation, text size). Hidden bars stay hidden.
    mutating func setDistances(navigation: CGFloat, tab: CGFloat) {
        let wasHidden = isHidden && hidden > 0
        navigationDistance = max(0, navigation)
        tabDistance = max(0, tab)
        hidden = wasHidden ? fullDistance : min(hidden, fullDistance)
    }

    /// The content moved by `delta` points under the finger, or while it slows down after a
    /// flick (positive: reading down). Returns false for a jump, which does not count.
    @discardableResult
    mutating func scroll(by delta: CGFloat) -> Bool {
        guard delta.isFinite, abs(delta) <= Self.largestStep else { return false }
        hidden = min(fullDistance, max(0, hidden + delta))
        settleVelocity = 0
        return true
    }

    /// The bars move by `delta` points (a flick guiding them to an end). Unlike `scroll(by:)`,
    /// a large step is not a jump: the caller has checked the content's own step.
    mutating func guide(by delta: CGFloat) {
        guard delta.isFinite else { return }
        hidden = min(fullDistance, max(0, hidden + delta))
        settleVelocity = 0
    }

    /// Starts the ease at the speed the bars already had (points per second), so that a bar
    /// moving under the finger goes on moving instead of stopping and starting again.
    mutating func carry(velocity: CGFloat, toward target: CGFloat) {
        let goal = min(fullDistance, max(0, target))
        let towardGoal = (goal - hidden) * velocity > 0
        settleVelocity = towardGoal && velocity.isFinite ? velocity : 0
    }

    /// How many points the bars move per point of content during a flick, so that they reach
    /// `target` as the content stops. `remaining` is the content's movement still to come,
    /// this frame's step included (signed like the content's movement). The bars arrive
    /// `flickArrivalMargin` early. 0 when the bars are there or the target is the other way;
    /// at least 1 (the content carries them there anyway) and at most `largestFlickCoupling`.
    static func flickCoupling(from hidden: CGFloat, to target: CGFloat, remaining: CGFloat) -> CGFloat {
        let needed = target - hidden
        guard abs(needed) > 0.5, remaining.isFinite, remaining != 0, (needed > 0) == (remaining > 0) else { return 0 }
        let usable = abs(remaining) - flickArrivalMargin
        guard usable > 0.5 else { return largestFlickCoupling }
        return min(max(abs(needed) / usable, 1), largestFlickCoupling)
    }

    /// Where a flick sends the bars: away when it goes down the feed, back when it goes up,
    /// and always back when it will stop near the top.
    func flickTarget(contentVelocity: CGFloat, endsFromTop: CGFloat) -> CGFloat? {
        guard contentVelocity.isFinite, abs(contentVelocity) >= 1 else { return nil }
        if endsFromTop < fullDistance || contentVelocity < 0 { return 0 }
        return fullDistance
    }

    /// Distance the content still glides at `velocity` (points per second) with UIScrollView's
    /// deceleration `rate` (the share of the speed kept each millisecond).
    static func glideDistance(velocity: CGFloat, rate: CGFloat) -> CGFloat {
        guard velocity.isFinite, rate > 0, rate < 1 else { return 0 }
        return velocity / 1000 * rate / (1 - rate)
    }

    /// Where the bars rest when a scroll stops: the nearer end, and always shown near the top.
    func restingPoint(distanceFromTop: CGFloat) -> CGFloat {
        if isShown || distanceFromTop < fullDistance { return 0 }
        if isHidden { return fullDistance }
        return hidden < fullDistance / 2 ? 0 : fullDistance
    }

    /// Moves `dt` seconds of the ease toward `target`. Returns true when the bars are there.
    @discardableResult
    mutating func settle(toward target: CGFloat, dt: Double) -> Bool {
        let goal = min(fullDistance, max(0, target))
        let distance = Double(hidden - goal)
        if abs(distance) <= 0.5 {
            hidden = goal
            settleVelocity = 0
            return true
        }
        // The spring's exact motion over `dt`, so the frame rate does not change the path.
        let time = dt.isFinite ? min(max(dt, 0), 0.1) : 0
        let rate = Self.settleRate
        // A speed away from the goal (the target changed during an ease) would carry the bars
        // past their end; the ease starts again from rest instead.
        let velocity = Double(settleVelocity) * distance > 0 ? 0 : Double(settleVelocity)
        let c = velocity + rate * distance
        let decay = exp(-rate * time)
        var next = (distance + c * time) * decay
        var nextVelocity = (c - rate * (distance + c * time)) * decay
        if next * distance < 0 {
            // Never past the end.
            next = 0
            nextVelocity = 0
        }
        hidden = goal + CGFloat(next)
        settleVelocity = CGFloat(nextVelocity)
        if abs(next) <= 0.5 {
            hidden = goal
            settleVelocity = 0
            return true
        }
        return false
    }

    /// Puts the bars at `value` points (tests, and showing them when the feed goes away).
    mutating func place(_ value: CGFloat) {
        hidden = value.isFinite ? min(fullDistance, max(0, value)) : 0
        settleVelocity = 0
    }
}

/// What the bars did, for the UI tests: the app checks itself while the tests scroll.
struct ScrollChromeTrace: Equatable, Sendable {
    /// Frames that moved the bars.
    var frames = 0
    /// Frames where the tab bar moved more than the content did.
    var fasterThanContent = 0
    /// The fastest the tab bar moved while easing to an end, in points per second.
    var fastestEase: CGFloat = 0
    /// Times the bars rested shown but the tab bar was not back in its place.
    var notBackInPlace = 0
    /// Times the bars came to rest hidden, and shown.
    var restsHidden = 0
    var restsShown = 0
    /// Where the tab bar rests now: 0 shown, 1 hidden, 0.5 part-way.
    var restState: Double = 0
    /// How far the tab bar's content is moved down now, in points.
    var restOffset: CGFloat = 0
    /// 1 when the tab bar takes taps now.
    var restTaps = 1
    /// Diagnostics: tab bars in the window, whether the bar moved is the screen's bar, and
    /// whether a tap on the bar reaches it.
    var tabBarsInWindow = 0
    var isScreensTabBar = 1
    var tapReachesTabBar = 1
    var tabBarsSeen = 0
    /// Diagnostics: touches that reached the tab bar, and the selected tab (-1: unknown).
    var touchesOnTabBar = 0
    var selectedTab = -1
    /// Diagnostics: what a tap on the tab bar's second button hits: 1 an enabled control,
    /// 0 a disabled control, -1 no control. And the number of enabled tab items.
    var tapHitsControl = -1
    var enabledItems = 0
    /// Diagnostics: the views a tap on the tab bar's second button goes through, from the
    /// view hit up to the tab bar, as Class:takesTouches.
    var hitPath = "-"
    /// Diagnostics: attaches and detaches, the finger's movement in the last pan and how far it
    /// moved the bars, and the distance from the top at the last rest.
    var attaches = 0
    var detaches = 0
    var lastPan: CGFloat = 0
    var lastPanMoved: CGFloat = 0
    var restFromTop: CGFloat = 0
    /// Diagnostics: how far the content moved by layout (not the reader), and by flicks.
    var layoutMoved: CGFloat = 0
    var flickMoved: CGFloat = 0
    /// Frames of a flick in which the feed laid out posts but the content moved smoothly, so
    /// the bars moved with it (they used to stop for that frame).
    var layoutFramesKept = 0
    /// Frames of the bars' ease, and the frames among them that came late: more than one and a
    /// half frame intervals after the one before (a hitch the eye sees as a stutter).
    var easeFrames = 0
    var droppedFrames = 0
    /// Counts reports across all feeds, so the UI tests read the newest one when SwiftUI
    /// keeps an old feed's report on screen for a moment.
    var sequence = 0

    var summary: String {
        String(
            format: "frames=%d faster=%d ease=%.0f notBack=%d hidden=%d shown=%d state=%.1f offset=%.1f taps=%d bars=%d same=%d hit=%d seen=%d touches=%d tab=%d control=%d items=%d att=%d det=%d pan=%.0f panMoved=%.0f fromTop=%.0f layout=%.0f flick=%.0f kept=%d easeFrames=%d drops=%d seq=%d path=%@",
            frames, fasterThanContent, Double(fastestEase), notBackInPlace, restsHidden, restsShown,
            restState, Double(restOffset), restTaps, tabBarsInWindow, isScreensTabBar, tapReachesTabBar, tabBarsSeen,
            touchesOnTabBar, selectedTab, tapHitsControl, enabledItems,
            attaches, detaches, Double(lastPan), Double(lastPanMoved), Double(restFromTop), Double(layoutMoved), Double(flickMoved), layoutFramesKept, easeFrames, droppedFrames, sequence, hitPath
        )
    }
}

/// Put it inside the scroll view's content; it finds the scroll view and the bars in UIKit.
@MainActor
struct ScrollChromeObserver: UIViewRepresentable {
    /// Off: the bars stay in place (VoiceOver, UI tests).
    var isEnabled: Bool
    /// The scroll view is drawn upside down (Settings › "Scroll up to read on").
    var isFlipped = false
    /// UI tests only: the trace each time the bars come to rest.
    var onTrace: ((String) -> Void)?

    func makeUIView(context: Context) -> ScrollChromeView {
        ScrollChromeView()
    }

    func updateUIView(_ view: ScrollChromeView, context: Context) {
        view.onTrace = onTrace
        view.followScrollViewChange()
        view.isFlipped = isFlipped
        view.isEnabled = isEnabled
    }

    static func dismantleUIView(_ view: ScrollChromeView, coordinator: ()) {
        view.detach()
    }
}

@MainActor
final class ScrollChromeView: UIView {
    var isEnabled = true {
        didSet {
            guard isEnabled != oldValue, !isEnabled else { return }
            stopEasing()
            motion.place(0)
            apply(input: nil)
        }
    }

    /// The scroll view is drawn upside down: a finger that moves down moves the content on, as
    /// one that moves up does in a plain feed.
    var isFlipped = false

    var onTrace: ((String) -> Void)?

    private(set) var motion = ScrollChromeMotion()
    private var trace = ScrollChromeTrace()
    private var seenTabBars: Set<ObjectIdentifier> = []
    private static var reportCount = 0

    private weak var scrollView: UIScrollView?
    private weak var navigationBar: UINavigationBar?
    private weak var tabBar: UITabBar?
    private weak var tabBarController: UITabBarController?
    /// UI tests only: counts the touches that reach the tab bar, without taking them.
    private var touchCounter: UILongPressGestureRecognizer?
    private let touchCounterDelegate = SimultaneousGestureDelegate()
    private var offsetObservation: NSKeyValueObservation?
    /// The content size at the last scroll position change: a change means the feed laid out
    /// posts, and that frame's movement is not the reader's.
    private var lastContentSize: CGSize = .zero
    /// The finger's position at the last pan update, in window points.
    private var lastFingerY: CGFloat = 0
    /// The content's last movement in one frame or touch event (finger or flick).
    private var lastStep: CGFloat = 0
    /// Where the current flick takes the bars (nil when no flick guides them).
    private var flickTarget: CGFloat?
    /// When the scroll position last changed, for the content's speed during a flick.
    private var lastOffsetTime: CFTimeInterval = 0
    private var easeLink: CADisplayLink?
    private var easeTarget: CGFloat = 0
    private var restWork: DispatchWorkItem?
    /// Covers the status bar while the navigation bar is away, so posts do not show under
    /// the clock. The navigation bar slides under it.
    private var statusStrip: UIView?
    /// Over the tab bar while it is away: takes the touches there and gives them to the feed,
    /// so a tap where the bar was reaches the post under it, not a tab. The tab bar itself
    /// always takes touches: on iOS 26, parts of the tab bar that UIKit rebuilds while it
    /// refuses touches (after a full-screen picture, a sheet, a change of light or dark mode)
    /// go on refusing them for good, and the tabs stop working until the app is quit.
    private var touchShield: TouchShieldView?
    /// The bars' state as last applied, so only changes touch UIKit.
    private var appliedHidden: Bool?
    private var appliedStrip: Bool?

    private static let restDelay: TimeInterval = 0.08

    override init(frame: CGRect) {
        super.init(frame: frame)
        isUserInteractionEnabled = false
        isAccessibilityElement = false
        accessibilityElementsHidden = true
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not used")
    }

    /// The feed is about to leave the window (another tab, a full-screen picture over it, the
    /// app going away): the bars come back first, while they are still in the window. A tab
    /// bar taken out of the window while moved away stops selecting tabs on iOS 26.
    override func willMove(toWindow newWindow: UIWindow?) {
        super.willMove(toWindow: newWindow)
        guard newWindow == nil, scrollView != nil else { return }
        restWork?.cancel()
        restWork = nil
        stopEasing()
        motion.place(0)
        apply(input: nil)
        for bar in [navigationBar as UIView?, tabBar as UIView?].compactMap({ $0 }) { Self.reset(bar) }
    }

    override func didMoveToWindow() {
        super.didMoveToWindow()
        if window == nil {
            // Another tab, or the feed went away: the shared tab bar must come back.
            detach()
        } else {
            attach()
        }
    }

    override func didMoveToSuperview() {
        super.didMoveToSuperview()
        followScrollViewChange()
    }

    /// SwiftUI can move the feed's content into a new scroll view without the window
    /// changing: the bars then follow the new one.
    func followScrollViewChange() {
        guard window != nil, let current = scrollView, enclosingScrollView() !== current else { return }
        detach()
        attach()
    }

    private func enclosingScrollView() -> UIScrollView? {
        var candidate = superview
        while let view = candidate, !(view is UIScrollView) { candidate = view.superview }
        return candidate as? UIScrollView
    }

    // MARK: Attach

    private func attach() {
        guard scrollView == nil, let found = enclosingScrollView() else { return }
        scrollView = found
        lastContentSize = found.contentSize
        trace.attaches += 1
        found.panGestureRecognizer.addTarget(self, action: #selector(panChanged(_:)))
        NotificationCenter.default.addObserver(self, selector: #selector(appBecameActive), name: UIApplication.didBecomeActiveNotification, object: nil)
        NotificationCenter.default.addObserver(self, selector: #selector(appWillResignActive), name: UIApplication.willResignActiveNotification, object: nil)
        offsetObservation = found.observe(\.contentOffset, options: [.old, .new]) { [weak self] _, change in
            guard let old = change.oldValue?.y, let new = change.newValue?.y else { return }
            MainActor.assumeIsolated { self?.offsetChanged(from: old, to: new) }
        }
    }

    func detach() {
        if scrollView != nil { trace.detaches += 1 }
        restWork?.cancel()
        restWork = nil
        stopEasing()
        motion.place(0)
        apply(input: nil)
        offsetObservation?.invalidate()
        offsetObservation = nil
        scrollView?.panGestureRecognizer.removeTarget(self, action: #selector(panChanged(_:)))
        NotificationCenter.default.removeObserver(self, name: UIApplication.didBecomeActiveNotification, object: nil)
        NotificationCenter.default.removeObserver(self, name: UIApplication.willResignActiveNotification, object: nil)
        if let counter = touchCounter { counter.view?.removeGestureRecognizer(counter) }
        touchCounter = nil
        let hadBars = navigationBar != nil || tabBar != nil
        for bar in [navigationBar as UIView?, tabBar as UIView?].compactMap({ $0 }) { Self.reset(bar) }
        if hadBars { report() }
        scrollView = nil
        touchShield?.removeFromSuperview()
        touchShield = nil
        statusStrip?.removeFromSuperview()
        statusStrip = nil
        appliedStrip = nil
        appliedHidden = nil
        navigationBar = nil
        tabBar = nil
    }

    /// Finds the bars of the screen that holds the feed, and their sizes.
    /// Looked up again at each touch: UIKit can put new bars in place (after the Home Screen,
    /// for example), and a bar that is no longer the screen's bar goes back to normal.
    private func findBars() {
        if let start = sequence(first: self as UIResponder, next: { $0.next }).first(where: { $0 is UIViewController }) as? UIViewController {
            let controllers = Array(sequence(first: start, next: { $0.parent }))
            let foundNavigation = controllers.lazy.compactMap { ($0 as? UINavigationController) ?? $0.navigationController }.first?.navigationBar
            let foundController = controllers.lazy.compactMap { ($0 as? UITabBarController) ?? $0.tabBarController }.first
            let foundTab = foundController?.tabBar
            tabBarController = foundController
            if let old = navigationBar, old !== foundNavigation { Self.reset(old) }
            if let old = tabBar, old !== foundTab { Self.reset(old) }
            if foundNavigation !== navigationBar || foundTab !== tabBar { appliedHidden = nil }
            navigationBar = foundNavigation
            tabBar = foundTab
        }
        if onTrace != nil, let tabBar, touchCounter?.view !== tabBar {
            if let old = touchCounter { old.view?.removeGestureRecognizer(old) }
            let counter = UILongPressGestureRecognizer(target: self, action: #selector(tabBarTouched(_:)))
            counter.minimumPressDuration = 0
            counter.cancelsTouchesInView = false
            counter.delaysTouchesBegan = false
            counter.delaysTouchesEnded = false
            counter.delegate = touchCounterDelegate
            tabBar.addGestureRecognizer(counter)
            touchCounter = counter
        }
        motion.setDistances(
            navigation: navigationBar?.bounds.height ?? 0,
            tab: tabBar.map { $0.bounds.height + ScrollChromeMotion.tabShadowRoom } ?? 0
        )
    }

    @objc private func tabBarTouched(_ recognizer: UILongPressGestureRecognizer) {
        guard recognizer.state == .began else { return }
        trace.touchesOnTabBar += 1
        report()
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) { [weak self] in self?.report() }
    }

    private static func describe(_ rect: CGRect) -> String {
        "\(Int(rect.minX)),\(Int(rect.minY)),\(Int(rect.width)),\(Int(rect.height))"
    }

    private static func descendants(of view: UIView) -> [UIView] {
        var result: [UIView] = []
        var stack = view.subviews
        while let next = stack.popLast() {
            result.append(next)
            stack.append(contentsOf: next.subviews)
        }
        return result
    }

    /// A bar back in its place, visible and taking taps.
    private static func reset(_ bar: UIView) {
        bar.layer.sublayerTransform = CATransform3DIdentity
        bar.alpha = 1
        bar.accessibilityElementsHidden = false
        bar.isUserInteractionEnabled = true
    }

    /// The app leaves the front (Home Screen, app switcher): the bars come back in full first.
    /// A tab bar that goes to the background moved away stops selecting tabs when it comes
    /// back (iOS 26), even once it is back in place and takes touches. So the app is never
    /// left with the bars away, and comes back with them shown, as after a launch.
    @objc private func appWillResignActive() {
        guard scrollView != nil else { return }
        restWork?.cancel()
        restWork = nil
        stopEasing()
        motion.place(0)
        apply(input: nil)
        report()
    }

    /// Back from the Home Screen: the bars' state is set again from `motion`, in full.
    @objc private func appBecameActive() {
        guard scrollView != nil else { return }
        findBars()
        appliedHidden = nil
        appliedStrip = nil
        apply(input: nil)
        report()
    }

    // MARK: Scrolling

    private func topOffset(_ scrollView: UIScrollView) -> CGFloat {
        -scrollView.adjustedContentInset.top
    }

    private func bottomOffset(_ scrollView: UIScrollView) -> CGFloat {
        max(topOffset(scrollView), scrollView.contentSize.height - scrollView.bounds.height + scrollView.adjustedContentInset.bottom)
    }

    /// Between the top and the end of the content, where the content moves with the finger
    /// (not in the bounce at either end).
    private func isInsideContent(_ offset: CGFloat, _ scrollView: UIScrollView) -> Bool {
        offset > topOffset(scrollView) + 0.5 && offset < bottomOffset(scrollView) - 0.5
    }

    /// A finger's movement down the window, as movement down the feed's own content. In a feed
    /// drawn upside down the two are opposite: without this the bars came in under the finger
    /// and went away again in the flick that followed.
    nonisolated static func alongContent(_ y: CGFloat, isFlipped: Bool) -> CGFloat {
        isFlipped ? -y : y
    }

    /// Under the finger, the bars follow the finger itself, so layout changes of the feed
    /// during the drag do not move them.
    @objc private func panChanged(_ recognizer: UIPanGestureRecognizer) {
        guard isEnabled, let scrollView else { return }
        let fingerY = Self.alongContent(recognizer.translation(in: nil).y, isFlipped: isFlipped)
        switch recognizer.state {
        case .began:
            stopEasing()
            restWork?.cancel()
            flickTarget = nil
            findBars()
            lastFingerY = fingerY
            trace.lastPan = 0
            trace.lastPanMoved = 0
        case .changed:
            let delta = lastFingerY - fingerY
            lastFingerY = fingerY
            trace.lastPan += delta
            if delta != 0 { lastStep = delta }
            let before = motion.hidden
            if isInsideContent(scrollView.contentOffset.y, scrollView), motion.scroll(by: delta) {
                apply(input: delta, fromFinger: true)
            }
            trace.lastPanMoved += motion.hidden - before
        case .ended, .cancelled, .failed:
            fingerLifted(velocity: -Self.alongContent(recognizer.velocity(in: nil).y, isFlipped: isFlipped), in: scrollView)
        default:
            break
        }
    }

    private func offsetChanged(from old: CGFloat, to new: CGFloat) {
        guard isEnabled, let scrollView else { return }
        let size = scrollView.contentSize
        let laidOut = size != lastContentSize
        lastContentSize = size
        if new <= topOffset(scrollView) + 0.5 {
            // At the top (or pulled down to refresh): the bars show.
            restWork?.cancel()
            if !motion.isShown || easeLink != nil {
                ease(to: 0)
            } else if !scrollView.isTracking {
                // Already shown (a flick up shows them on the way): still come to rest once
                // the bounce at the top ends, so the rest is counted and reported.
                scheduleRest()
            }
            return
        }
        // The finger drives the bars while it is down (see `panChanged`).
        guard !scrollView.isTracking else { return }
        guard scrollView.isDecelerating else { return }
        // After a flick: the content's own movement, without layout jumps or the bounce. The
        // feed lays out posts all through a flick; such a frame still counts when the content
        // went on as it was going (posts measured off screen move nothing on it). A sudden
        // change in such a frame is the feed correcting its position, and the bars ignore it.
        let step = new - old
        let now = CACurrentMediaTime()
        let interval = now - lastOffsetTime
        lastOffsetTime = now
        if onTrace != nil { trace.flickMoved += abs(step) }
        let smooth = !laidOut || Self.continues(step, after: lastStep)
        if !smooth, onTrace != nil { trace.layoutMoved += abs(step) }
        if easeLink == nil, smooth, isInsideContent(old, scrollView), isInsideContent(new, scrollView),
           abs(step) <= ScrollChromeMotion.largestStep {
            if let target = flickTarget {
                // Guided: the bars arrive at `target` as the content stops.
                let velocity = interval > 0 && interval < 0.1 ? step / CGFloat(interval) : 0
                // `velocity` is this frame's average speed: the glide from there is about the
                // rest, plus half of this step.
                let remaining = ScrollChromeMotion.glideDistance(velocity: velocity, rate: scrollView.decelerationRate.rawValue) + step / 2
                let coupling = velocity == 0 ? 1 : ScrollChromeMotion.flickCoupling(from: motion.hidden, to: target, remaining: remaining)
                motion.guide(by: step * coupling)
            } else {
                motion.scroll(by: step)
            }
            apply(input: step, fromFinger: false)
            if laidOut, onTrace != nil { trace.layoutFramesKept += 1 }
        }
        if smooth { lastStep = step }
        scheduleRest()
    }

    /// A step in the same direction as the last one and not much larger: a flick slows down
    /// and never speeds up, so anything else is a jump. (Frames can come at 60 or 120 per
    /// second, so a step may be up to about twice the last one.)
    nonisolated static func continues(_ step: CGFloat, after last: CGFloat) -> Bool {
        guard step.isFinite, last != 0, step != 0 else { return step == 0 }
        return (step > 0) == (last > 0) && abs(step) <= abs(last) * 2.2 + 2
    }

    /// The finger is up. A flick: the bars are guided to the flick's end while the content
    /// glides (see `offsetChanged`). No glide: the bars ease to the nearer end at once, going on
    /// at the speed the finger gave them.
    private func fingerLifted(velocity: CGFloat, in scrollView: UIScrollView) {
        let fromTop = scrollView.contentOffset.y - topOffset(scrollView)
        let glide = ScrollChromeMotion.glideDistance(velocity: velocity, rate: scrollView.decelerationRate.rawValue)
        let endsFromTop = min(max(fromTop + glide, 0), bottomOffset(scrollView) - topOffset(scrollView))
        flickTarget = motion.flickTarget(contentVelocity: velocity, endsFromTop: endsFromTop)
        lastOffsetTime = CACurrentMediaTime()
        // UIScrollView starts its glide in the same touch event; look once it has.
        DispatchQueue.main.async { [weak self] in
            MainActor.assumeIsolated {
                guard let self, self.isEnabled, let scrollView = self.scrollView,
                      !scrollView.isTracking, !scrollView.isDecelerating else { return }
                self.flickTarget = nil
                self.restWork?.cancel()
                let fromTop = scrollView.contentOffset.y - self.topOffset(scrollView)
                self.trace.restFromTop = fromTop
                let target = self.motion.restingPoint(distanceFromTop: fromTop)
                self.motion.carry(velocity: velocity, toward: target)
                self.ease(to: target)
            }
        }
        scheduleRest()
    }

    /// When the scroll has stopped and the finger is up, the bars ease to the nearer end.
    private func scheduleRest() {
        restWork?.cancel()
        let work = DispatchWorkItem { [weak self] in
            MainActor.assumeIsolated { self?.restIfStopped() }
        }
        restWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.restDelay, execute: work)
    }

    private func restIfStopped() {
        guard isEnabled, let scrollView, !scrollView.isTracking else { return }
        if scrollView.isDecelerating {
            scheduleRest()
            return
        }
        flickTarget = nil
        let fromTop = scrollView.contentOffset.y - topOffset(scrollView)
        trace.restFromTop = fromTop
        ease(to: motion.restingPoint(distanceFromTop: fromTop))
    }

    // MARK: Easing

    private func ease(to target: CGFloat) {
        easeTarget = target
        if abs(motion.hidden - target) <= 0.5 {
            stopEasing()
            motion.place(target)
            apply(input: nil)
            didRest()
            return
        }
        guard easeLink == nil else { return }
        let link = CADisplayLink(target: self, selector: #selector(easeFrame(_:)))
        link.preferredFrameRateRange = CAFrameRateRange(minimum: 60, maximum: 120, preferred: 120)
        link.add(to: .main, forMode: .common)
        easeLink = link
    }

    @objc private func easeFrame(_ link: CADisplayLink) {
        let dt = link.targetTimestamp - link.timestamp
        let before = motion.tabOffset
        let done = motion.settle(toward: easeTarget, dt: dt)
        apply(input: nil)
        if onTrace != nil, dt > 0 {
            trace.fastestEase = max(trace.fastestEase, abs(motion.tabOffset - before) / CGFloat(dt))
            trace.easeFrames += 1
            if let last = lastEaseTimestamp, link.timestamp - last > dt * 1.5 { trace.droppedFrames += 1 }
            lastEaseTimestamp = link.timestamp
        }
        if done {
            stopEasing()
            didRest()
        }
    }

    private func stopEasing() {
        easeLink?.invalidate()
        easeLink = nil
        lastEaseTimestamp = nil
    }

    /// When the last ease frame was shown (trace only).
    private var lastEaseTimestamp: CFTimeInterval?

    private func didRest() {
        guard onTrace != nil else { return }
        if motion.isShown {
            trace.restsShown += 1
            if let tabBar, tabBar.layer.sublayerTransform.m42 != 0 || !tabBar.transform.isIdentity || tabBar.alpha != 1 {
                trace.notBackInPlace += 1
            }
        } else if motion.isHidden {
            trace.restsHidden += 1
        }
        report()
    }

    /// Tells the UI tests where the tab bar is now (only when they ask for it).
    private func report() {
        guard onTrace != nil else { return }
        trace.restState = motion.isShown ? 0 : motion.isHidden ? 1 : 0.5
        trace.restOffset = tabBar?.layer.sublayerTransform.m42 ?? 0
        trace.restTaps = tabBar?.isUserInteractionEnabled == false || touchShield?.isHidden == false ? 0 : 1
        if let window {
            var bars: [UITabBar] = []
            var stack: [UIView] = [window]
            while let view = stack.popLast() {
                if let bar = view as? UITabBar, !bar.isHidden, bar.alpha > 0 { bars.append(bar) }
                stack.append(contentsOf: view.subviews)
            }
            trace.tabBarsInWindow = bars.count
            trace.isScreensTabBar = bars.contains { $0 === tabBar } ? 1 : 0
            if let tabBar, tabBar.window != nil {
                let point = tabBar.convert(CGPoint(x: tabBar.bounds.width * 0.3, y: 20), to: window)
                let hit = window.hitTest(point, with: nil)
                trace.tapReachesTabBar = hit?.isDescendant(of: tabBar) == true ? 1 : 0
                let control = hit.flatMap { view in sequence(first: view, next: { $0.superview }).first { $0 is UIControl } } as? UIControl
                trace.tapHitsControl = control.map { $0.isEnabled && $0.isUserInteractionEnabled ? 1 : 0 } ?? -1
                trace.enabledItems = tabBar.items?.filter(\.isEnabled).count ?? 0
                if let hit {
                    let chain = sequence(first: hit, next: { $0 === tabBar ? nil : $0.superview })
                    trace.hitPath = chain.map { "\(type(of: $0)):\($0.isUserInteractionEnabled ? 1 : 0)" }.joined(separator: ">")
                    // The tab bar's buttons and their containers.
                    let controls = Self.descendants(of: tabBar).filter { $0 is UIControl }
                    let blocked = controls.filter { control in
                        sequence(first: control, next: { $0 === tabBar ? nil : $0.superview }).contains { !$0.isUserInteractionEnabled }
                    }
                    trace.hitPath += "|controls:\(controls.count)|blocked:\(blocked.count)"
                    trace.hitPath += "|bar:\(Self.describe(tabBar.bounds))"
                    for recognizer in tabBar.gestureRecognizers ?? [] {
                        trace.hitPath += "|gr:\(type(of: recognizer)),e\(recognizer.isEnabled ? 1 : 0),s\(recognizer.state.rawValue)"
                    }
                    for control in controls.prefix(2) {
                        let frame = control.convert(control.bounds, to: tabBar)
                        trace.hitPath += "|\(type(of: control)):\(Self.describe(frame)),a\(Int(control.alpha * 100)),h\(control.isHidden ? 1 : 0),t\(control.transform.isIdentity && CATransform3DIsIdentity(control.layer.transform) ? 1 : 0),in\(control.point(inside: control.convert(point, from: window), with: nil) ? 1 : 0),s\(type(of: control.superview!))"
                    }
                } else {
                    trace.hitPath = "nil"
                }
            } else {
                trace.tapReachesTabBar = 0
            }
        }
        if let tabBar { seenTabBars.insert(ObjectIdentifier(tabBar)) }
        trace.tabBarsSeen = seenTabBars.count
        trace.selectedTab = tabBarController?.selectedIndex ?? -1
        Self.reportCount += 1
        trace.sequence = Self.reportCount
        let summary = trace.summary
        // Not inside a SwiftUI update.
        DispatchQueue.main.async { [weak self] in
            MainActor.assumeIsolated { self?.onTrace?(summary) }
        }
    }

    // MARK: Applying

    /// Puts the bars where `motion` says. The bars move by their layers' sublayer transform,
    /// which UIKit's own layout of the bars never sets, so a layout pass cannot move them.
    /// `input` is the content's movement in this frame, for the trace. Under the finger the bars
    /// move point for point, never faster; a flick may guide them faster (`flickCoupling`).
    private func apply(input: CGFloat?, fromFinger: Bool = false) {
        let tabBefore = tabBar?.layer.sublayerTransform.m42 ?? 0
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        if let navigationBar {
            let offset = motion.navigationOffset
            navigationBar.layer.sublayerTransform = offset == 0 ? CATransform3DIdentity : CATransform3DMakeTranslation(0, -offset, 0)
            // UIKit gives no touches to a bar it does not draw.
            navigationBar.alpha = motion.isHidden ? 0 : motion.navigationAlpha
        }
        if let tabBar {
            let offset = motion.tabOffset
            tabBar.layer.sublayerTransform = offset == 0 ? CATransform3DIdentity : CATransform3DMakeTranslation(0, offset, 0)
        }
        CATransaction.commit()

        let showsStrip = !motion.isShown
        if appliedStrip != showsStrip {
            appliedStrip = showsStrip
            if showsStrip { placeStatusStrip() }
            statusStrip?.alpha = showsStrip ? 1 : 0
        }
        let hidden = motion.isHidden
        if appliedHidden != hidden {
            appliedHidden = hidden
            if let navigationBar {
                // Never `isUserInteractionEnabled = false`, as for the tab bar (see
                // `touchShield`): the title and the buttons are built again while the feed
                // scrolls, and on iOS 26 a button built while its bar refuses touches goes on
                // refusing them. The feed menu then did nothing when tapped.
                navigationBar.accessibilityElementsHidden = hidden
                navigationBar.isUserInteractionEnabled = true
            }
            if let tabBar {
                // Never `isUserInteractionEnabled = false` on the tab bar (see `touchShield`).
                tabBar.accessibilityElementsHidden = hidden
                tabBar.isUserInteractionEnabled = true
                shieldTabBar(hidden)
            }
            // The bars' buttons came or went: assistive apps (and UI tests) read the screen again.
            UIAccessibility.post(notification: .layoutChanged, argument: nil)
        }

        if onTrace != nil, let input, let tabBar {
            trace.frames += 1
            let moved = abs(tabBar.layer.sublayerTransform.m42 - tabBefore)
            if fromFinger, moved > abs(input) + 0.5 { trace.fasterThanContent += 1 }
        }
    }

    /// Puts the shield over the tab bar (`hidden`), or takes it away.
    private func shieldTabBar(_ hidden: Bool) {
        guard hidden, let tabBar, let host = tabBar.superview, let scrollView else {
            touchShield?.isHidden = true
            return
        }
        let shield = touchShield ?? TouchShieldView()
        touchShield = shield
        if shield.superview !== host || host.subviews.firstIndex(of: shield).map({ $0 < (host.subviews.firstIndex(of: tabBar) ?? 0) }) == true {
            host.insertSubview(shield, aboveSubview: tabBar)
        }
        shield.frame = tabBar.frame
        shield.target = scrollView
        shield.isHidden = false
    }

    private func placeStatusStrip() {
        guard let navigationBar, let host = navigationBar.superview else { return }
        let strip = statusStrip ?? {
            let view = UIView()
            view.isUserInteractionEnabled = false
            view.isAccessibilityElement = false
            view.autoresizingMask = [.flexibleWidth]
            view.alpha = 0
            statusStrip = view
            return view
        }()
        if strip.superview !== host {
            host.insertSubview(strip, aboveSubview: navigationBar)
        }
        strip.frame = CGRect(x: 0, y: 0, width: host.bounds.width, height: max(0, navigationBar.frame.minY))
        strip.backgroundColor = UIColor(Theme.background)
    }
}

/// Over the tab bar while it is away: a touch there goes to the feed's own view at that point,
/// as if the bar were not there.
final class TouchShieldView: UIView {
    weak var target: UIView?

    override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = .clear
        isAccessibilityElement = false
        accessibilityElementsHidden = true
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not used")
    }

    override func hitTest(_ point: CGPoint, with event: UIEvent?) -> UIView? {
        guard !isHidden, self.point(inside: point, with: event) else { return nil }
        guard let target, target.window === window else { return nil }
        return target.hitTest(convert(point, to: target), with: event) ?? target
    }
}

/// Lets the UI tests' touch counter see touches without getting in the way of the bar's own.
@MainActor
private final class SimultaneousGestureDelegate: NSObject, UIGestureRecognizerDelegate {
    func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer, shouldRecognizeSimultaneouslyWith otherGestureRecognizer: UIGestureRecognizer) -> Bool {
        true
    }
}
