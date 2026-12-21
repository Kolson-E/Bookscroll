import XCTest
@testable import Bookscroll

/// The motion of the feed's bars as they hide and come back (`ScrollChromeMotion`).
final class ScrollChromeTests: XCTestCase {
    /// An iPhone's bars: a 44-point navigation bar and an 83-point tab bar (with its shadow room).
    private func iPhone() -> ScrollChromeMotion {
        ScrollChromeMotion(navigationDistance: 44, tabDistance: 83 + ScrollChromeMotion.tabShadowRoom)
    }

    /// Found by the Z3 model (tools/formal/prove.py): an ease that changes its target keeps
    /// its speed, and a speed away from the new goal carried the bars past their end.
    func testAnEaseThatChangesItsTargetStaysInRange() {
        var motion = iPhone()
        motion.place(motion.fullDistance - 1)
        motion.carry(velocity: 5000, toward: motion.fullDistance)
        motion.settle(toward: 0, dt: 1.0 / 60)
        XCTAssertTrue(motion.hidden >= 0 && motion.hidden <= motion.fullDistance, "hidden \(motion.hidden)")
        var arrived = false
        for _ in 0..<120 where !arrived {
            arrived = motion.settle(toward: 0, dt: 1.0 / 60)
            XCTAssertTrue(motion.hidden >= 0 && motion.hidden <= motion.fullDistance)
        }
        XCTAssertTrue(arrived)
    }

    func testTheBarsMovePointForPointWithTheContent() {
        var motion = iPhone()
        XCTAssertTrue(motion.isShown)
        for step in 1...5 {
            motion.scroll(by: 10)
            XCTAssertEqual(motion.tabOffset, CGFloat(step * 10), "The tab bar moves exactly as far as the content")
        }
        XCTAssertEqual(motion.navigationOffset, 44, "The navigation bar is fully up after its own height")
        XCTAssertEqual(motion.navigationAlpha, 0)
        motion.scroll(by: -20)
        XCTAssertEqual(motion.tabOffset, 30)
        XCTAssertEqual(motion.navigationOffset, 30)
        XCTAssertEqual(motion.navigationAlpha, 1 - 30.0 / 44, accuracy: 0.0001)
        XCTAssertFalse(motion.isShown)
        XCTAssertFalse(motion.isHidden)
    }

    func testTheBarsStopAtEachEnd() {
        var motion = iPhone()
        motion.scroll(by: 200)
        XCTAssertEqual(motion.hidden, motion.fullDistance)
        XCTAssertEqual(motion.tabOffset, 99)
        XCTAssertTrue(motion.isHidden)
        motion.scroll(by: 40)
        XCTAssertEqual(motion.hidden, 99, "Reading on keeps them hidden")
        motion.scroll(by: -200)
        XCTAssertEqual(motion.hidden, 0)
        XCTAssertTrue(motion.isShown)
    }

    func testJumpsAndBadValuesDoNotMoveTheBars() {
        var motion = iPhone()
        motion.scroll(by: 30)
        for jump in [ScrollChromeMotion.largestStep + 1, -900, .nan, .infinity, -.infinity] {
            XCTAssertFalse(motion.scroll(by: jump), "\(jump) is not scrolling")
            XCTAssertEqual(motion.hidden, 30)
        }
        XCTAssertTrue(motion.scroll(by: ScrollChromeMotion.largestStep), "A fast flick still counts")
    }

    /// Thousands of random drags, flicks and jumps: the bars never move faster than the
    /// content, and never leave their range.
    func testTheTabBarNeverMovesFasterThanTheContent() {
        var generator = SeededGenerator(seed: 2026)
        var motion = iPhone()
        for _ in 0..<20_000 {
            let delta: CGFloat
            switch Int.random(in: 0..<10, using: &generator) {
            case 0: delta = CGFloat.random(in: -600...600, using: &generator)
            case 1...3: delta = CGFloat.random(in: -2...2, using: &generator)
            default: delta = CGFloat.random(in: -120...120, using: &generator)
            }
            let tab = motion.tabOffset
            let navigation = motion.navigationOffset
            let counted = motion.scroll(by: delta)
            XCTAssertLessThanOrEqual(abs(motion.tabOffset - tab), abs(delta) + 0.0001)
            XCTAssertLessThanOrEqual(abs(motion.navigationOffset - navigation), abs(delta) + 0.0001)
            if !counted { XCTAssertEqual(motion.tabOffset, tab, "A jump moves nothing") }
            XCTAssertTrue((0...motion.fullDistance).contains(motion.hidden))
            XCTAssertTrue((0...1).contains(motion.navigationAlpha))
            if delta > 0 && counted { XCTAssertGreaterThanOrEqual(motion.tabOffset, tab, "Reading down never brings the bar back") }
            if delta < 0 && counted { XCTAssertLessThanOrEqual(motion.tabOffset, tab, "Scrolling up never hides the bar") }
        }
    }

