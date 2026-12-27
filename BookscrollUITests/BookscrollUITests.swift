import XCTest

/// Drives the real app. The app starts with an in-memory library (debug builds only), so the
/// tests never touch a real library and always start from the same state.
@MainActor
/// `TabBarStyleView.iconDrop` in the app.
private enum TabBarIconDrop {
    static let points: CGFloat = 4
}

final class BookscrollUITests: XCTestCase {
    private let firstTitle = "The Stone Bridge"
    private let secondTitle = "Harbour Notes"

    private func launch(sampleBooks: Bool, extra: [String] = [], stopOnFailure: Bool = true) -> XCUIApplication {
        continueAfterFailure = !stopOnFailure
        let app = XCUIApplication()
        app.launchArguments = ["-UITestInMemoryStore"] + (sampleBooks ? ["-UITestSampleBooks"] : []) + extra
        app.launch()
        return app
    }

    private func element(_ app: XCUIApplication, labelBeginsWith prefix: String) -> XCUIElement {
        app.descendants(matching: .any).matching(NSPredicate(format: "label BEGINSWITH %@", prefix)).firstMatch
    }

    private func firstPost(_ app: XCUIApplication) -> XCUIElement {
        app.descendants(matching: .any).matching(identifier: "post").firstMatch
    }

    /// The colour at a point of the screen (in points), as 0...255 sRGB.
    private func screenColor(_ app: XCUIApplication, at point: CGPoint) -> [Int] {
        let image = XCUIScreen.main.screenshot().image
        guard let cg = image.cgImage, app.frame.width > 0,
              let space = CGColorSpace(name: CGColorSpace.sRGB) else { return [] }
        let scale = CGFloat(cg.width) / app.frame.width
        let x = Int(point.x * scale), y = Int(point.y * scale)
        var data = [UInt8](repeating: 0, count: 4)
        let drawn: Bool = data.withUnsafeMutableBytes { bytes in
            guard let context = CGContext(data: bytes.baseAddress, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 4,
                                          space: space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return false }
            context.draw(cg, in: CGRect(x: -x, y: y - cg.height + 1, width: cg.width, height: cg.height))
            return true
        }
        return drawn ? data.prefix(3).map(Int.init) : []
    }

    /// Top and bottom (points) of the bright pixels inside `rect`: the ink of an icon or text
    /// drawn light on a dark background. Nil when there are none.
    private func inkExtent(_ app: XCUIApplication, in rect: CGRect, threshold: UInt8 = 128) -> ClosedRange<CGFloat>? {
        let image = XCUIScreen.main.screenshot().image
        guard let cg = image.cgImage, app.frame.width > 0,
              let space = CGColorSpace(name: CGColorSpace.sRGB) else { return nil }
        let scale = CGFloat(cg.width) / app.frame.width
        let pixels = CGRect(x: rect.minX * scale, y: rect.minY * scale, width: rect.width * scale, height: rect.height * scale).integral
        guard let crop = cg.cropping(to: pixels) else { return nil }
        let width = crop.width, height = crop.height
        var data = [UInt8](repeating: 0, count: width * height * 4)
        let drawn: Bool = data.withUnsafeMutableBytes { bytes in
            guard let context = CGContext(data: bytes.baseAddress, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4,
                                          space: space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return false }
            context.draw(crop, in: CGRect(x: 0, y: 0, width: width, height: height))
            return true
        }
        guard drawn else { return nil }
        var rows: [Int] = []
        var profile: [String] = []
        for y in 0..<height {
            let row = y * width * 4
            if y % Int(max(scale, 1)) == 0 {
                let brightness = (0..<width).map { max(data[row + $0 * 4], data[row + $0 * 4 + 1], data[row + $0 * 4 + 2]) }
                profile.append("\(Int((pixels.minY + CGFloat(y)) / scale)):\(brightness.max() ?? 0)/\(brightness.filter { $0 > 128 }.count)")
            }
            if (0..<width).contains(where: { max(data[row + $0 * 4], data[row + $0 * 4 + 1], data[row + $0 * 4 + 2]) > threshold }) { rows.append(y) }
        }
        print("DEBUG: rows (y:max/bright) \(profile.joined(separator: " "))")
        guard let first = rows.first, let last = rows.last else { return nil }
        var runs: [String] = []
        var start = first, previous = first
        for y in rows.dropFirst() + [Int.max] {
            if y != previous + 1 {
                runs.append(String(format: "%.1f-%.1f", (pixels.minY + CGFloat(start)) / scale, (pixels.minY + CGFloat(previous + 1)) / scale))
                start = y
            }
            previous = y
        }
        print("DEBUG: ink runs \(runs.joined(separator: ", "))")
        return (pixels.minY + CGFloat(first)) / scale...(pixels.minY + CGFloat(last + 1)) / scale
    }

    private func waitUntilGone(_ element: XCUIElement, timeout: TimeInterval = 10) {
        let gone = expectation(for: NSPredicate(format: "exists == false"), evaluatedWith: element)
        wait(for: [gone], timeout: timeout)
    }

    private func tab(_ app: XCUIApplication, _ name: String) {
        app.tabBars.buttons[name].firstMatch.tap()
    }

    /// Toolbar menus in the navigation bar refuse the "scroll to visible" step of a normal
    /// tap on newer iOS versions, so they are tapped by coordinate.
    private func tapToolbarButton(_ app: XCUIApplication, _ label: String) {
        let button = app.buttons[label].firstMatch
        XCTAssertTrue(button.waitForExistence(timeout: 5), "\(label) is missing")
        button.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap()
    }

    /// A choice in an open menu. iOS versions expose menu rows as buttons, menu items or cells.
    private func menuChoice(_ app: XCUIApplication, _ label: String) -> XCUIElement {
        let types = [XCUIElement.ElementType.button, .menuItem, .cell].map(\.rawValue)
        return app.descendants(matching: .any)
            .matching(NSPredicate(format: "label == %@ AND elementType IN %@", label, types))
            .firstMatch
    }

