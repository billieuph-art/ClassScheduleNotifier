import XCTest

/// Run as an iOS UI test against Classio. These checks don't add or delete
/// courses. The app under test must be in portrait, with no system alert open.
final class CourseRevealUITests: XCTestCase {
    private let app = XCUIApplication()

    override func setUp() {
        continueAfterFailure = false
        app.launchArguments = [
            "-hasOnboarded", "YES", "-classioLanguage", "zh-Hans",
            "-autoLiveActivity", "NO", "-autoClassifyPhotos", "NO",
            "-semesterStart", String(Date().addingTimeInterval(-14 * 86400).timeIntervalSinceReferenceDate)
        ]
        app.launch()
    }

    private func visible(_ element: XCUIElement, file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertTrue(element.waitForExistence(timeout: 10), "\(element) is missing", file: file, line: line)
        XCTAssertTrue(element.isHittable, file: file, line: line)
    }

    private func drag(_ x: CGFloat, _ y: CGFloat, to endX: CGFloat, _ endY: CGFloat) {
        let from = app.coordinate(withNormalizedOffset: CGVector(dx: x, dy: y))
        let to = app.coordinate(withNormalizedOffset: CGVector(dx: endX, dy: endY))
        from.press(forDuration: 0.09, thenDragTo: to, withVelocity: .slow, thenHoldForDuration: 0.4)
    }

    private func assertGlassButton(_ frame: CGRect, file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertEqual(frame.width, 44, accuracy: 0.001, file: file, line: line)
        XCTAssertEqual(frame.height, 44, accuracy: 0.001, file: file, line: line)
        XCTAssertGreaterThan(frame.midX, app.frame.midX, file: file, line: line)
        XCTAssertLessThan(frame.midY, app.frame.midY, file: file, line: line)
    }

    func testIconRoundTrips() {
        let toolbar = app.buttons["importToolbar"]
        let close = app.buttons["cancelImport"]
        visible(toolbar)
        let importFrame = toolbar.frame
        assertGlassButton(importFrame)
        print("REVEAL-ICON import", importFrame, app.frame)
        toolbar.tap()
        visible(close)
        close.tap()
        visible(toolbar)
        XCTAssertEqual(toolbar.frame, importFrame)

        app.tabBars.buttons["课表"].tap()
        let plus = app.buttons["addCourse"]
        let cancel = app.buttons["cancelCourse"]
        visible(plus)
        let addFrame = plus.frame
        assertGlassButton(addFrame)
        print("REVEAL-ICON plus", addFrame, app.frame)
        plus.tap()
        visible(cancel)
        XCTAssertFalse(app.buttons["saveCourse"].isEnabled)
        cancel.tap()
        visible(plus)
        XCTAssertEqual(plus.frame, addFrame)
        plus.doubleTap()
        visible(cancel)
        XCTAssertEqual(app.buttons.matching(identifier: "cancelCourse").count, 1)
        drag(0.012, 0.47, to: 0.87, 0.47)
        visible(plus)
        XCTAssertEqual(plus.frame, addFrame)
    }

    func testShortDragKeepsUnsavedText() {
        app.tabBars.buttons["课表"].tap()
        let plus = app.buttons["addCourse"]
        visible(plus)
        plus.tap()
        let name = app.textFields["courseName"]
        visible(name)
        name.tap()
        name.typeText("Temporary")
        XCTAssertEqual(name.value as? String, "Temporary")
        drag(0.5, 0.09, to: 0.5, 0.18)
        visible(name)
        XCTAssertEqual(name.value as? String, "Temporary")
        drag(0.5, 0.09, to: 0.5, 0.69)
        visible(plus)
        plus.tap()
        visible(name)
        XCTAssertNotEqual(name.value as? String, "Temporary")
        XCTAssertFalse(app.buttons["saveCourse"].isEnabled)
        app.buttons["cancelCourse"].tap()
        visible(plus)
    }

    func testNestedImportAndSwipeBack() {
        let toolbar = app.buttons["importToolbar"]
        visible(toolbar)
        toolbar.tap()
        let paste = app.buttons["pasteTable"]
        visible(paste)
        paste.tap()
        let text = app.textViews.firstMatch
        visible(text)
        app.buttons["取消"].firstMatch.tap()
        visible(paste)
        drag(0.01, 0.51, to: 0.14, 0.51)
        visible(paste)
        drag(0.01, 0.51, to: 0.85, 0.51)
        visible(toolbar)
    }

    /// This also exercises the return from an editor with a cancelled gesture.
    /// It reads the fixture installed on the test device without writing to it.
    func testVisibleCardsKeepTheirPositions() throws {
        app.tabBars.buttons["课表"].tap()
        let cards = app.buttons.matching(identifier: "weekCourse")
        try XCTSkipUnless(cards.firstMatch.waitForExistence(timeout: 3), "Needs a course in this week")
        let viewport = app.frame.insetBy(dx: 0, dy: 105)
        let displayed = cards.allElementsBoundByIndex.filter { $0.isHittable && viewport.contains($0.frame) }
        try XCTSkipIf(displayed.isEmpty, "Needs a fully visible card")
        let cancel = app.buttons["cancelCourse"]
        let field = app.textFields["courseName"]
        for card in [displayed.first, displayed.last].compactMap({ $0 }) {
            let frame = card.frame
            let label = card.label
            card.tap()
            visible(field)
            let name = try XCTUnwrap(field.value as? String)
            XCTAssertFalse(name.isEmpty)
            XCTAssertTrue(label.contains(name))
            drag(0.5, 0.09, to: 0.5, 0.165)
            visible(cancel)
            XCTAssertEqual(field.value as? String, name)
            cancel.tap()
            visible(card)
            XCTAssertEqual(card.frame, frame)
            XCTAssertEqual(card.label, label)
        }
    }

    func testRepeatedImportEntryPoints() throws {
        let empty = app.buttons["importEmpty"]
        try XCTSkipUnless(empty.waitForExistence(timeout: 3), "Needs an empty timetable")
        let emptyFrame = empty.frame
        let toolbar = app.buttons["importToolbar"]
        let toolbarFrame = toolbar.frame
        for entry in [empty, toolbar, empty] {
            visible(entry)
            entry.tap()
            visible(app.buttons["pasteTable"])
            let close = app.buttons["cancelImport"]
            visible(close)
            close.tap()
            visible(empty)
            visible(toolbar)
            XCTAssertEqual(empty.frame, emptyFrame)
            XCTAssertEqual(toolbar.frame, toolbarFrame)
        }
    }
}