    func testAStoppedScrollRestsAtTheNearerEnd() {
        var motion = iPhone()
        let far: CGFloat = 1000
        XCTAssertEqual(motion.restingPoint(distanceFromTop: far), 0, "Shown stays shown")
        motion.place(49)
        XCTAssertEqual(motion.restingPoint(distanceFromTop: far), 0, "Less than half way: back")
        motion.place(50)
        XCTAssertEqual(motion.restingPoint(distanceFromTop: far), 99, "Half way or more: away")
        motion.place(99)
        XCTAssertEqual(motion.restingPoint(distanceFromTop: far), 99)
        XCTAssertEqual(motion.restingPoint(distanceFromTop: 60), 0, "Near the top they always show")
    }

    /// The ease to an end, from every start, at 30, 60 and 120 frames per second: no
    /// overshoot, no turning back, no fast jumps, a gentle start, there in about 0.3 s, exactly.
    func testTheEaseIsSmoothAndEndsExactly() {
        // A critically damped spring from rest is fastest after 1/rate: distance × rate / e.
        let fastest = 99 * CGFloat(ScrollChromeMotion.settleRate) / CGFloat(M_E) + 1
        for fps in [30.0, 60.0, 120.0] {
            let dt = 1 / fps
            for start in stride(from: CGFloat(0), through: 99, by: 1) {
                for target in [CGFloat(0), 99] {
                    var motion = iPhone()
                    motion.place(start)
                    var time = 0.0
                    var done = abs(start - target) <= 0.5
                    if done { motion.settle(toward: target, dt: dt) }
                    while !done {
                        let before = motion.hidden
                        done = motion.settle(toward: target, dt: dt)
                        time += dt
                        let step = motion.hidden - before
                        XCTAssertFalse(step != 0 && (step > 0) != (target > before), "The ease never turns back")
                        XCTAssertLessThanOrEqual(abs(target - motion.hidden), abs(target - before), "No overshoot")
                        XCTAssertLessThanOrEqual(abs(step) / CGFloat(dt), fastest, "No jump")
                        if time > 1 { break }
                    }
                    XCTAssertTrue(done)
                    XCTAssertEqual(motion.hidden, target, "Exactly at the end")
                    XCTAssertEqual(motion.settleVelocity, 0, "At rest at the end")
                    XCTAssertLessThanOrEqual(time, 0.4, "From \(start) to \(target) at \(fps) fps")
                }
            }
        }
    }

    /// The ease starts slowly: the bars do not jump into motion when the content stops.
    func testTheEaseStartsGently() {
        for start in [CGFloat(30), 60, 98] {
            var motion = iPhone()
            motion.place(start)
            let target: CGFloat = start < 50 ? 0 : 99
            let before = motion.hidden
            motion.settle(toward: target, dt: 1.0 / 120)
            let firstStep = abs(motion.hidden - before)
            var later = motion
            let middle = later.hidden
            later.settle(toward: target, dt: 1.0 / 120)
            XCTAssertLessThan(firstStep, abs(later.hidden - middle), "From \(start): it speeds up after the first frame")
            XCTAssertLessThan(firstStep, abs(target - start) * 0.05, "From \(start): the first frame moves little")
        }
    }