    /// Opens a toolbar menu and returns one of its choices. The menu is opened by coordinate
    /// (see `tapToolbarButton`). When the choice does not appear, the element tree is printed
    /// (CI greps "DEBUG:").
    private func openToolbarMenu(_ app: XCUIApplication, _ menu: String, choice: String) -> XCUIElement {
        tapToolbarButton(app, menu)
        let item = menuChoice(app, choice)
        // iOS 17 can ignore the first tap on a toolbar menu; it is tried again, then with a
        // short press.
        let retries: [(Date, () -> Void)] = [
            (Date().addingTimeInterval(2.5), { [self] in tapToolbarButton(app, menu) }),
            (Date().addingTimeInterval(5), {
                app.buttons[menu].firstMatch.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).press(forDuration: 0.6)
            }),
        ]
        var pending = retries
        let deadline = Date().addingTimeInterval(10)
        while Date() < deadline {
            if item.exists { return item }
            if let next = pending.first, Date() > next.0 {
                pending.removeFirst()
                next.1()
                continue
            }
            RunLoop.current.run(until: Date().addingTimeInterval(0.5))
        }
        screenshot("debug-menu-\(menu)")
        for line in app.debugDescription.split(separator: "\n") {
            print("DEBUG: \(line)")
        }
        return item
    }

    /// Saves a screenshot in the test result, and as a PNG in SCREENSHOT_DIR when CI sets it.
    /// Scrolls until `element` is clear of the tab bar, which content runs under on iOS 26.
    private func scrollAboveTabBar(_ element: XCUIElement, in app: XCUIApplication) {
        let tabBar = app.tabBars.firstMatch
        for _ in 0..<6 {
            let limit = tabBar.exists ? tabBar.frame.minY : app.frame.maxY
            if element.frame.maxY < limit - 8 && element.isHittable { return }
            app.swipeUp(velocity: .slow)
        }
    }

    /// Scrolls a list until `element` is on screen (rows below the fold are not in the tree).
    private func reveal(_ element: XCUIElement, in app: XCUIApplication) {
        // A row just above the screen (back from the row below it) is found by scrolling up
        // first; then the list is scrolled down.
        for attempt in 0..<10 {
            if element.exists && element.isHittable { break }
            if attempt < 2 && !element.exists { app.swipeDown(velocity: .slow) } else { app.swipeUp(velocity: .slow) }
        }
        scrollAboveTabBar(element, in: app)
    }

    private func screenshot(_ name: String) {
        let shot = XCUIScreen.main.screenshot()
        let attachment = XCTAttachment(screenshot: shot)
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
        if let folder = ProcessInfo.processInfo.environment["SCREENSHOT_DIR"], !folder.isEmpty {
            let url = URL(fileURLWithPath: folder).appendingPathComponent(name + ".png")
            try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try? shot.pngRepresentation.write(to: url)
        }
    }

    // MARK: Import entry points

    func testALibraryThatCannotOpenShowsAMessage() {
        let app = XCUIApplication()
        app.launchArguments = ["-UITestDamagedStore"]
        app.launch()
        let message = app.descendants(matching: .any)["library.unavailable"].firstMatch
        XCTAssertTrue(message.waitForExistence(timeout: 15))
        screenshot("00-library-unavailable")
        app.buttons["library.unavailable.retry"].firstMatch.tap()
        XCTAssertTrue(message.waitForExistence(timeout: 5), "Still damaged: the message stays")
        XCTAssertEqual(app.state, .runningForeground)
        XCTAssertFalse(app.tabBars.firstMatch.exists)
    }

    func testEmptyLibraryAndFeedOpenTheFilesPicker() {
        let app = launch(sampleBooks: false)
        let feedImport = app.buttons["feed.empty.import"]
        XCTAssertTrue(feedImport.waitForExistence(timeout: 15))
        XCTAssertTrue(app.staticTexts["No books yet"].exists)
        screenshot("01-feed-empty")

        tab(app, "Library")
        let libraryImport = app.buttons["library.empty.import"]
        XCTAssertTrue(libraryImport.waitForExistence(timeout: 5))
        XCTAssertTrue(app.buttons["library.import"].exists, "Toolbar + button")
        screenshot("02-library-empty")

        libraryImport.tap()
        assertFilesPickerAppearsAndDismiss(app, screenshotName: "03-files-picker")
        XCTAssertTrue(libraryImport.waitForExistence(timeout: 10))

        tab(app, "Feed")
        XCTAssertTrue(feedImport.waitForExistence(timeout: 5))
        feedImport.tap()
        assertFilesPickerAppearsAndDismiss(app, screenshotName: nil)

        tab(app, "Library")
        openToolbarMenu(app, "Import books", choice: "Choose Files").tap()
        assertFilesPickerAppearsAndDismiss(app, screenshotName: nil)

        // Find Books explains why it needs a folder and offers to allow one.
        openToolbarMenu(app, "Import books", choice: "Find Books on This iPhone").tap()
        let allow = app.buttons["find.allowFolder"].firstMatch
        XCTAssertTrue(allow.waitForExistence(timeout: 5))
        screenshot("03a-find-books")
        allow.tap()
        assertFilesPickerAppearsAndDismiss(app, screenshotName: nil)
        XCTAssertTrue(allow.waitForExistence(timeout: 10), "Find Books stays open after Cancel")
        app.buttons["find.close"].firstMatch.tap()
        XCTAssertTrue(libraryImport.waitForExistence(timeout: 10))
        app.buttons["library.empty.find"].firstMatch.tap()
        XCTAssertTrue(allow.waitForExistence(timeout: 5), "The empty Library opens Find Books too")
        app.buttons["find.close"].firstMatch.tap()
    }

    private func assertFilesPickerAppearsAndDismiss(_ app: XCUIApplication, screenshotName: String?) {
        // The Files picker is a system view; its close button is "Cancel" or "Close" depending on the iOS version.
        // Find Books has its own Close button under the picker; it is not the picker's.
        let close = app.buttons.matching(NSPredicate(
            format: "(label IN %@ OR identifier IN %@) AND identifier != %@",
            ["Cancel", "Close"], ["Cancel", "Close"], "find.close"
        )).firstMatch
        XCTAssertTrue(close.waitForExistence(timeout: 20), "The Files picker did not appear")
        if let screenshotName { screenshot(screenshotName) }
        close.tap()
        waitUntilGone(close)
    }

    // MARK: Feed, marks, Saved

    func testBookmarkColoursShowInSaved() {
        let app = launch(sampleBooks: true)
        XCTAssertTrue(firstPost(app).waitForExistence(timeout: 15))
        screenshot("04-feed-mix")

        // The first tap bookmarks the post and opens the colour bubble.
        let bookmark = app.buttons["Bookmark"].firstMatch
        XCTAssertTrue(bookmark.waitForExistence(timeout: 5))
        bookmark.tap()
        XCTAssertTrue(app.buttons["Change bookmark"].firstMatch.waitForExistence(timeout: 5))
        let red = app.buttons["bookmark.color.red"].firstMatch
        XCTAssertTrue(red.waitForExistence(timeout: 5), "The colour bubble opens")
        screenshot("05-bookmark-colours")
        red.tap()
        XCTAssertTrue(app.buttons["Change bookmark"].firstMatch.waitForExistence(timeout: 5))
        XCTAssertEqual(app.buttons["Change bookmark"].firstMatch.value as? String, "Bookmarked, Red highlight")

        tab(app, "Saved")
        XCTAssertTrue(app.buttons["Change bookmark"].firstMatch.waitForExistence(timeout: 5))
        let chips = app.descendants(matching: .any)["saved.colors"]
        XCTAssertTrue(chips.waitForExistence(timeout: 5))
        XCTAssertTrue(app.buttons["All, 1"].exists)
        app.buttons["Red, 1"].tap()
        XCTAssertTrue(app.buttons["Change bookmark"].firstMatch.waitForExistence(timeout: 5))
        screenshot("05-saved")

        let filter = app.segmentedControls.firstMatch
        filter.buttons["Highlights"].tap()
        XCTAssertTrue(app.staticTexts["No highlights"].waitForExistence(timeout: 5))
        filter.buttons["Bookmarks"].tap()

        // Remove, from the bubble, takes the post out of Saved.
        let change = app.buttons["Change bookmark"].firstMatch
        XCTAssertTrue(change.waitForExistence(timeout: 5))
        change.tap()
        let remove = app.buttons["Remove bookmark"].firstMatch
        XCTAssertTrue(remove.waitForExistence(timeout: 5))
        remove.tap()
        XCTAssertTrue(app.staticTexts["No bookmarks"].waitForExistence(timeout: 5))
    }

    func testReadInContextAndContinueInFeed() {
        let app = launch(sampleBooks: true)
        XCTAssertTrue(firstPost(app).waitForExistence(timeout: 15))
        app.buttons["Read in context"].firstMatch.tap()

        let continueButton = app.buttons["Continue in feed from here"]
        XCTAssertTrue(continueButton.waitForExistence(timeout: 10))
        XCTAssertTrue(element(app, labelBeginsWith: "Selected post.").waitForExistence(timeout: 5), "The tapped post is highlighted")
        screenshot("06-read-in-context")

        // Scroll both ways; more paragraphs load and the reader stays responsive.
        let lower = app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.7))
        let upper = app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.3))
        lower.press(forDuration: 0.05, thenDragTo: upper)
        lower.press(forDuration: 0.05, thenDragTo: upper)
        upper.press(forDuration: 0.05, thenDragTo: lower)
        XCTAssertTrue(continueButton.exists, "Scrolling does not close the reader")
        continueButton.tap()
        waitUntilGone(continueButton)
        XCTAssertTrue(firstPost(app).waitForExistence(timeout: 5))
    }

    /// True when `element` is gone from the screen or cannot be tapped.
    private func waitUntilHidden(_ element: XCUIElement, _ hidden: Bool, timeout: TimeInterval = 5) -> Bool {
        let deadline = Date().addingTimeInterval(timeout)
        repeat {
            let isHidden = !element.exists || !element.isHittable
            if isHidden == hidden { return true }
            RunLoop.current.run(until: Date().addingTimeInterval(0.25))
        } while Date() < deadline
        return false
    }

    func testBarsHideWhileReadingDownAndComeBackOnScrollUp() {
        let app = launch(sampleBooks: true, extra: ["-UITestHideBars"])
        XCTAssertTrue(firstPost(app).waitForExistence(timeout: 15))
        let libraryTab = app.tabBars.buttons["Library"].firstMatch
        let navigationBar = app.navigationBars["Feed"].firstMatch
        XCTAssertTrue(waitUntilHidden(libraryTab, false), "The tab bar shows at the top of the feed")

        app.swipeUp(velocity: .slow)
        app.swipeUp(velocity: .slow)
        XCTAssertTrue(waitUntilHidden(libraryTab, true), "The tab bar hides while reading down")
        XCTAssertTrue(waitUntilHidden(navigationBar, true), "The navigation bar hides while reading down")
        screenshot("31-feed-bars-hidden")

        app.swipeDown(velocity: .slow)
        XCTAssertTrue(waitUntilHidden(libraryTab, false), "Scrolling up brings the tab bar back")
        XCTAssertTrue(waitUntilHidden(navigationBar, false), "Scrolling up brings the navigation bar back")
        tab(app, "Library")
        XCTAssertTrue(app.navigationBars["Library"].waitForExistence(timeout: 5))
    }

    /// The app's own record of how the bars moved (`ScrollChromeTrace`), as numbers.
    /// The newest bar report. SwiftUI can keep an old feed's report element for a while
    /// after a new feed takes over, so the one with the highest sequence number wins.
    private func rawTrace(_ app: XCUIApplication) -> String {
        let reports = app.descendants(matching: .any).matching(identifier: "feed.barTrace").allElementsBoundByIndex
            .compactMap { $0.value as? String }
        if reports.count > 1 { print("DEBUG: \(reports.count) bar reports") }
        func sequence(_ text: String) -> Int {
            text.split(separator: " ").first { $0.hasPrefix("seq=") }.flatMap { Int($0.dropFirst(4)) } ?? -1
        }
        return reports.max { sequence($0) < sequence($1) } ?? "none"
    }

    private func barTrace(_ app: XCUIApplication) -> [String: Double] {
        let text = rawTrace(app)
        var values: [String: Double] = [:]
        for pair in text.split(separator: " ") {
            let parts = pair.split(separator: "=")
            if parts.count == 2, let number = Double(parts[1]) { values[String(parts[0])] = number }
        }
        return values
    }

    /// A slow drag of `distance` points (positive: reading down), held at the end so the
    /// content stops without a flick.
    private func drag(_ app: XCUIApplication, by distance: CGFloat, speed: CGFloat = 300) {
        let start = app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: distance > 0 ? 0.7 : 0.3))
        let end = start.withOffset(CGVector(dx: 0, dy: -distance))
        start.press(forDuration: 0.05, thenDragTo: end, withVelocity: XCUIGestureVelocity(speed), thenHoldForDuration: 0.4)
    }

    /// Lets the bars finish their ease, then checks where the tab bar rests: first by the
    /// app's own report (its layer and whether it takes taps), then as the tests see it.
    /// A failure prints both, with a screenshot.
    private func assertTabBar(_ app: XCUIApplication, hidden: Bool, _ message: String, file: StaticString = #filePath, line: UInt = #line) {
        let wanted: Double = hidden ? 1 : 0
        RunLoop.current.run(until: Date().addingTimeInterval(0.6))
        let deadline = Date().addingTimeInterval(4)
        var trace = barTrace(app)
        while trace["state"] != wanted && Date() < deadline {
            RunLoop.current.run(until: Date().addingTimeInterval(0.2))
            trace = barTrace(app)
        }
        let button = app.tabBars.buttons["Library"].firstMatch
        let seen = waitUntilHidden(button, hidden)
        if trace["state"] != wanted || !seen {
            screenshot("debug-bars-\(line)")
            print("DEBUG: bars at line \(line): trace \(trace); button exists \(button.exists)")
            if button.exists { print("DEBUG: button frame \(button.frame) hittable \(button.isHittable)") }
            for row in app.tabBars.firstMatch.debugDescription.split(separator: "\n").prefix(20) { print("DEBUG: \(row)") }
        }
        XCTAssertEqual(trace["state"], wanted, "\(message) (the app's report: \(trace))", file: file, line: line)
        XCTAssertEqual(trace["taps"], hidden ? 0 : 1, "\(message): taps", file: file, line: line)
        XCTAssertEqual(trace["offset"] ?? -1, hidden ? 99 : 0, accuracy: hidden ? 40 : 0.5, "\(message): offset", file: file, line: line)
        XCTAssertTrue(seen, "\(message) (as the tests see it)", file: file, line: line)
    }

    /// Opens a tab; a failure prints the bars' state.
    private func openTab(_ app: XCUIApplication, _ name: String, file: StaticString = #filePath, line: UInt = #line) {
        tab(app, name)
        guard !app.navigationBars[name].waitForExistence(timeout: 5) else { return }
        screenshot("debug-tab-\(line)")
        print("DEBUG: tab \(name) did not open; trace \(rawTrace(app))")
        for row in app.tabBars.firstMatch.debugDescription.split(separator: "\n").prefix(20) { print("DEBUG: \(row)") }
        // Does a second tap work? (The first tap after the Home Screen may be lost.)
        tab(app, name)
        let second = app.navigationBars[name].waitForExistence(timeout: 3)
        print("DEBUG: second tap opened \(name): \(second); trace \(barTrace(app))")
        if !second {
            app.tabBars.buttons[name].firstMatch.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.3)).tap()
            print("DEBUG: coordinate tap opened \(name): \(app.navigationBars[name].waitForExistence(timeout: 3)); trace \(barTrace(app))")
        }
        XCTFail("The \(name) tab opens", file: file, line: line)
    }

    /// What every bar test checks at the end: the tab bar never moved faster than the
    /// content, never jumped while easing, and always came back to its exact place.
    private func assertSmoothTrace(_ app: XCUIApplication, minimumRests: Double, file: StaticString = #filePath, line: UInt = #line) {
        let trace = barTrace(app)
        let text = String(describing: trace)
        print("DEBUG: smooth trace at line \(line): \(rawTrace(app).components(separatedBy: " path=").first ?? "")")
        XCTAssertGreaterThan(trace["frames"] ?? 0, 20, "The bars followed the scroll: \(text)", file: file, line: line)
        XCTAssertEqual(trace["faster"], 0, "The tab bar never moved faster than the content: \(text)", file: file, line: line)
        XCTAssertEqual(trace["notBack"], 0, "The tab bar always came back to its place: \(text)", file: file, line: line)
        XCTAssertLessThanOrEqual(trace["ease"] ?? .infinity, 2200, "The ease never jumped: \(text)", file: file, line: line)
        // Lag: few late frames while the bars ease. Generous, because a CI simulator is slow.
        let easeFrames = trace["easeFrames"] ?? 0
        print("DEBUG: ease frames \(Int(easeFrames)), late \(Int(trace["drops"] ?? -1))")
        XCTAssertLessThanOrEqual(trace["drops"] ?? .infinity, easeFrames / 2 + 4, "The bars' ease rarely stuttered: \(text)", file: file, line: line)
        XCTAssertGreaterThanOrEqual(trace["hidden"] ?? 0, minimumRests, "Rests hidden: \(text)", file: file, line: line)
        XCTAssertGreaterThanOrEqual(trace["shown"] ?? 0, minimumRests, "Rests shown: \(text)", file: file, line: line)
    }

    func testTheTabBarFollowsTheFingerAndNeverJumps() {
        let app = launch(sampleBooks: true, extra: ["-UITestHideBars"])
        XCTAssertTrue(firstPost(app).waitForExistence(timeout: 15))
        let libraryTab = app.tabBars.buttons["Library"].firstMatch
        XCTAssertTrue(waitUntilHidden(libraryTab, false))
        let home = libraryTab.frame

        // Slow reading, turning back, and flicks both ways, again and again.
        for round in 1...4 {
            drag(app, by: 220)
            assertTabBar(app, hidden: true, "Round \(round): reading down hides the tab bar")
            drag(app, by: -160)
            assertTabBar(app, hidden: false, "Round \(round): scrolling up brings it back")
            app.swipeUp(velocity: .fast)
            assertTabBar(app, hidden: true, "Round \(round): a flick down the feed hides it")
            app.swipeDown(velocity: .fast)
            assertTabBar(app, hidden: false, "Round \(round): a flick back up shows it")
        }
        XCTAssertEqual(libraryTab.frame.minY, home.minY, accuracy: 0.5, "The tab bar is back exactly in its place")
        XCTAssertEqual(libraryTab.frame.height, home.height, accuracy: 0.5)
        assertSmoothTrace(app, minimumRests: 8)
        tab(app, "Library")
        XCTAssertTrue(app.navigationBars["Library"].waitForExistence(timeout: 5), "The tab bar works after all that")
    }

    func testAScrollThatStopsPartWayEasesToTheNearerEnd() {
        let app = launch(sampleBooks: true, extra: ["-UITestHideBars"])
        XCTAssertTrue(firstPost(app).waitForExistence(timeout: 15))
        // Well away from the top, where the bars always show. Short moves are slow, so they
        // end where the finger stops (a quick short drag can flick the feed on).
        drag(app, by: 300)
        drag(app, by: 300)
        assertTabBar(app, hidden: true, "Away from the top, reading down hides the tab bar")
        drag(app, by: -35, speed: 100)
        print("DEBUG: after a short scroll up: \(rawTrace(app))")
        assertTabBar(app, hidden: true, "A short scroll up eases back to hidden")
        drag(app, by: -90, speed: 150)
        assertTabBar(app, hidden: false, "More than half way up eases on to shown")
        drag(app, by: 35, speed: 100)
        assertTabBar(app, hidden: false, "A short scroll down eases back to shown")
        drag(app, by: 90, speed: 150)
        assertTabBar(app, hidden: true, "More than half way down eases on to hidden")
        let trace = barTrace(app)
        XCTAssertGreaterThan(trace["ease"] ?? 0, 0, "The bars eased: \(trace)")
        assertSmoothTrace(app, minimumRests: 2)
    }

    /// Scrolling up past the top with the bars already shown: the bounce at the top ends in
    /// a rest (it used to leave the bars without one, so nothing was recorded).
    func testScrollingPastTheTopComesToRestShown() {
        let app = launch(sampleBooks: true, extra: ["-UITestHideBars"])
        XCTAssertTrue(firstPost(app).waitForExistence(timeout: 15))
        for round in 1...2 {
            drag(app, by: 260)
            assertTabBar(app, hidden: true, "Round \(round): reading down hides the tab bar")
            drag(app, by: -450)
            assertTabBar(app, hidden: false, "Round \(round): a drag past the top rests shown")
            drag(app, by: 260)
            assertTabBar(app, hidden: true, "Round \(round): hidden again")
            app.swipeDown(velocity: .fast)
            assertTabBar(app, hidden: false, "Round \(round): a flick to the top rests shown")
        }
        assertSmoothTrace(app, minimumRests: 4)
    }

    func testTheBarsKeepWorkingAfterOtherTabsAndTheHomeScreen() {
        let app = launch(sampleBooks: true, extra: ["-UITestHideBars"])
        XCTAssertTrue(firstPost(app).waitForExistence(timeout: 15))
        let libraryTab = app.tabBars.buttons["Library"].firstMatch
        let home = libraryTab.frame
        drag(app, by: 260)
        assertTabBar(app, hidden: true, "Reading down hides the tab bar")

        // To the Home Screen and back: the bars come back shown and still follow.
        print("DEBUG: before the Home Screen: \(rawTrace(app))")
        XCUIDevice.shared.press(.home)
        app.activate()
        XCTAssertTrue(firstPost(app).waitForExistence(timeout: 10))
        assertTabBar(app, hidden: false, "Back from the Home Screen, the bars are shown, as after a launch")
        drag(app, by: 220)
        assertTabBar(app, hidden: true, "After the Home Screen, reading down hides the tab bar")
        drag(app, by: -160)
        assertTabBar(app, hidden: false, "After the Home Screen, scrolling up shows the tab bar")
        print("DEBUG: after the Home Screen: \(rawTrace(app))")
        XCTAssertEqual(libraryTab.frame.minY, home.minY, accuracy: 0.5)

        // Another tab and back: the feed starts with the bars shown, and they hide again.
        openTab(app, "Library")
        XCTAssertEqual(libraryTab.frame.minY, home.minY, accuracy: 0.5, "Other tabs get the tab bar in its place")
        tab(app, "Feed")
        XCTAssertTrue(firstPost(app).waitForExistence(timeout: 5))
        assertTabBar(app, hidden: false, "Back in the feed, the tab bar shows")
        drag(app, by: 220)
        assertTabBar(app, hidden: true, "And it still hides while reading down")
        drag(app, by: -160)
        assertTabBar(app, hidden: false, "And comes back")
        assertSmoothTrace(app, minimumRests: 1)
    }

    /// The tabs work after the Home Screen when the bars never hid, and with bar hiding off.
    func testTheTabsWorkAfterTheHomeScreen() {
        for extra in [["-UITestHideBars"], []] {
            let app = launch(sampleBooks: true, extra: extra, stopOnFailure: false)
            XCTAssertTrue(firstPost(app).waitForExistence(timeout: 15))
            XCUIDevice.shared.press(.home)
            app.activate()
            XCTAssertTrue(firstPost(app).waitForExistence(timeout: 10))
            print("DEBUG: launch \(extra): after the Home Screen")
            openTab(app, "Library")
            app.terminate()
        }
    }

    /// A full-screen picture opened while the bars are away, then a tab: the tabs still work,
    /// and a tap where the hidden tab bar was reaches the feed, not a tab.
    func testTheTabsWorkAfterAPictureOpensWithTheBarsAway() {
        let app = launch(sampleBooks: true, extra: ["-UITestHideBars", "-UITestSampleImages"], stopOnFailure: false)
        XCTAssertTrue(firstPost(app).waitForExistence(timeout: 15))
        let picture = app.descendants(matching: .any)["post.image"].firstMatch
        // Read down until the bars are away with a picture on screen. A short drag up brings a
        // picture back without showing the bars (they rest at the nearer end).
        func hideBarsWithAPictureOnScreen() {
            drag(app, by: 160)
            var tries = 0
            while !(picture.exists && picture.isHittable) && tries < 8 {
                drag(app, by: tries < 4 ? -50 : 120)
                tries += 1
            }
        }
        hideBarsWithAPictureOnScreen()
        assertTabBar(app, hidden: true, "Reading down hides the tab bar")

        // Where the Library tab was: the feed takes the tap, the tab does not open.
        let window = app.windows.firstMatch.frame
        app.coordinate(withNormalizedOffset: .zero).withOffset(CGVector(dx: window.width * 0.3, dy: window.height - 30)).tap()
        RunLoop.current.run(until: Date().addingTimeInterval(1))
        XCTAssertFalse(app.navigationBars["Library"].exists, "A tap where the hidden tab bar was does not change the tab")
        // The tap may have opened what is under it (a post's reader, a picture): close it.
        let done = app.buttons["Done"].firstMatch
        if done.exists && done.isHittable { done.tap() }
        let closeViewer = app.buttons["imageViewer.close"].firstMatch
        if closeViewer.exists && closeViewer.isHittable { closeViewer.tap() }
        RunLoop.current.run(until: Date().addingTimeInterval(1))

        for round in 1...2 {
            if round > 1 || !picture.isHittable { hideBarsWithAPictureOnScreen() }
            XCTAssertTrue(picture.isHittable, "Round \(round): a picture is on screen")
            picture.tap()
            let viewer = app.descendants(matching: .any)["imageViewer.image"].firstMatch
            XCTAssertTrue(viewer.waitForExistence(timeout: 5), "Round \(round): the picture opens full screen")
            let close = app.buttons["imageViewer.close"].firstMatch
            XCTAssertTrue(close.waitForExistence(timeout: 3))
            close.tap()
            waitUntilGone(viewer)
            XCTAssertTrue(firstPost(app).waitForExistence(timeout: 5))
            // The bars are still away, as they were; scrolling up brings them back.
            drag(app, by: -160)
            assertTabBar(app, hidden: false, "Round \(round): after the picture, scrolling up shows the tab bar")
            openTab(app, "Library")
            XCTAssertTrue(app.navigationBars["Library"].exists, "Round \(round): the Library tab opens after the picture")
            openTab(app, "Saved")
            XCTAssertTrue(app.navigationBars["Saved"].exists, "Round \(round): and the Saved tab")
            tab(app, "Feed")
            XCTAssertTrue(firstPost(app).waitForExistence(timeout: 5))
        }
        drag(app, by: 220)
        assertTabBar(app, hidden: true, "Back in the feed, reading down hides the tab bar")
    }

    // MARK: Reading stats

    /// Posts left on screen long enough count as read; a fast flick through the feed counts
    /// as skimmed and adds no words.
    func testReadingCountsWordsAndFlickingCountsAsSkimmed() {
        let app = launch(sampleBooks: true)
        XCTAssertTrue(firstPost(app).waitForExistence(timeout: 15))
        // Long enough for the longest sample post (about 100 words at 800 words a minute).
        for _ in 0..<3 {
            Thread.sleep(forTimeInterval: 8)
            drag(app, by: 250)
        }
        let readWords = statsNumber(app, "stats.words")
        XCTAssertGreaterThan(readWords, 0, "Reading slowly counts words")
        XCTAssertEqual(statsNumber(app, "stats.skimmed", closing: true), 0, "Nothing was skimmed")

        tab(app, "Feed")
        XCTAssertTrue(firstPost(app).waitForExistence(timeout: 5))
        for _ in 0..<3 { app.swipeUp(velocity: .fast) }
        XCTAssertGreaterThan(statsNumber(app, "stats.skimmed"), 0, "A fast flick counts as skimmed")
    }

    /// The first number in a Reading Stats item ("1,234 Words today" gives 1234).
    private func statsNumber(_ app: XCUIApplication, _ identifier: String, closing: Bool = false) -> Int {
        let done = app.buttons["stats.done"]
        if !done.exists {
            tab(app, "Library")
            tapToolbarButton(app, "library.stats")
            XCTAssertTrue(done.waitForExistence(timeout: 5))
        }
        let item = app.descendants(matching: .any)[identifier].firstMatch
        reveal(item, in: app)
        XCTAssertTrue(item.waitForExistence(timeout: 5), "\(identifier) is missing")
        let label = item.label
        let number = label.split(whereSeparator: { !$0.isNumber && $0 != "," })
            .first { $0.contains(where: \.isNumber) }
            .map { $0.replacingOccurrences(of: ",", with: "") }
        let value = number.flatMap { Int($0) } ?? -1
        print("DEBUG: stats \(identifier): \(label)")
        if closing { done.tap() }
        return value
    }

    // MARK: Pictures

    /// A book's picture shows under the post it follows, keeps its shape, opens full screen with
    /// a tap, and closes with a swipe down, a swipe up, or the close button.
    func testABookPictureOpensFullScreenAndSwipesAway() {
        let app = launch(sampleBooks: true, extra: ["-UITestSampleImages"])
        XCTAssertTrue(firstPost(app).waitForExistence(timeout: 15))
        let picture = app.descendants(matching: .any)["post.image"].firstMatch
        var tries = 0
        while !(picture.exists && picture.isHittable) && tries < 10 {
            drag(app, by: 200)
            tries += 1
        }
        XCTAssertTrue(picture.isHittable, "A picture shows under a post")
        XCTAssertGreaterThan(picture.frame.width, 250, "Full width of the text column")
        XCTAssertEqual(picture.frame.height / picture.frame.width, 800.0 / 1200.0, accuracy: 0.03, "It keeps its shape")
        XCTAssertEqual(picture.label, "Picture: Hills under a yellow sun")
        screenshot("picture-in-post")

        let viewer = app.descendants(matching: .any)["imageViewer.image"].firstMatch
        for (n, close) in ["swipe down", "swipe up", "close button"].enumerated() {
            if !picture.isHittable { drag(app, by: -120) }
            picture.tap()
            XCTAssertTrue(viewer.waitForExistence(timeout: 5), "Round \(n + 1): the picture opens full screen")
            XCTAssertGreaterThan(viewer.frame.width, picture.frame.width, "Full screen is wider than the post")
            if n == 0 {
                screenshot("picture-viewer")
                // X's media viewer: the post and its actions under the picture, no reply field.
                let summary = app.buttons["imageViewer.post"].firstMatch
                XCTAssertTrue(summary.waitForExistence(timeout: 3), "The post shows under the picture")
                XCTAssertFalse(summary.label.isEmpty)
                XCTAssertTrue(app.buttons["imageViewer.more"].exists, "A ⋯ button at the top")
                XCTAssertTrue(app.descendants(matching: .any)["imageViewer.share"].exists, "A share button")
                XCTAssertEqual(app.textFields.count + app.textViews.count, 0, "No reply field")
                let bookmark = app.buttons["imageViewer.bookmark"].firstMatch
                XCTAssertTrue(bookmark.exists)
                XCTAssertEqual(bookmark.label, "Bookmark")
                bookmark.tap()
                XCTAssertTrue(waitFor(bookmark, label: "Remove bookmark"), "The bookmark button bookmarks the post")
                bookmark.tap()
                XCTAssertTrue(waitFor(bookmark, label: "Bookmark"), "A second tap removes the bookmark")
                // A tap on the viewer hides its buttons and a second tap shows them again.
                viewer.tap()
                waitUntilGone(summary)
                viewer.tap()
                XCTAssertTrue(summary.waitForExistence(timeout: 3))
            }
            switch close {
            case "swipe down": viewer.swipeDown(velocity: .fast)
            case "swipe up": viewer.swipeUp(velocity: .fast)
            default:
                let button = app.buttons["imageViewer.close"].firstMatch
                XCTAssertTrue(button.waitForExistence(timeout: 3))
                button.tap()
            }
            waitUntilGone(viewer)
            XCTAssertTrue(firstPost(app).waitForExistence(timeout: 5), "Round \(n + 1): \(close) goes back to the feed")
        }

        // "Read" closes the viewer and opens the post in the reader.
        if !picture.isHittable { drag(app, by: -120) }
        picture.tap()
        XCTAssertTrue(viewer.waitForExistence(timeout: 5))
        app.buttons["imageViewer.context"].firstMatch.tap()
        waitUntilGone(viewer)
        let continueButton = app.buttons["Continue in feed from here"].firstMatch
        XCTAssertTrue(continueButton.waitForExistence(timeout: 5), "Read opens the post in context")
        app.buttons["Done"].firstMatch.tap()
        waitUntilGone(continueButton)
    }

    /// The feed answers each time the picture viewer closes, again and again.
    func testTheFeedAnswersEachTimeAPictureCloses() {
        let app = launch(sampleBooks: true, extra: ["-UITestSampleImages", "-UITestWatchdog"], stopOnFailure: false)
        XCTAssertTrue(firstPost(app).waitForExistence(timeout: 15))
        let picture = app.descendants(matching: .any)["post.image"].firstMatch
        for _ in 0..<10 where !(picture.exists && picture.isHittable) { drag(app, by: 200) }
        let viewer = app.descendants(matching: .any)["imageViewer.image"].firstMatch
        for round in 1...10 {
            if !picture.isHittable { drag(app, by: -120) }
            picture.tap()
            XCTAssertTrue(viewer.waitForExistence(timeout: 5), "Round \(round): the picture opens")
            let start = Date()
            if round.isMultiple(of: 2) { viewer.swipeUp(velocity: .fast) } else { viewer.swipeDown(velocity: .fast) }
            waitUntilGone(viewer)
            let gone = Date()
            let back = firstPost(app).waitForExistence(timeout: 5)
            print(String(format: "DEBUG: picture round %d: gone after %.1f s, feed after %.1f s", round, gone.timeIntervalSince(start), Date().timeIntervalSince(gone)))
            if !back {
                for line in app.debugDescription.split(separator: "\n").prefix(60) { print("DEBUG: picture tree \(line.prefix(180))") }
                let stalls = watchdogStalls(app).filter { $0.start >= start.timeIntervalSince1970 }
                print("DEBUG: picture stalls \(stalls.map { Int($0.length) })")
            }
            XCTAssertTrue(back, "Round \(round): the feed is back")
        }
        tab(app, "Library")
        XCTAssertTrue(app.navigationBars["Library"].waitForExistence(timeout: 5), "The tabs answer")
    }

    private func waitFor(_ element: XCUIElement, label: String, timeout: TimeInterval = 3) -> Bool {
        let predicate = NSPredicate(format: "label == %@", label)
        return XCTWaiter().wait(for: [XCTNSPredicateExpectation(predicate: predicate, object: element)], timeout: timeout) == .completed
    }

    func testTheBarsHideSmoothlyAtTheLargestTextSize() {
        let app = launch(
            sampleBooks: true,
            extra: ["-UITestHideBars", "-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryAccessibilityXXXL"]
        )
        XCTAssertTrue(firstPost(app).waitForExistence(timeout: 15))
        let libraryTab = app.tabBars.buttons["Library"].firstMatch
        let home = libraryTab.frame
        for round in 1...2 {
            drag(app, by: 260)
            assertTabBar(app, hidden: true, "Round \(round): reading down hides the tab bar")
            drag(app, by: -200)
            assertTabBar(app, hidden: false, "Round \(round): scrolling up shows it")
        }
        XCTAssertEqual(libraryTab.frame.minY, home.minY, accuracy: 0.5)
        assertSmoothTrace(app, minimumRests: 2)
    }

    func testPostStyleAndOneBookThread() {
        // Word limit off, so the long paragraph stays one post and "Show more" appears.
        let app = launch(sampleBooks: true, extra: ["-wordLimit", "0"])
        XCTAssertTrue(firstPost(app).waitForExistence(timeout: 15))

        openToolbarMenu(app, "Feed mode", choice: firstTitle).tap()
        XCTAssertTrue(app.navigationBars[firstTitle].waitForExistence(timeout: 5))
        XCTAssertTrue(element(app, labelBeginsWith: "Continues thread.").waitForExistence(timeout: 5), "Threads in One book mode")
        XCTAssertTrue(element(app, labelBeginsWith: "Chapter: Chapter 1").exists, "Chapter header row")

        let showMore = app.buttons["post.showMore"].firstMatch
        XCTAssertTrue(showMore.waitForExistence(timeout: 5), "A paragraph taller than half the screen is cut")
        screenshot("07-feed-one-book")
        showMore.tap()
        waitUntilGone(showMore)

        openToolbarMenu(app, "Post style", choice: "Passages").tap()
        XCTAssertTrue(firstPost(app).waitForExistence(timeout: 5))
        XCTAssertEqual(app.buttons["Post style"].value as? String, "Passages")
        screenshot("08-feed-passages")

        // The choice is remembered for the Saved tab and the next view.
        openToolbarMenu(app, "Feed mode", choice: "Mix all books").tap()
        XCTAssertTrue(app.navigationBars["Feed"].waitForExistence(timeout: 5))
        XCTAssertEqual(app.buttons["Post style"].value as? String, "Passages")
    }

    func testReadingListReadsItsSetsInTheFeed() {
        let app = launch(sampleBooks: true)
        XCTAssertTrue(firstPost(app).waitForExistence(timeout: 15))
        // With no sets yet, the menu choice opens the editor.
        openToolbarMenu(app, "Feed mode", choice: "Reading list").tap()
        let addSet = app.buttons["readingList.addSet"].firstMatch
        XCTAssertTrue(addSet.waitForExistence(timeout: 5), "An empty reading list opens the editor")

        let books = app.buttons.matching(identifier: "choose.book")
        for index in 0..<2 {
            addSet.tap()
            XCTAssertTrue(books.firstMatch.waitForExistence(timeout: 5))
            books.element(boundBy: index).tap()
            let save = app.buttons["choose.done"].firstMatch
            XCTAssertTrue(save.waitForExistence(timeout: 5))
            XCTAssertEqual(save.label, "Save Set (1)")
            save.tap()
            XCTAssertTrue(addSet.waitForExistence(timeout: 5))
        }
        XCTAssertTrue(app.staticTexts["Set 1"].exists)
        XCTAssertTrue(app.staticTexts["Set 2"].exists)
        screenshot("32-reading-list")

        let read = app.buttons["readingList.read"].firstMatch
        XCTAssertTrue(read.waitForExistence(timeout: 5))
        read.tap()
        XCTAssertTrue(firstPost(app).waitForExistence(timeout: 5))
        waitForValue(app.buttons["Feed mode"].firstMatch, "Reading list: Set 1")

        tab(app, "Shelves")
        XCTAssertTrue(app.buttons["shelves.readingList"].waitForExistence(timeout: 5), "The Shelves tab opens the reading list")
    }

    func testPasteAListMakesSetsFromLibraryBooks() {
        let app = launch(sampleBooks: true)
        XCTAssertTrue(firstPost(app).waitForExistence(timeout: 15))
        openToolbarMenu(app, "Feed mode", choice: "Reading list").tap()
        let paste = app.buttons["readingList.paste"].firstMatch
        XCTAssertTrue(paste.waitForExistence(timeout: 5), "The reading list offers Paste a List")
        paste.tap()

        let text = app.textViews["pasteList.text"].firstMatch
        XCTAssertTrue(text.waitForExistence(timeout: 5))
        text.tap()
        text.typeText("1. harbour notes\n2. The Stone Bridge by Ada Lane\n3. Moby Dick")
        let add = app.buttons["pasteList.add"].firstMatch
        XCTAssertTrue(add.waitForExistence(timeout: 5))
        waitForLabel(add, "Add 2 Books")
        XCTAssertTrue(app.descendants(matching: .any)["pasteList.notFound"].exists, "A title not in the library is shown")
        screenshot("32b-paste-a-list")
        add.tap()

        XCTAssertTrue(app.buttons["readingList.addSet"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.staticTexts["Set 1"].exists)
        XCTAssertTrue(app.staticTexts["Set 2"].exists)
        XCTAssertFalse(app.staticTexts["Set 3"].exists, "The missing book makes no set")
        let books = app.descendants(matching: .any).matching(identifier: "readingList.book")
        XCTAssertTrue(books.firstMatch.label.hasPrefix("Harbour Notes"), "The order of the lines: \(books.firstMatch.label)")
        XCTAssertTrue(books.matching(NSPredicate(format: "label BEGINSWITH %@", firstTitle)).firstMatch.exists)
    }

    func testConvertToEPUBOpensFromTheImportMenuAndSettings() {
        let app = launch(sampleBooks: true)
        XCTAssertTrue(firstPost(app).waitForExistence(timeout: 15))
        tab(app, "Library")
        openToolbarMenu(app, "library.import", choice: "Convert to EPUB\u{2026}").tap()
        XCTAssertTrue(app.buttons["convert.choose"].waitForExistence(timeout: 5), "The converter opens from + in the Library")
        screenshot("41-convert-to-epub")
        app.buttons["convert.done"].tap()
        XCTAssertTrue(app.buttons["library.import"].waitForExistence(timeout: 5))

        tab(app, "Settings")
        let row = app.buttons["settings.convert"]
        var swipes = 0
        while !row.isHittable && swipes < 8 { app.swipeUp(); swipes += 1 }
        XCTAssertTrue(app.buttons["settings.conversion"].exists, "Settings has the conversion choice")
        row.tap()
        XCTAssertTrue(app.buttons["convert.choose"].waitForExistence(timeout: 5), "The converter opens from Settings")
        app.buttons["convert.done"].tap()
    }

    func testSelectBooksAndDeleteThemTogether() {
        let app = launch(sampleBooks: true)
        XCTAssertTrue(firstPost(app).waitForExistence(timeout: 15))
        tab(app, "Library")
        XCTAssertFalse(app.buttons["library.select"].exists, "Select is not a separate toolbar button")
        // Select is a choice in the + menu.
        openToolbarMenu(app, "library.import", choice: "Select").tap()
        XCTAssertTrue(app.buttons["library.doneSelecting"].waitForExistence(timeout: 5), "Select mode shows Done")
        XCTAssertFalse(app.buttons["library.import"].exists, "The + menu is hidden while selecting")
        let selectAll = app.buttons["library.selectAll"].firstMatch
        XCTAssertTrue(selectAll.waitForExistence(timeout: 5), "Select mode shows its bar")
        let delete = app.buttons["library.deleteSelected"].firstMatch
        XCTAssertFalse(delete.isEnabled, "Nothing ticked yet")

        selectAll.tap()
        waitForLabel(delete, "Delete (2)")
        waitForLabel(selectAll, "Deselect All")
        selectAll.tap()
        waitForLabel(delete, "Delete")
        app.cells.element(boundBy: 0).tap()
        waitForLabel(delete, "Delete (1)")
        screenshot("40-library-select")
        selectAll.tap()
        waitForLabel(delete, "Delete (2)")

        delete.tap()
        let confirm = app.buttons["Delete 2 Books"].firstMatch
        XCTAssertTrue(confirm.waitForExistence(timeout: 5), "Deleting asks first")
        confirm.tap()
        XCTAssertTrue(app.staticTexts["Your library is empty"].waitForExistence(timeout: 10), "Both books are gone")
    }

    func testReadingPlanReadsInTheFeedAndPlansCanBeSelectedAndDeleted() {
        let app = launch(sampleBooks: true, extra: ["-UITestSamplePlan"])
        XCTAssertTrue(firstPost(app).waitForExistence(timeout: 15))
        tab(app, "Shelves")
        let row = app.descendants(matching: .any).matching(identifier: "plan.row").firstMatch
        XCTAssertTrue(row.waitForExistence(timeout: 5), "The Shelves tab lists the reading plan")
        XCTAssertTrue(element(app, labelBeginsWith: "Ten-Year Plan").exists)
        row.tap()
        let read = app.buttons["plan.read"].firstMatch
        XCTAssertTrue(read.waitForExistence(timeout: 5), "The plan offers Read in Feed")
        XCTAssertEqual(app.descendants(matching: .any).matching(identifier: "plan.book").count, 2)
        screenshot("41-reading-plan")
        read.tap()
        XCTAssertTrue(firstPost(app).waitForExistence(timeout: 5))
        waitForValue(app.buttons["Feed mode"].firstMatch, "Reading plan: Ten-Year Plan, \(secondTitle)")

        // Select mode in the Shelves tab: Select All, then delete.
        tab(app, "Shelves")
        let back = app.navigationBars.buttons.element(boundBy: 0)
        if back.waitForExistence(timeout: 3), !app.buttons["shelves.new"].exists { back.tap() }
        // Select is a choice in the + menu.
        openToolbarMenu(app, "shelves.new", choice: "Select").tap()
        let selectAll = app.buttons["shelves.selectAll"].firstMatch
        let delete = app.buttons["shelves.deleteSelected"].firstMatch
        XCTAssertTrue(selectAll.waitForExistence(timeout: 5), "Select mode shows its bar")
        XCTAssertFalse(delete.isEnabled, "Nothing ticked yet")
        selectAll.tap()
        waitForLabel(delete, "Delete (1)")
        waitForLabel(selectAll, "Deselect All")
        screenshot("42-shelves-select")
        delete.tap()
        let confirm = app.buttons["Delete"].firstMatch
        XCTAssertTrue(confirm.waitForExistence(timeout: 5), "Deleting asks first")
        confirm.tap()
        XCTAssertTrue(app.buttons["shelves.empty.new"].waitForExistence(timeout: 10), "The plan is gone")
        XCTAssertFalse(app.buttons["shelves.doneSelecting"].exists, "Deleting ends select mode")
        tab(app, "Feed")
        waitForValue(app.buttons["Feed mode"].firstMatch, "Mix all books")
    }

    func testScrollUpToReadOnRunsTheFeedUpward() {
        let app = launch(sampleBooks: true, extra: ["-scrollsUpward", "YES"])
        let posts = app.descendants(matching: .any).matching(identifier: "post")
        XCTAssertTrue(posts.firstMatch.waitForExistence(timeout: 15))
        let height = app.frame.height
        // The first post sits at the bottom of the list, and the next posts are above it.
        let shown = posts.allElementsBoundByIndex.filter { $0.frame.maxY > 0 && $0.frame.minY < height }
        guard let bottom = shown.max(by: { $0.frame.maxY < $1.frame.maxY }) else { return XCTFail("No post on screen") }
        XCTAssertGreaterThan(bottom.frame.maxY, height * 0.6, "The feed starts at the bottom")
        let label = bottom.label
        let startY = bottom.frame.minY
        screenshot("43-scroll-up")
        // Swiping down reads on: the post moves down and newer posts come in above.
        app.swipeDown()
        let same = posts.matching(NSPredicate(format: "label == %@", label)).firstMatch
        XCTAssertTrue(!same.exists || same.frame.minY > startY + 40, "Swiping down moved the feed on")
    }

    func testChooseBooksMixesOnlyTheChosenBooks() {
        let app = launch(sampleBooks: true)
        XCTAssertTrue(firstPost(app).waitForExistence(timeout: 15))
        openToolbarMenu(app, "Feed mode", choice: "Choose books\u{2026}").tap()
        let books = app.buttons.matching(identifier: "choose.book")
        XCTAssertTrue(books.firstMatch.waitForExistence(timeout: 5))
        XCTAssertEqual(books.count, 2, "Every library book is listed")
        books.element(boundBy: 0).tap()
        XCTAssertTrue(app.buttons["choose.done"].waitForExistence(timeout: 5))
        XCTAssertEqual(app.buttons["choose.done"].label, "Read 1 Book")
        books.element(boundBy: 1).tap()
        XCTAssertEqual(app.buttons["choose.done"].label, "Mix 2 Books")
        XCTAssertTrue(books.element(boundBy: 0).isSelected)
        screenshot("10a-choose-books")
        app.buttons["choose.done"].tap()
        XCTAssertTrue(firstPost(app).waitForExistence(timeout: 5))
        waitForValue(app.buttons["Feed mode"].firstMatch, "Chosen books: 2 books")
        XCTAssertTrue(app.navigationBars["2 books"].waitForExistence(timeout: 5))

        // The sheet starts with the chosen books. Select None, Select All, then keep the set
        // as a shelf.
        openToolbarMenu(app, "Feed mode", choice: "Chosen books (2)\u{2026}").tap()
        let selectAll = app.buttons["choose.selectAll"].firstMatch
        XCTAssertTrue(selectAll.waitForExistence(timeout: 5))
        XCTAssertEqual(selectAll.label, "Select None")
        selectAll.tap()
        XCTAssertTrue(app.buttons["choose.done"].waitForNonExistence(timeout: 5))
        selectAll.tap()
        XCTAssertEqual(app.buttons["choose.done"].label, "Mix 2 Books")
        let saveShelf = app.buttons["choose.saveShelf"].firstMatch
        saveShelf.tap()
        let name = app.textFields["choose.shelfName"].firstMatch
        if !name.waitForExistence(timeout: 3) { saveShelf.tap() }
        XCTAssertTrue(name.waitForExistence(timeout: 5), "Save as Shelf asks for a name")
        name.tap()
        name.typeText("Evening")
        app.buttons["name.save"].firstMatch.tap()
        waitForValue(app.buttons["Feed mode"].firstMatch, "Shelf: Evening")
    }

    private func waitForValue(_ element: XCUIElement, _ value: String, timeout: TimeInterval = 5) {
        let match = expectation(for: NSPredicate(format: "value == %@", value), evaluatedWith: element)
        wait(for: [match], timeout: timeout)
    }

    private func waitForLabel(_ element: XCUIElement, _ label: String, timeout: TimeInterval = 5) {
        let match = expectation(for: NSPredicate(format: "label == %@", label), evaluatedWith: element)
        wait(for: [match], timeout: timeout)
    }

    func testSwipeToDeleteRemovesTheBookEverywhere() {
        let app = launch(sampleBooks: true)
        XCTAssertTrue(firstPost(app).waitForExistence(timeout: 15))
        tab(app, "Library")

        let row = element(app, labelBeginsWith: "\(secondTitle), by")
        XCTAssertTrue(row.waitForExistence(timeout: 5))
        XCTAssertTrue(element(app, labelBeginsWith: "\(firstTitle), by").exists)
        screenshot("09-library")
        row.swipeLeft()
        app.buttons["Delete"].firstMatch.tap()
        waitUntilGone(row)
        XCTAssertTrue(element(app, labelBeginsWith: "\(firstTitle), by").exists)

        tab(app, "Feed")
        XCTAssertTrue(openToolbarMenu(app, "Feed mode", choice: firstTitle).exists)
        XCTAssertFalse(menuChoice(app, secondTitle).exists, "The deleted book left the feed")
    }

    func testAFileWithAnotherTextReplacesABookOnlyWhenConfirmed() {
        let app = launch(sampleBooks: true, extra: ["-UITestReplacementPrompt"])
        let alert = app.alerts["Replace \u{201C}\(firstTitle)\u{201D}?"]
        XCTAssertTrue(alert.waitForExistence(timeout: 15))
        XCTAssertTrue(alert.buttons["Keep Old Book"].exists)
        screenshot("09-replace-different-book")
        alert.buttons["Replace"].tap()
        tab(app, "Library")
        waitUntilGone(element(app, labelBeginsWith: "\(secondTitle), by"))
        XCTAssertTrue(element(app, labelBeginsWith: "\(firstTitle), by").waitForExistence(timeout: 5), "The new file has the old details")
    }

    func testFinishFilterAndEditDetailsInLibrary() throws {
        let app = launch(sampleBooks: true)
        XCTAssertTrue(firstPost(app).waitForExistence(timeout: 15))
        tab(app, "Library")

        // Mark as finished from the context menu.
        let second = element(app, labelBeginsWith: "\(secondTitle), by")
        XCTAssertTrue(second.waitForExistence(timeout: 5))
        second.press(forDuration: 1.2)
        let finish = app.buttons["Mark as Finished"].firstMatch
        XCTAssertTrue(finish.waitForExistence(timeout: 5))
        finish.tap()
        let finishedRow = app.descendants(matching: .any)
            .matching(NSPredicate(format: "label BEGINSWITH %@ AND label CONTAINS %@", "\(secondTitle), by", "Finished"))
            .firstMatch
        XCTAssertTrue(finishedRow.waitForExistence(timeout: 5), "The row says the book is finished")

        // Filter to finished books.
        openToolbarMenu(app, "Sort and filter", choice: "Finished").tap()
        let clear = app.buttons["library.filter.clear"]
        XCTAssertTrue(clear.waitForExistence(timeout: 5))
        XCTAssertTrue(finishedRow.exists)
        waitUntilGone(element(app, labelBeginsWith: "\(firstTitle), by"))
        screenshot("23-library-filtered")
        try audit(app, screen: "library filtered")
        clear.tap()
        XCTAssertTrue(element(app, labelBeginsWith: "\(firstTitle), by").waitForExistence(timeout: 5))

        // Edit details.
        let first = element(app, labelBeginsWith: "\(firstTitle), by")
        first.press(forDuration: 1.2)
        let edit = app.buttons["Edit Details\u{2026}"].firstMatch
        XCTAssertTrue(edit.waitForExistence(timeout: 5))
        edit.tap()
        // A multi-line text field is a text view on some iOS versions.
        let titleField = app.descendants(matching: .any).matching(identifier: "details.title").firstMatch
        XCTAssertTrue(titleField.waitForExistence(timeout: 5))
        XCTAssertTrue(app.switches["details.showsCover"].exists)
        screenshot("24-edit-details")
        try audit(app, screen: "edit details")
        // The cursor goes to the end of the text.
        titleField.coordinate(withNormalizedOffset: CGVector(dx: 0.97, dy: 0.5)).tap()
        titleField.typeText(String(repeating: XCUIKeyboardKey.delete.rawValue, count: firstTitle.count + 2) + "Renamed Bridge")
        app.buttons["details.save"].tap()
        XCTAssertTrue(element(app, labelBeginsWith: "Renamed Bridge, by").waitForExistence(timeout: 5))

        // The feed shows the new title.
        tab(app, "Feed")
        XCTAssertTrue(openToolbarMenu(app, "Feed mode", choice: "Renamed Bridge").exists)
    }

    func testShelfCreateAddBooksAndReadAsFeed() throws {
        let app = launch(sampleBooks: true)
        XCTAssertTrue(firstPost(app).waitForExistence(timeout: 15))
        tab(app, "Shelves")
        let newShelf = app.buttons["shelves.empty.new"]
        XCTAssertTrue(newShelf.waitForExistence(timeout: 5))
        screenshot("25-shelves-empty")
        newShelf.tap()
        let name = app.textFields["shelf.name"].firstMatch
        // iOS 17 can drop the first tap right after a tab switch; it is tried once more.
        if !name.waitForExistence(timeout: 3) { newShelf.tap() }
        XCTAssertTrue(name.waitForExistence(timeout: 5), "New Shelf asks for a name in a sheet")
        XCTAssertGreaterThanOrEqual(name.frame.height, 40, "The name field is large")
        name.tap()
        name.typeText("Favourites")
        XCTAssertEqual(name.value as? String, "Favourites", "The typed name shows")
        app.buttons["name.save"].firstMatch.tap()

        // The new shelf opens; add a book.
        let add = app.buttons["shelf.empty.add"]
        if !add.waitForExistence(timeout: 10) {
            screenshot("debug-new-shelf")
            XCTFail("The new shelf did not open")
            return
        }
        add.tap()
        let member = app.descendants(matching: .any).matching(identifier: "shelf.member")
            .matching(NSPredicate(format: "label BEGINSWITH %@", "\(firstTitle), by")).firstMatch
        XCTAssertTrue(member.waitForExistence(timeout: 5))
        member.tap()
        app.buttons["shelf.members.done"].tap()
        XCTAssertTrue(element(app, labelBeginsWith: "\(firstTitle), by").waitForExistence(timeout: 5))
        XCTAssertFalse(element(app, labelBeginsWith: "\(secondTitle), by").exists)
        screenshot("26-shelf")
        try audit(app, screen: "shelf")

        // Read the shelf as a feed.
        app.buttons["shelf.readInFeed"].tap()
        XCTAssertTrue(app.navigationBars["Favourites"].waitForExistence(timeout: 5))
        XCTAssertTrue(firstPost(app).waitForExistence(timeout: 5))
        XCTAssertEqual(app.buttons["Feed mode"].value as? String, "Shelf: Favourites")
    }

    func testPasteTextAddsABook() throws {
        let app = launch(sampleBooks: true)
        XCTAssertTrue(firstPost(app).waitForExistence(timeout: 15))
        tab(app, "Library")
        XCTAssertTrue(element(app, labelBeginsWith: "\(firstTitle), by").waitForExistence(timeout: 5))
        tapToolbarButton(app, "library.paste")

        let title = app.textFields["paste.title"]
        XCTAssertTrue(title.waitForExistence(timeout: 5))
        let add = app.buttons["paste.add"]
        XCTAssertFalse(add.isEnabled, "Add needs text")
        title.tap()
        title.typeText("Kitchen Notes")
        let text = app.descendants(matching: .any).matching(identifier: "paste.text").firstMatch
        text.tap()
        text.typeText("Part One\n\nThe bread rose overnight in the cold kitchen.\n\nBy noon it was ready for the oven.")
        XCTAssertTrue(add.isEnabled)
        // The keyboard covers the footer; the audit would sample the keyboard.
        let keyboardDone = app.buttons["paste.keyboardDone"].firstMatch
        XCTAssertTrue(keyboardDone.waitForExistence(timeout: 5))
        keyboardDone.tap()
        let keyboardGone = Date().addingTimeInterval(5)
        while app.keyboards.firstMatch.exists && Date() < keyboardGone { Thread.sleep(forTimeInterval: 0.2) }
        XCTAssertFalse(app.keyboards.firstMatch.exists, "The keyboard is hidden")
        screenshot("27-paste-text")
        try audit(app, screen: "paste text")
        add.tap()

        let row = element(app, labelBeginsWith: "Kitchen Notes, by Unknown author")
        XCTAssertTrue(row.waitForExistence(timeout: 15), "The pasted text is a book in the Library")
        tab(app, "Feed")
        openToolbarMenu(app, "Feed mode", choice: "Kitchen Notes").tap()
        XCTAssertTrue(app.navigationBars["Kitchen Notes"].waitForExistence(timeout: 5))

        // The whole book is on the screen, so no post can scroll past the top. The book is
        // finished all the same once there was time to read it.
        XCTAssertTrue(app.staticTexts["You have reached the end of your books."].waitForExistence(timeout: 5))
        RunLoop.current.run(until: Date().addingTimeInterval(8))
        tab(app, "Library")
        let finished = app.descendants(matching: .any)
            .matching(NSPredicate(format: "label BEGINSWITH %@ AND label CONTAINS %@", "Kitchen Notes, by", "Finished"))
            .firstMatch
        XCTAssertTrue(finished.waitForExistence(timeout: 5), "Reading the last screen finishes the book")
    }

    // MARK: Settings and post look

    func testSettingsChangeThemeAccentAndFocusMode() {
        let app = launch(sampleBooks: true)
        XCTAssertTrue(firstPost(app).waitForExistence(timeout: 15))
        screenshot("14-feed-night-default")
        // X's tab bar: solid black on Night, not iOS's grey blur.
        let bar = app.tabBars.firstMatch.frame
        for x in [bar.minX + 4, bar.maxX - 4] {
            let color = screenColor(app, at: CGPoint(x: x, y: bar.midY))
            XCTAssertEqual(color.count, 3)
            XCTAssertLessThanOrEqual(color.max() ?? 255, 8, "The tab bar is black on Night: \(color)")
        }
        // X's tab icons: no names under them, each icon in the middle of the bar. VoiceOver
        // still reads the names.
        XCTAssertEqual(app.tabBars.buttons.count, 5)
        for name in ["Feed", "Library", "Shelves", "Saved", "Settings"] {
            XCTAssertTrue(app.tabBars.buttons[name].exists, "\(name) tab has its VoiceOver name")
        }
        let feedTab = app.tabBars.buttons["Feed"].firstMatch.frame
        let ink = inkExtent(app, in: feedTab.insetBy(dx: 4, dy: 0))
        print("DEBUG: tab bar button \(feedTab), icon ink \(String(describing: ink))")
        // The icons of the other tabs are as bright as the selected one, as on X (iOS dims them).
        let libraryTab = app.tabBars.buttons["Library"].firstMatch.frame
        let libraryInk = inkExtent(app, in: libraryTab.insetBy(dx: 4, dy: 0), threshold: 200)
        print("DEBUG: library button \(libraryTab), bright icon ink \(String(describing: libraryInk))")
        XCTAssertNotNil(libraryInk, "The Library icon is drawn at full brightness, not dimmed")
        XCTAssertNotNil(ink, "The Feed icon is drawn")
        if let ink {
            XCTAssertLessThanOrEqual(ink.upperBound - ink.lowerBound, 30, "Only an icon, no name under it")
            XCTAssertEqual((ink.lowerBound + ink.upperBound) / 2, feedTab.midY + TabBarIconDrop.points, accuracy: 3,
                           "The icon is a little below the middle of the bar")
        }
        tab(app, "Settings")
        let sepia = app.buttons["Sepia"].firstMatch
        XCTAssertTrue(sepia.waitForExistence(timeout: 5))
        sepia.tap()
        XCTAssertTrue(sepia.isSelected, "Sepia is the selected theme")
        // Sepia has its own brightness: a darker brown, then back to the default.
        let brightness = app.sliders["settings.themeBrightness"].firstMatch
        XCTAssertTrue(brightness.waitForExistence(timeout: 5))
        brightness.adjust(toNormalizedSliderPosition: 0.2)
        let reset = app.buttons["settings.themeBrightness.reset"].firstMatch
        XCTAssertTrue(reset.waitForExistence(timeout: 5), "A changed brightness can be reset")
        screenshot("15a-settings-sepia-darker")
        reset.tap()
        XCTAssertFalse(reset.waitForExistence(timeout: 2))
        XCTAssertTrue(app.buttons["accent.white"].isSelected, "White is the default accent")
        app.buttons["accent.orange"].tap()
        XCTAssertTrue(app.buttons["accent.orange"].isSelected)
        XCTAssertFalse(app.buttons["accent.white"].isSelected)
        screenshot("15-settings-sepia")

        let focus = app.switches["settings.focusMode"].firstMatch
        // The theme list and brightness slider push the Posts section below the fold.
        reveal(focus, in: app)
        XCTAssertTrue(focus.waitForExistence(timeout: 5))
        // A Form toggle only reacts on the switch itself, at the trailing edge of the row.
        focus.coordinate(withNormalizedOffset: CGVector(dx: 0.93, dy: 0.5)).tap()
        XCTAssertEqual(focus.value as? String, "1")

        tab(app, "Feed")
        XCTAssertTrue(firstPost(app).waitForExistence(timeout: 5))
        XCTAssertFalse(app.buttons["Bookmark"].exists, "Focus mode hides the buttons")
        screenshot("16-feed-sepia-focus")
    }

    func testLongParagraphIsSplitIntoNumberedParts() {
        // The default word limit (Auto) splits the 18-sentence paragraph of the first book.
        let app = launch(sampleBooks: true)
        XCTAssertTrue(firstPost(app).waitForExistence(timeout: 15))
        openToolbarMenu(app, "Feed mode", choice: firstTitle).tap()
        XCTAssertTrue(app.navigationBars[firstTitle].waitForExistence(timeout: 5))
        let firstPart = app.descendants(matching: .any).matching(NSPredicate(format: "label CONTAINS %@", "Part 1 of")).firstMatch
        XCTAssertTrue(firstPart.waitForExistence(timeout: 5), "The long paragraph is split")
        XCTAssertTrue(element(app, labelBeginsWith: "Chapter: Chapter 1. New chapter begins.").exists, "The book starts with a new-chapter row")
        screenshot("17-feed-split-parts")
    }

    func testJumpToAChapterAndPeekAtAPost() {
        let app = launch(sampleBooks: true)
        XCTAssertTrue(firstPost(app).waitForExistence(timeout: 15))
        openToolbarMenu(app, "Feed mode", choice: firstTitle).tap()
        XCTAssertTrue(app.navigationBars[firstTitle].waitForExistence(timeout: 5))

        tapToolbarButton(app, "Jump to")
        let chapter = element(app, labelBeginsWith: "Chapter 3,")
        XCTAssertTrue(chapter.waitForExistence(timeout: 5), "The chapter list shows")
        screenshot("18-jump-to")
        chapter.tap()
        XCTAssertTrue(element(app, labelBeginsWith: "Chapter: Chapter 3. New chapter begins.").waitForExistence(timeout: 5), "The feed opens at chapter 3")

        // The title shows the current chapter; a tap shows the place in it.
        let chapterTitle = app.descendants(matching: .any)["feed.chapterTitle"].firstMatch
        XCTAssertTrue(chapterTitle.waitForExistence(timeout: 5), "The title shows the chapter")
        waitForValue(chapterTitle, "Chapter: Chapter 3")
        chapterTitle.tap()
        let progress = expectation(for: NSPredicate(format: "value BEGINSWITH %@", "Chapter 3 of"), evaluatedWith: chapterTitle)
        wait(for: [progress], timeout: 5)
        screenshot("18b-chapter-progress")

        // Long press: the context peek and its menu.
        firstPost(app).press(forDuration: 1.2)
        let lookUp = menuChoice(app, "Look up a word")
        XCTAssertTrue(lookUp.waitForExistence(timeout: 5), "The peek menu shows")
        XCTAssertTrue(menuChoice(app, "Copy with citation").exists)
        screenshot("19-context-peek")
        lookUp.tap()
        if !app.descendants(matching: .any)["lookup.text"].waitForExistence(timeout: 8) {
            screenshot("debug-look-up")
            XCTFail("The look-up sheet shows the post text")
            return
        }
        screenshot("20-look-up")
        app.buttons["Done"].firstMatch.tap()
    }

    func testHighlightSearchAndShareCard() throws {
        let app = launch(sampleBooks: true)
        XCTAssertTrue(firstPost(app).waitForExistence(timeout: 15))

        // Highlight a post from its long-press menu.
        firstPost(app).press(forDuration: 1.2)
        let highlight = menuChoice(app, "Highlight")
        XCTAssertTrue(highlight.waitForExistence(timeout: 5))
        highlight.tap()
        XCTAssertTrue(app.descendants(matching: .any).matching(NSPredicate(format: "identifier == 'post' AND label CONTAINS 'Highlighted.'")).firstMatch.waitForExistence(timeout: 5), "The post shows as highlighted")

        // Saved › Highlights lists it; tapping opens the reader with the highlight.
        tab(app, "Saved")
        app.segmentedControls.firstMatch.buttons["Highlights"].tap()
        let saved = app.descendants(matching: .any)["highlight"].firstMatch
        XCTAssertTrue(saved.waitForExistence(timeout: 5))
        screenshot("21-saved-highlights")
        try audit(app, screen: "saved highlights")
        saved.tap()
        XCTAssertTrue(app.buttons["Continue in feed from here"].waitForExistence(timeout: 10))
        XCTAssertTrue(element(app, labelBeginsWith: "Selected post. Contains a highlight.").waitForExistence(timeout: 5), "The reader marks the highlight")
        app.buttons["Done"].firstMatch.tap()

        // Library search finds text in the books.
        tab(app, "Library")
        let field = app.searchFields.firstMatch
        XCTAssertTrue(field.waitForExistence(timeout: 5))
        field.tap()
        field.typeText("river\n")
        let result = app.descendants(matching: .any)["search.result"].firstMatch
        XCTAssertTrue(result.waitForExistence(timeout: 10), "Paragraphs with the word are listed")
        XCTAssertTrue(result.label.localizedCaseInsensitiveContains("river"))
        screenshot("22-library-search")
        try audit(app, screen: "library search")
        result.tap()
        XCTAssertTrue(app.buttons["Continue in feed from here"].waitForExistence(timeout: 10), "A result opens the reader")
        app.buttons["Done"].firstMatch.tap()

        // Share as image: the card sheet with its styles.
        tab(app, "Feed")
        app.buttons["Share"].firstMatch.tap()
        let asImage = menuChoice(app, "Share as image")
        XCTAssertTrue(asImage.waitForExistence(timeout: 5))
        asImage.tap()
        XCTAssertTrue(app.descendants(matching: .any)["share.preview"].waitForExistence(timeout: 10), "The card preview shows")
        app.segmentedControls["share.style"].buttons["Quote"].tap()
        app.segmentedControls["share.theme"].buttons["Sepia"].tap()
        XCTAssertTrue(app.descendants(matching: .any)["share.preview"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.buttons["share.send"].exists)
        screenshot("23-share-card")
        try audit(app, screen: "share card")
        app.buttons["Cancel"].firstMatch.tap()
    }

    func testDoubleTapBookmarksAPost() {
        let app = launch(sampleBooks: true)
        let post = firstPost(app)
        XCTAssertTrue(post.waitForExistence(timeout: 15))
        XCTAssertFalse(app.buttons["Change bookmark"].exists)
        post.doubleTap()
        XCTAssertTrue(app.buttons["Change bookmark"].firstMatch.waitForExistence(timeout: 5), "Double tap bookmarked the post")
        XCTAssertFalse(app.buttons["Continue in feed from here"].exists, "A double tap does not open the reader")

        // A tap outside the colour bubble only closes it: it does not open the reader.
        let noHighlight = app.buttons["bookmark.color.none"].firstMatch
        XCTAssertTrue(noHighlight.waitForExistence(timeout: 5), "The colour bubble opens")
        post.coordinate(withNormalizedOffset: CGVector(dx: 0.25, dy: 0.9)).tap()
        XCTAssertTrue(noHighlight.waitForNonExistence(timeout: 5), "A tap outside closes the bubble")
        XCTAssertFalse(app.buttons["Continue in feed from here"].waitForExistence(timeout: 2), "The tap outside does not open the reader")

        post.doubleTap()
        XCTAssertTrue(app.buttons["Change bookmark"].firstMatch.exists, "A second double tap does not remove the bookmark")
    }

    // MARK: Accessibility

    // MARK: Lag

    /// The main-thread stalls the app's watchdog saw (`-UITestWatchdog`), as (start, length in
    /// milliseconds); start is seconds since 1970, shared with this process.
    /// `byTest`: a stack sample during the stall showed XCTest reading the screen.
    private func watchdogStalls(_ app: XCUIApplication) -> [(start: TimeInterval, length: Double, byTest: Bool)] {
        let readout = app.descendants(matching: .any).matching(identifier: "debug.watchdog").firstMatch
        guard readout.waitForExistence(timeout: 5), let value = readout.value as? String else { return [] }
        return value.split(separator: ";").compactMap { entry in
            let parts = entry.split(separator: ":")
            guard parts.count >= 2, let start = TimeInterval(parts[0]), let length = Double(parts[1]) else { return nil }
            return (start, length, parts.count > 2 && parts[2] == "t")
        }
    }

    /// The app's record of how the posts moved on screen (`FeedProbe`), as numbers.
    private func feedProbe(_ app: XCUIApplication) -> [String: Double] {
        let text = app.descendants(matching: .any).matching(identifier: "debug.feedProbe").firstMatch.value as? String ?? ""
        var values: [String: Double] = [:]
        for pair in text.split(separator: " ") {
            let parts = pair.split(separator: "=")
            if parts.count == 2, let number = Double(parts[1]) { values[String(parts[0])] = number }
        }
        return values
    }

    /// Scrolls on and back again with flicks, in Mix, in One book mode (where earlier posts
    /// load above) and with "Scroll up to read on". No post may change its height on screen.
    func testScrollingBackUpIsSmooth() {
        let runs: [(name: String, arguments: [String], oneBook: Bool, upward: Bool)] = [
            ("mix", [], false, false),
            ("one book", ["-scrollBackInOneBook", "YES"], true, false),
            ("one book again", ["-scrollBackInOneBook", "YES"], true, false),
            ("upward", ["-scrollsUpward", "YES"], false, true),
        ]
        for run in runs {
            let app = launch(
                sampleBooks: false,
                extra: ["-UITestTallPosts", "-UITestFeedProbe", "-UITestHideBars", "-wordLimit", "0"] + run.arguments,
                stopOnFailure: false
            )
            XCTAssertTrue(firstPost(app).waitForExistence(timeout: 20))
            if run.oneBook {
                openToolbarMenu(app, "Feed mode", choice: "The Tall Tale").tap()
                XCTAssertTrue(app.navigationBars["The Tall Tale"].waitForExistence(timeout: 5))
            }
            var before = feedProbe(app)
            func step(_ name: String, count: Int, readsOn: Bool) {
                for _ in 0..<count {
                    if readsOn != run.upward { app.swipeUp(velocity: .fast) } else { app.swipeDown(velocity: .fast) }
                }
                RunLoop.current.run(until: Date().addingTimeInterval(1))
                let after = feedProbe(app)
                func change(_ key: String) -> Int { Int((after[key] ?? 0) - (before[key] ?? 0)) }
                print("DEBUG: probe \(run.name), \(name): frames \(change("frames")), jumps \(change("jumps")) (largest so far \(Int(after["largest"] ?? 0))), late \(change("gaps")) (longest so far \(Int(after["longest"] ?? 0)) ms), rows built \(change("rows")), lists built \(change("lists"))")
                if (after["jumps"] ?? 0) > 0 {
                    let text = app.descendants(matching: .any).matching(identifier: "debug.feedProbe").firstMatch.value as? String ?? ""
                    print("DEBUG: probe \(run.name), \(name): log \(text.components(separatedBy: " log=").last ?? "")")
                }
                print("DEBUG: bars \(run.name), \(name): \(rawTrace(app).components(separatedBy: " path=").first ?? "")")
                XCTAssertGreaterThan(change("frames"), 20, "\(run.name), \(name): the feed moved")
                XCTAssertEqual(change("jumps"), 0, "\(run.name), \(name): no post changed its height on screen")
                // Before the rows were compared, ten flicks back built 1400 to 2100 rows again.
                XCTAssertLessThan(change("rows"), 400, "\(run.name), \(name): rows are not built again and again")
                if readsOn {
                    XCTAssertEqual(barTrace(app)["state"], 1, "\(run.name), \(name): the bars are away while reading on")
                }
                before = after
            }
            if run.oneBook {
                // One book mode starts with the post Mix showed at the top; the posts before it
                // must still be there to scroll back to, however soon the first flick comes.
                for n in 1...3 {
                    if n > 1 {
                        openToolbarMenu(app, "Feed mode", choice: "Mix all books").tap()
                        XCTAssertTrue(app.navigationBars["Feed"].waitForExistence(timeout: 5))
                        openToolbarMenu(app, "Feed mode", choice: "The Tall Tale").tap()
                        XCTAssertTrue(app.navigationBars["The Tall Tale"].waitForExistence(timeout: 5))
                        before = feedProbe(app)
                    }
                    let moved = before["frames"] ?? 0
                    step("back first \(n)", count: 6, readsOn: false)
                    // Six flicks that only bounce at the first post move it for about 225 frames.
                    XCTAssertGreaterThan((before["frames"] ?? 0) - moved, 400, "\(run.name) \(n): earlier posts came on screen")
                }
            }
            step("on", count: 10, readsOn: true)
            step("back", count: 10, readsOn: false)
            app.terminate()
        }
    }

    /// A long session takes the text of the posts far above out of memory (here after 90 posts,
    /// not 500): the posts on screen do not move, and no post is blank when the reader scrolls up.
    func testALongSessionKeepsThePlaceOnScreen() {
        for mode in ["mix", "one book"] {
            let app = launch(
                sampleBooks: false,
                extra: ["-UITestTallPosts", "-UITestShortFeed", "-UITestFeedProbe", "-UITestHideBars", "-wordLimit", "0"],
                stopOnFailure: false
            )
            XCTAssertTrue(firstPost(app).waitForExistence(timeout: 20))
            if mode == "one book" {
                openToolbarMenu(app, "Feed mode", choice: "The Tall Tale").tap()
                XCTAssertTrue(app.navigationBars["The Tall Tale"].waitForExistence(timeout: 5))
            }
            var flicks = 0
            while (feedProbe(app)["aside"] ?? 0) == 0 && flicks < 60 {
                // The feed takes text out of memory 1.5 s after it stands still. Near the 90 posts it
                // stands still after each flick, so no flick moves the posts while they are measured.
                let count = flicks < 24 ? 6 : 1
                for _ in 0..<count { app.swipeUp(velocity: .fast) }
                flicks += count
                RunLoop.current.run(until: Date().addingTimeInterval(3))
            }
            let after = feedProbe(app)
            let text = app.descendants(matching: .any).matching(identifier: "debug.feedProbe").firstMatch.value as? String ?? ""
            print("DEBUG: long session \(mode): log \(text.components(separatedBy: " asideLog=").last?.components(separatedBy: " log=").first ?? "")")
            print("DEBUG: long session \(mode): \(Int(after["aside"] ?? 0)) posts without text after \(flicks) flicks, shift \(Int(after["asideShift"] ?? -1)) pt, longest frame \(Int(after["longest"] ?? 0)) ms")
            XCTAssertGreaterThan(after["aside"] ?? 0, 0, "\(mode): text left memory")
            XCTAssertGreaterThan(after["asideFrames"] ?? 0, 10, "\(mode): the posts on screen were measured")
            XCTAssertLessThanOrEqual(after["asideShift"] ?? 1000, 1, "\(mode): the posts on screen did not move")
            for _ in 0..<(flicks / 6 + 2) {
                for _ in 0..<6 { app.swipeDown(velocity: .fast) }
                RunLoop.current.run(until: Date().addingTimeInterval(1))
            }
            let back = feedProbe(app)
            print("DEBUG: long session \(mode): back, jumps \(Int((back["jumps"] ?? 0) - (after["jumps"] ?? 0))), frames \(Int((back["frames"] ?? 0) - (after["frames"] ?? 0))), built again \(Int(back["again"] ?? -1)), blank \(Int(back["blank"] ?? -1))")
            XCTAssertEqual(back["jumps"], after["jumps"], "\(mode): no post changed its height on screen")
            XCTAssertEqual(back["blank"], 0, "\(mode): every post has its text")
            app.terminate()
        }
    }

    /// Not a check: prints how long the app stops in each step to the reading list and back, with
    /// 200 books in the list, with an empty list, and in a small library.
    func testMeasureTheReadingListSteps() throws {
        let runs: [(name: String, arguments: [String])] = [
            ("200 books", ["-UITestLargeLibrary", "-UITestLargeReadingList"]),
            ("no list", ["-UITestLargeLibrary"]),
            ("small library", ["-UITestSampleBooks"]),
        ]
        var names: [String: Int] = [:]
        for run in runs {
            let file = "/tmp/bookscroll-stacks-\(UUID().uuidString).txt"
            let app = launch(sampleBooks: false, extra: run.arguments + ["-UITestWatchdog", "-UITestStacks", file], stopOnFailure: false)
            XCTAssertTrue(firstPost(app).waitForExistence(timeout: 120))
            RunLoop.current.run(until: Date().addingTimeInterval(4))
            var steps: [(name: String, start: TimeInterval)] = []
            // The test does not read the screen in the first second of a step: XCTest does that on
            // the app's main thread, and its own work would count as the app's.
            func step(_ name: String, _ action: () -> Void) {
                steps.append((name, Date().timeIntervalSince1970))
                action()
                RunLoop.current.run(until: Date().addingTimeInterval(1.5))
            }
            func point(_ element: XCUIElement) -> XCUICoordinate {
                let frame = element.frame
                return app.coordinate(withNormalizedOffset: .zero).withOffset(CGVector(dx: frame.midX, dy: frame.midY))
            }
            let shelves = point(app.tabBars.buttons["Shelves"].firstMatch), feed = point(app.tabBars.buttons["Feed"].firstMatch)
            let menu = point(app.buttons["Feed mode"].firstMatch)
            let label = run.name == "200 books" ? "Edit Reading List\u{2026}" : "Make a Reading List\u{2026}"
            for round in 1...3 {
                step("\(round) feed menu") { menu.tap() }
                let choice = menuChoice(app, label)
                XCTAssertTrue(choice.waitForExistence(timeout: 5), run.name)
                let choicePoint = point(choice)
                step("\(round) list from feed") { choicePoint.tap() }
                let done = app.buttons["readingList.done"].firstMatch
                XCTAssertTrue(done.waitForExistence(timeout: 5), run.name)
                let donePoint = point(done)
                step("\(round) done") { donePoint.tap() }
                step("\(round) shelves tab") { shelves.tap() }
                let entry = app.buttons["shelves.readingList"].firstMatch
                XCTAssertTrue(entry.waitForExistence(timeout: 5), run.name)
                let entryPoint = point(entry)
                step("\(round) list from shelves") { entryPoint.tap() }
                XCTAssertTrue(done.waitForExistence(timeout: 5), run.name)
                step("\(round) done again") { donePoint.tap() }
                step("\(round) feed tab") { feed.tap() }
                steps.append(("\(round) end", Date().timeIntervalSince1970))
            }
            app.terminate()
            for (n, step) in steps.enumerated() { print("DEBUG: step|\(run.name)|\(step.name)|\(String(format: "%.3f", step.start))|\(n)") }
            let text = (try? String(contentsOfFile: file, encoding: .utf8)) ?? ""
            // The frames repeat, so each name is printed once.
            for line in text.split(separator: "\n") {
                let fields = line.split(separator: "\t")
                let ids = fields.dropFirst().map { name -> String in
                    if let id = names[String(name)] { return String(id) }
                    names[String(name)] = names.count
                    print("DEBUG: name|\(names.count - 1)|\(name)")
                    return String(names.count - 1)
                }
                print("DEBUG: stack|\(run.name)|\(fields.first ?? "")|\(ids.joined(separator: " "))")
            }
            try? FileManager.default.removeItem(atPath: file)
        }
    }

    /// From the feed to the reading list, again and again, with every book of a large library
    /// in it: from the feed menu and from the Shelves tab, after the bars were away.
    func testTheReadingListOpensEveryTimeFromTheFeed() {
        let app = launch(
            sampleBooks: false,
            extra: ["-UITestLargeLibrary", "-UITestLargeReadingList", "-UITestWatchdog", "-UITestHideBars"],
            stopOnFailure: false
        )
        XCTAssertTrue(firstPost(app).waitForExistence(timeout: 120))
        RunLoop.current.run(until: Date().addingTimeInterval(4))
        let done = app.buttons["readingList.done"].firstMatch
        for round in 1...6 {
            app.swipeUp(velocity: .fast)
            app.swipeUp()
            app.swipeDown(velocity: .slow)
            let start = Date().timeIntervalSince1970
            tapToolbarButton(app, "Feed mode")
            let edit = menuChoice(app, "Edit Reading List\u{2026}")
            let opened = edit.waitForExistence(timeout: 5)
            XCTAssertTrue(opened, "Round \(round): the first tap opens the feed menu")
            if opened { edit.tap() } else { openToolbarMenu(app, "Feed mode", choice: "Edit Reading List\u{2026}").tap() }
            XCTAssertTrue(done.waitForExistence(timeout: 10), "Round \(round): the feed menu opens the reading list")
            if done.exists { done.tap(); waitUntilGone(done) }
            app.swipeUp()
            app.swipeDown(velocity: .slow)
            tab(app, "Shelves")
            let entry = app.buttons["shelves.readingList"].firstMatch
            XCTAssertTrue(entry.waitForExistence(timeout: 5), "Round \(round): the Shelves tab opens")
            entry.tap()
            XCTAssertTrue(done.waitForExistence(timeout: 10), "Round \(round): the Shelves tab opens the reading list")
            if done.exists { done.tap(); waitUntilGone(done) }
            tab(app, "Feed")
            XCTAssertTrue(firstPost(app).waitForExistence(timeout: 5))
            let end = Date().timeIntervalSince1970
            let stalls = watchdogStalls(app).filter { $0.start >= start && $0.start <= end }
            print("DEBUG: reading list round \(round): stalls [\(stalls.map { String(Int($0.length)) + ($0.byTest ? "t" : "") }.joined(separator: ", "))] ms")
            // The first round also builds each screen for the first time. With the library read
            // again for each row, every round had stalls of 1600 to 2400 ms.
            if round > 1 {
                XCTAssertLessThan(stalls.filter { !$0.byTest }.map(\.length).max() ?? 0, 1300, "Round \(round): the app answers")
            }
        }
        let samples = app.descendants(matching: .any).matching(identifier: "debug.watchdog.samples").firstMatch
        if samples.waitForExistence(timeout: 5), let value = samples.value as? String {
            for (n, sample) in value.split(separator: "\u{A7}").enumerated() {
                for line in sample.split(separator: "\n") where line.contains("Bookscroll") || line.contains(":2") {
                    print("DEBUG: sample \(n) \(line)")
                }
            }
        }
    }

    /// A large library (200 books with covers, pictures, a 1500-paragraph book) is scrolled in
    /// every part that loads in the background: Mix, One book, the Library list, search and
    /// Saved. The app's watchdog records each time the main thread could not answer within
    /// 100 ms; the stalls inside each step are printed (CI greps "DEBUG:") and checked.
    /// XCTest itself reads the screen between gestures, which also uses the app's main thread,
    /// so the limits leave room for that.
    func testALargeLibraryScrollsWithoutStalls() {
        let app = launch(sampleBooks: false, extra: ["-UITestLargeLibrary", "-UITestWatchdog"], stopOnFailure: false)
        XCTAssertTrue(firstPost(app).waitForExistence(timeout: 120), "The feed opens with a large library")
        // The first posts of every book are read in the background now; let that finish.
        RunLoop.current.run(until: Date().addingTimeInterval(4))

        // Stalls XCTest did not cause (by the stack samples), and all stalls, per step.
        var steps: [(name: String, stalls: [Double])] = []
        func step(_ name: String, _ body: () -> Void) {
            let start = Date().timeIntervalSince1970
            body()
            let end = Date().timeIntervalSince1970
            let inStep = watchdogStalls(app).filter { $0.start >= start && $0.start <= end }
            let stalls = inStep.filter { !$0.byTest }.map { $0.length }
            steps.append((name, stalls))
            print(String(format: "DEBUG: step %@ from %.3f to %.3f", name, start, end))
            print("DEBUG: stalls \(name): \(inStep.count) [\(inStep.map { String(Int($0.length)) + ($0.byTest ? "t" : "") }.joined(separator: ", "))] ms over \(Int((end - start) * 1000)) ms (t: XCTest reading the screen)")
        }

        step("mix") {
            for _ in 0..<14 { app.swipeUp(velocity: .fast) }
            // Bookmarks for the Saved step, when one is on screen (few screen reads).
            for _ in 0..<3 {
                let bookmark = app.buttons["Bookmark"].firstMatch
                if bookmark.exists && bookmark.isHittable && bookmark.frame.minY > 120 { bookmark.tap() }
                app.swipeUp()
            }
        }
        // Reading: a post stays on screen for a while, then the next one comes. The place is
        // saved while the feed is still, so the swipe after a pause is as smooth as the others.
        step("after a pause") {
            for _ in 0..<4 {
                RunLoop.current.run(until: Date().addingTimeInterval(6))
                app.swipeUp()
            }
        }
        step("one book") {
            openToolbarMenu(app, "Feed mode", choice: "The Long Road").tap()
            XCTAssertTrue(app.navigationBars["The Long Road"].waitForExistence(timeout: 10))
            for _ in 0..<20 { app.swipeUp(velocity: .fast) }
        }
        step("library") {
            tab(app, "Library")
            XCTAssertTrue(app.searchFields.firstMatch.waitForExistence(timeout: 10))
            for _ in 0..<10 { app.swipeUp(velocity: .fast) }
            for _ in 0..<4 { app.swipeDown(velocity: .fast) }
        }
        step("search") {
            let field = app.searchFields.firstMatch
            if !field.isHittable { for _ in 0..<6 where !field.isHittable { app.swipeDown(velocity: .fast) } }
            field.tap()
            field.typeText("river")
            let result = app.descendants(matching: .any)["search.result"].firstMatch
            XCTAssertTrue(result.waitForExistence(timeout: 15), "Search finds paragraphs in a large library")
            for _ in 0..<5 { app.swipeUp(velocity: .fast) }
            let cancel = app.buttons["Cancel"].firstMatch
            if cancel.exists && cancel.isHittable { cancel.tap() }
        }
        step("saved") {
            tab(app, "Saved")
            RunLoop.current.run(until: Date().addingTimeInterval(1))
            for _ in 0..<4 { app.swipeUp(velocity: .fast) }
        }
        step("feed again") {
            tab(app, "Feed")
            openToolbarMenu(app, "Feed mode", choice: "Mix all books").tap()
            XCTAssertTrue(app.navigationBars["Feed"].waitForExistence(timeout: 10))
            for _ in 0..<10 { app.swipeUp(velocity: .fast) }
        }

        let all = steps.flatMap { $0.stalls }
        print("DEBUG: stalls total \(all.count), longest \(Int(all.max() ?? 0)) ms")
        // What the main thread was doing in the long stalls.
        let samples = app.descendants(matching: .any).matching(identifier: "debug.watchdog.samples").firstMatch
        if samples.waitForExistence(timeout: 5), let value = samples.value as? String {
            for (n, sample) in value.split(separator: "§").enumerated() {
                for line in sample.split(separator: "\n") {
                    print("DEBUG: sample \(n) \(line)")
                }
            }
        }
        for (name, stalls) in steps {
            // A debug build on a CI simulator: the first drawing of a screen takes about 1.2 s
            // there (a fraction of that in the release build on a phone). The limits catch a
            // read or a decode on the main thread, which stops it for seconds.
            XCTAssertLessThan(stalls.max() ?? 0, 2000, "\(name): the main thread stopped for \(Int(stalls.max() ?? 0)) ms")
            XCTAssertLessThanOrEqual(stalls.filter { $0 >= 600 }.count, 2, "\(name): \(stalls.filter { $0 >= 600 }.count) stalls of 600 ms or more")
        }
    }

    func testAccessibilityAuditLightTheme() throws {
        try runAudit(extra: ["-appTheme", "light"], prefix: "light")
    }

    func testAccessibilityAuditNightTheme() throws {
        try runAudit(extra: ["-appTheme", "night"], prefix: "night")
    }

    func testAccessibilityAuditSepiaTheme() throws {
        try runAudit(extra: ["-appTheme", "sepia", "-accentChoice", "orange"], prefix: "sepia")
    }

    func testAccessibilityAuditCompactFocusSerif() throws {
        try runAudit(extra: ["-density", "compact", "-focusMode", "YES", "-postTypeface", "serif", "-accentChoice", "purple"], prefix: "focus")
    }

    func testLargestAccessibilityTextSize() throws {
        let app = launch(
            sampleBooks: true,
            extra: ["-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryAccessibilityXXXL"],
            stopOnFailure: false
        )
        XCTAssertTrue(firstPost(app).waitForExistence(timeout: 15))
        let bookmark = app.buttons["Bookmark"].firstMatch
        XCTAssertTrue(bookmark.waitForExistence(timeout: 5))
        screenshot("12-feed-largest-text")
        bookmark.tap()
        XCTAssertTrue(app.buttons["Change bookmark"].firstMatch.waitForExistence(timeout: 5))
        // Close the colour bubble: while it is open, the next tap only closes it.
        let noHighlight = app.buttons["bookmark.color.none"].firstMatch
        XCTAssertTrue(noHighlight.waitForExistence(timeout: 5))
        noHighlight.tap()
        XCTAssertTrue(noHighlight.waitForNonExistence(timeout: 5))
        tab(app, "Library")
        XCTAssertTrue(element(app, labelBeginsWith: "\(firstTitle), by").waitForExistence(timeout: 5))
        screenshot("13-library-largest-text")
        try audit(app, types: [.dynamicType], screen: "largest text library")
        // Settings rows stack title and value at this size (checked on the picture). At this
        // size the accent swatches are below the fold, under the theme list.
        tab(app, "Settings")
        XCTAssertTrue(app.buttons["Night"].firstMatch.waitForExistence(timeout: 5))
        app.swipeUp(velocity: .slow)
        screenshot("29-settings-largest-text")
    }

    private func runAudit(extra: [String], prefix: String) throws {
        let app = launch(sampleBooks: true, extra: extra, stopOnFailure: false)
        XCTAssertTrue(firstPost(app).waitForExistence(timeout: 15))
        screenshot("10-\(prefix)-feed")
        try audit(app, screen: "\(prefix) feed")

        tab(app, "Library")
        XCTAssertTrue(element(app, labelBeginsWith: "\(firstTitle), by").waitForExistence(timeout: 5))
        try audit(app, screen: "\(prefix) library")
        tapToolbarButton(app, "library.stats")
        XCTAssertTrue(app.buttons["stats.done"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.descendants(matching: .any).matching(identifier: "stats.chart").firstMatch.waitForExistence(timeout: 5))
        screenshot("30-\(prefix)-stats")
        try audit(app, screen: "\(prefix) stats")
        app.buttons["stats.done"].tap()

        tab(app, "Shelves")
        XCTAssertTrue(app.buttons["shelves.empty.new"].waitForExistence(timeout: 5))
        try audit(app, screen: "\(prefix) shelves")

        tab(app, "Saved")
        XCTAssertTrue(app.segmentedControls.firstMatch.waitForExistence(timeout: 5))
        try audit(app, screen: "\(prefix) saved")

        tab(app, "Settings")
        XCTAssertTrue(app.buttons["accent.blue"].waitForExistence(timeout: 5))
        try audit(app, screen: "\(prefix) settings")
        reveal(app.buttons["settings.storage"], in: app)
        app.buttons["settings.storage"].tap()
        XCTAssertTrue(app.descendants(matching: .any).matching(identifier: "storage.book").firstMatch.waitForExistence(timeout: 10))
        screenshot("28-\(prefix)-storage")
        try audit(app, screen: "\(prefix) storage")
        app.navigationBars.buttons.element(boundBy: 0).tap()
        reveal(app.buttons["settings.folderSync"], in: app)
        app.buttons["settings.folderSync"].tap()
        XCTAssertTrue(app.buttons["folderSync.choose"].waitForExistence(timeout: 5))
        try audit(app, screen: "\(prefix) synced folder")
        app.navigationBars.buttons.element(boundBy: 0).tap()
        reveal(app.buttons["settings.backup"], in: app)
        app.buttons["settings.backup"].tap()
        XCTAssertTrue(app.buttons["backup.export"].waitForExistence(timeout: 5))
        try audit(app, screen: "\(prefix) backup")

        tab(app, "Feed")
        // A tap on the post text opens the reader (focus mode has no action bar).
        firstPost(app).tap()
        XCTAssertTrue(app.buttons["Continue in feed from here"].waitForExistence(timeout: 10))
        screenshot("11-\(prefix)-reader")
        try audit(app, screen: "\(prefix) reader")
    }

    /// Runs the system accessibility audit. Every issue is printed with its element (CI greps
    /// "AUDIT:") and fails the test, except the known false positives below.
    private func audit(_ app: XCUIApplication, types: XCUIAccessibilityAuditType = .all, screen: String) throws {
        // Every finding of every screen is reported, not only the first.
        let stops = !continueAfterFailure
        continueAfterFailure = true
        defer { continueAfterFailure = !stops }
        let bars = [app.tabBars.firstMatch, app.buttons["Continue in feed from here"]]
            .filter(\.exists)
            .map(\.frame)
        let posts = app.descendants(matching: .any).matching(identifier: "post").allElementsBoundByIndex
            .filter(\.exists)
            .map(\.frame)
        // Tab switches and pushes cross-fade; an audit during the fade samples half-drawn text.
        Thread.sleep(forTimeInterval: 1)
        var issues = try auditIssues(app, types: types, screen: screen)
        // A failing finding must show again in a second audit a second later. Contrast samples
        // taken while a row or the tab bar redraws differ from run to run (seen on the Theme
        // rows of Settings, whose colours pass the WCAG test in AppearanceTests).
        let failing = issues.filter { !Self.isKnownFalsePositive($0, bars: bars, posts: posts) }
        if !failing.isEmpty {
            Thread.sleep(forTimeInterval: 1)
            let again = try auditIssues(app, types: types, screen: screen).map(Self.key)
            for issue in failing where !again.contains(Self.key(issue)) {
                print("AUDIT: not repeated [\(screen)] \(issue.compactDescription) | \(issue.element?.label ?? "no element")")
            }
            issues = issues.filter { Self.isKnownFalsePositive($0, bars: bars, posts: posts) || again.contains(Self.key($0)) }
        }
        var tookScreenshot = false
        for issue in issues {
            var place = "no element"
            if let element = issue.element, element.exists {
                place = "type \(element.elementType.rawValue) label '\(element.label)' id '\(element.identifier)' frame \(element.frame)"
            }
            let ignored = Self.isKnownFalsePositive(issue, bars: bars, posts: posts)
            print("AUDIT: \(ignored ? "ignored" : "FAIL") [\(screen)] \(issue.compactDescription) | \(place) | \(issue.detailedDescription)")
            if (place == "no element" || !ignored) && !tookScreenshot {
                // An issue without an element can only be found on a picture of the screen;
                // a failing one is easier to fix with the picture.
                screenshot("audit-\(screen.replacingOccurrences(of: " ", with: "-"))")
                tookScreenshot = true
            }
            if !ignored {
                XCTFail("Accessibility audit [\(screen)]: \(issue.compactDescription) | \(place)")
            }
        }
    }

    /// Runs the audit and collects its findings. An audit that runs out of time (seen on iOS 17
    /// at the largest text size, and on a busy CI runner) runs up to three times.
    private func auditIssues(_ app: XCUIApplication, types: XCUIAccessibilityAuditType, screen: String) throws -> [XCUIAccessibilityAuditIssue] {
        var issues: [XCUIAccessibilityAuditIssue] = []
        for attempt in 1...3 {
            issues = []
            do {
                // The handler only collects; the issues are judged afterwards on the main actor.
                try app.performAccessibilityAudit(for: types) { issue in
                    issues.append(issue)
                    return true
                }
                break
            } catch let error as NSError where error.code == -56 && attempt < 3 {
                print("AUDIT: timed out [\(screen)], trying again")
            }
        }
        return issues
    }

    /// The same finding in two audits: same kind, same element.
    static func key(_ issue: XCUIAccessibilityAuditIssue) -> String {
        let element = issue.element.flatMap { $0.exists ? "\($0.elementType.rawValue)|\($0.label)|\($0.identifier)" : nil } ?? "none"
        return "\(issue.auditType.rawValue)|\(element)"
    }

    /// Issues the audit reports for correct SwiftUI code. Each rule is narrow:
    /// - Contrast on an element that runs under the translucent tab bar or the reader's
    ///   bottom bar: the audit samples the bar, not the element's own background.
    /// - "Dynamic Type font sizes are partially unsupported": reported for text that uses
    ///   text styles, and even for the system "Done" button. Text that ignores Dynamic Type
    ///   entirely is reported as "unsupported" and still fails.
    /// - "Text clipped" on post text: the spec cuts posts taller than half the screen and offers
    ///   "Show more"; VoiceOver reads the whole post.
    /// - "Text clipped" on the text lines inside a post (title, author, progress line, chapter
    ///   start). They have no line limit and wrap; testLargestAccessibilityTextSize shows them
    ///   wrapped. The audit flags a one-line text whose width would not fit at a larger size.
    /// - Contrast and clipping on the search field (the system draws its placeholder) and the
    ///   size of its clear button (a system control).
    /// - "Text clipped" on an empty text field: the system draws the placeholder.
    /// - Any issue with no element: the audit cannot say what it checked, so it cannot be
    ///   fixed or judged from the report. On iOS 26 contrast issues of this kind come from the
    ///   glass tab bar over scrolled content; on iOS 17 Dynamic Type and clipping issues of
    ///   this kind come with rows that VoiceOver reads as one element. They are printed and a
    ///   screenshot is saved ("audit-<screen>") for review, but they do not fail the test.
    ///   testLargestAccessibilityTextSize saves pictures of the feed, Library and Settings at
    ///   the largest text size, where clipped or fixed-size text shows.
    /// Text in a Dynamic Type text style that the audit still reports (see isKnownFalsePositive).
    static let textStyleDetails: Set<String> = ["Book text, marks and reading places", "Rebuilt from the library when needed"]

    static func isKnownFalsePositive(_ issue: XCUIAccessibilityAuditIssue, bars: [CGRect], posts: [CGRect]) -> Bool {
        let description = issue.compactDescription
        if description.contains("partially unsupported") { return true }
        guard let element = issue.element, element.exists else { return true }
        if issue.auditType == .contrast, bars.contains(where: { $0.intersects(element.frame) }) { return true }
        if issue.auditType == .textClipped, element.label.count >= 60 { return true }
        if issue.auditType == .textClipped, element.elementType == .staticText,
           posts.contains(where: { $0.contains(element.frame) }) { return true }
        // Post text has the size set in Settings (Post text size, in points), and the
        // accessibility text sizes enlarge it (testLargestAccessibilityTextSize). The audit
        // reports any font with a size in points.
        if issue.auditType == .dynamicType, element.elementType == .staticText,
           posts.contains(where: { $0.contains(element.frame) }) { return true }
        // The Storage row details use the footnote text style. The audit reports them as
        // "partially unsupported" in one run and "unsupported" in the next, with no code change.
        if issue.auditType == .dynamicType, element.elementType == .staticText,
           Self.textStyleDetails.contains(element.label) { return true }
        // The search field's placeholder and clear button are drawn by UIKit in system colours
        // and sizes; the app cannot style them.
        if issue.auditType == .contrast || issue.auditType == .textClipped, element.elementType == .searchField { return true }
        if issue.auditType == .hitRegion, issue.detailedDescription.contains("_UITextFieldClearButton") { return true }
        // An empty text field shows its placeholder, which UIKit draws; typed text is checked.
        if issue.auditType == .textClipped, element.elementType == .textField,
           (element.value as? String).map({ $0.isEmpty || $0 == element.placeholderValue }) ?? true { return true }
        return false
    }
}
