import XCTest
@testable import Bookscroll

/// How long posts are on screen while the feed is still or slow, and what counts as read.
@MainActor
final class ReadingExposureTests: XCTestCase {
    func testThe800WordsAMinuteRule() {
        // 800 words of 6 characters a minute: 80 characters a second.
        XCTAssertEqual(ReadingExposure.minimumSeconds(characters: 480), 6, accuracy: 0.0001)
        XCTAssertEqual(ReadingExposure.minimumSeconds(characters: -5), 0)
        let exposure = ReadingExposure()
        exposure.setVisible("a", true, at: 0)
        XCTAssertFalse(exposure.wasRead("a", characters: 480, at: 5.9), "Too short to read")
        XCTAssertTrue(exposure.wasRead("a", characters: 480, at: 6), "Long enough to read")
    }

    func testTimeCountsOnlyWhileThePostIsOnScreen() {
        let exposure = ReadingExposure()
        exposure.setVisible("a", true, at: 100)
        exposure.setVisible("b", true, at: 104)
        XCTAssertEqual(exposure.seconds(of: "a", at: 110), 10, accuracy: 0.0001)
        XCTAssertEqual(exposure.seconds(of: "b", at: 110), 6, accuracy: 0.0001)
        exposure.setVisible("a", false, at: 112)
        XCTAssertEqual(exposure.seconds(of: "a", at: 130), 12, accuracy: 0.0001, "Off screen adds nothing")
        XCTAssertEqual(exposure.seconds(of: "never", at: 130), 0)

        exposure.forget(["b"])
        XCTAssertEqual(exposure.seconds(of: "b", at: 130), 0, "A post moved past is forgotten")
        exposure.reset()
        XCTAssertEqual(exposure.seconds(of: "a", at: 140), 0)
    }

    func testFastMovementDoesNotCountButSlowMovementDoes() {
        let exposure = ReadingExposure()
        exposure.setVisible("a", true, at: 0)
        exposure.scrolled(to: 0, at: 0)
        // A flick: 2000 points a second for 2 seconds.
        var offset: CGFloat = 0
        for step in 1...200 {
            offset += 20
            exposure.scrolled(to: offset, at: Double(step) * 0.01)
        }
        XCTAssertEqual(exposure.seconds(of: "a", at: 2), 0, accuracy: 0.05, "Text moving that fast cannot be read")
        // It stops: the time counts again once the feed is still.
        XCTAssertEqual(exposure.seconds(of: "a", at: 3), 0.9, accuracy: 0.05)

        // A slow drag: 200 points a second still counts.
        let start = exposure.seconds(of: "a", at: 3)
        for step in 1...200 {
            offset += 2
            exposure.scrolled(to: offset, at: 3 + Double(step) * 0.01)
        }
        XCTAssertEqual(exposure.seconds(of: "a", at: 5) - start, 2, accuracy: 0.05)
    }
}