    /// Smooth flick frames count even when the feed lays out posts; sudden ones are jumps.
    func testAFlickFrameWithLayoutCountsWhenItIsSmooth() {
        typealias View = ScrollChromeView
        XCTAssertTrue(View.continues(12, after: 14), "Slowing down")
        XCTAssertTrue(View.continues(20, after: 10), "A 60 fps frame after a 120 fps one")
        XCTAssertTrue(View.continues(-8, after: -9))
        XCTAssertFalse(View.continues(80, after: 10), "A sudden jump")
        XCTAssertFalse(View.continues(-12, after: 10), "The other way")
        XCTAssertFalse(View.continues(10, after: 0), "Nothing to compare with")
        XCTAssertFalse(View.continues(.nan, after: 10))
        XCTAssertTrue(View.continues(0, after: 10), "Standing still")
    }

    /// "Scroll up to read on" draws the feed upside down: a finger that moves down reads on, so
    /// the bars must go away under it, as the content's own movement says in the flick after.
    func testTheFingerAndTheContentAgreeInAFeedDrawnUpsideDown() {
        // A finger moves 80 points down the window in 8 steps.
        for (isFlipped, startsHidden, endsHidden) in [(true, false, true), (false, true, false)] {
            var motion = iPhone()
            if startsHidden { motion.place(motion.fullDistance) }
            var last = ScrollChromeView.alongContent(0, isFlipped: isFlipped)
            for step in 1...12 {
                let finger = ScrollChromeView.alongContent(CGFloat(step) * 12, isFlipped: isFlipped)
                motion.scroll(by: last - finger)
                last = finger
            }
            XCTAssertEqual(motion.isHidden, endsHidden, "Flipped \(isFlipped)")
            // The flick after it (900 points a second) goes on the same way.
            let velocity = -ScrollChromeView.alongContent(900, isFlipped: isFlipped)
            XCTAssertEqual(velocity > 0, isFlipped, "Reading on is a positive content speed")
        }
    }

    func testALateFrameNeverOvershoots() {
        var motion = iPhone()
        motion.place(80)
        for dt in [0.5, 0.0, -1, .nan, 0.2] {
            let before = motion.hidden
            motion.settle(toward: 0, dt: dt)
            XCTAssertLessThanOrEqual(motion.hidden, before)
            XCTAssertGreaterThanOrEqual(motion.hidden, 0)
        }
    }

    func testAScrollDuringTheEasePicksUpWhereTheBarsAre() {
        var motion = iPhone()
        motion.place(70)
        for _ in 0..<3 { motion.settle(toward: 99, dt: 1.0 / 60) }
        let midway = motion.hidden
        XCTAssertTrue((70..<99).contains(midway))
        motion.scroll(by: -10)
        XCTAssertEqual(motion.hidden, midway - 10, accuracy: 0.0001, "No jump when the finger takes over")
    }

    func testNewBarSizesKeepHiddenBarsHidden() {
        var motion = iPhone()
        motion.scroll(by: 200)
        motion.setDistances(navigation: 52, tab: 120)
        XCTAssertTrue(motion.isHidden)
        XCTAssertEqual(motion.tabOffset, 120)
        motion.place(30)
        motion.setDistances(navigation: 44, tab: 99)
        XCTAssertEqual(motion.hidden, 30, "Part-way stays where it is")
        motion.setDistances(navigation: 44, tab: 0)
        XCTAssertEqual(motion.fullDistance, 44, "No tab bar: the navigation bar sets the distance")
    }

    func testTheTraceReadsAsNumbers() {
        var trace = ScrollChromeTrace()
        trace.frames = 12
        trace.fastestEase = 1500.4
        trace.restsHidden = 2
        XCTAssertEqual(trace.summary, "frames=12 faster=0 ease=1500 notBack=0 hidden=2 shown=0 state=0.0 offset=0.0 taps=1 bars=0 same=1 hit=1 seen=0 touches=0 tab=-1 control=-1 items=0 att=0 det=0 pan=0 panMoved=0 fromTop=0 layout=0 flick=0 kept=0 easeFrames=0 drops=0 seq=0 path=-")
    }

    // MARK: Flicks: one motion, like sliding on ice

    /// UIScrollView's glide after a flick, frame by frame at 120 per second: the speed keeps
    /// `rate` of itself each millisecond. Returns each frame's step.
    private func glide(velocity: CGFloat, rate: CGFloat = 0.998) -> [(step: CGFloat, velocity: CGFloat)] {
        var frames: [(CGFloat, CGFloat)] = []
        var speed = velocity
        let keep = pow(rate, 1000.0 / 120)
        while abs(speed) > 5 {
            let next = speed * keep
            frames.append(((speed + next) / 2 / 120, next))
            speed = next
        }
        return frames
    }

    func testAFlickBringsTheBarsToTheirEndJustAsTheContentStops() {
        for (start, velocity, target) in [(CGFloat(0), CGFloat(300), CGFloat(99)), (20, 150, 99), (80, -200, 0), (60, -90, 0)] {
            var motion = iPhone()
            motion.place(start)
            XCTAssertEqual(motion.flickTarget(contentVelocity: velocity, endsFromTop: 1000), target)
            var last = motion.hidden
            for frame in glide(velocity: velocity) {
                let remaining = frame.step + ScrollChromeMotion.glideDistance(velocity: frame.velocity, rate: 0.998)
                let coupling = ScrollChromeMotion.flickCoupling(from: motion.hidden, to: target, remaining: remaining)
                XCTAssertLessThanOrEqual(coupling, ScrollChromeMotion.largestFlickCoupling)
                motion.guide(by: frame.step * coupling)
                XCTAssertTrue((motion.hidden - last) * (target - start) >= 0, "The bars never turn back (start \(start), flick \(velocity))")
                last = motion.hidden
            }
            XCTAssertEqual(motion.hidden, target, accuracy: 1, "At the end when the content stops (start \(start), flick \(velocity))")
        }
    }

    func testFlickCouplingIsPointForPointWhenTheContentCarriesTheBarsAnyway() {
        let margin = ScrollChromeMotion.flickArrivalMargin
        XCTAssertEqual(ScrollChromeMotion.flickCoupling(from: 0, to: 99, remaining: 500), 1)
        XCTAssertEqual(ScrollChromeMotion.flickCoupling(from: 0, to: 99, remaining: 50), 99 / (50 - margin), accuracy: 0.001)
        XCTAssertEqual(ScrollChromeMotion.flickCoupling(from: 99, to: 0, remaining: -50), 99 / (50 - margin), accuracy: 0.001, "Up the feed too")
        XCTAssertEqual(ScrollChromeMotion.flickCoupling(from: 0, to: 99, remaining: 5), ScrollChromeMotion.largestFlickCoupling)
        XCTAssertEqual(ScrollChromeMotion.flickCoupling(from: 99, to: 99, remaining: 50), 0, "Already there")
        XCTAssertEqual(ScrollChromeMotion.flickCoupling(from: 40, to: 0, remaining: 50), 0, "The bars never move against the content")
    }

    func testAFlickSendsTheBarsTheWayItGoesButShowsThemNearTheTop() {
        let motion = iPhone()
        XCTAssertEqual(motion.flickTarget(contentVelocity: 800, endsFromTop: 2000), 99, "Down the feed: away")
        XCTAssertEqual(motion.flickTarget(contentVelocity: -800, endsFromTop: 2000), 0, "Up the feed: back")
        XCTAssertEqual(motion.flickTarget(contentVelocity: 800, endsFromTop: 40), 0, "Stops near the top: shown")
        XCTAssertNil(motion.flickTarget(contentVelocity: 0, endsFromTop: 2000), "No flick")
        XCTAssertEqual(ScrollChromeMotion.glideDistance(velocity: 1000, rate: 0.998), 499, accuracy: 0.5)
    }

    func testTheEaseGoesOnAtTheFingersSpeedInsteadOfStartingAgain() {
        var motion = iPhone()
        motion.place(70)
        motion.carry(velocity: 300, toward: 99)
        XCTAssertEqual(motion.settleVelocity, 300, "Moving toward the end: the speed carries on")
        let before = motion.hidden
        motion.settle(toward: 99, dt: 1.0 / 120)
        XCTAssertEqual(motion.hidden - before, 300.0 / 120, accuracy: 0.6, "The first frame moves at the finger's speed")
        var other = iPhone()
        other.place(70)
        other.carry(velocity: -300, toward: 99)
        XCTAssertEqual(other.settleVelocity, 0, "Moving away from the end: the ease starts from rest")
    }
}
