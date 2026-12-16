import XCTest

final class FolioUITests: XCTestCase {
    @MainActor func testMathReader() {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchEnvironment["FOLIO_UI_RUN"] = UUID().uuidString
        app.launchEnvironment["FOLIO_UI_MATH"] = "1"
        app.launch()
        let equations = app.descendants(matching: .any).matching(identifier: "Display equation")
        XCTAssertTrue(equations.element(boundBy: 1).waitForExistence(timeout: 40))
        for i in 0..<2 {
            let frame = equations.element(boundBy: i).frame
            XCTAssertGreaterThan(frame.width, 90)
            XCTAssertGreaterThan(frame.height, 22)
            XCTAssertLessThanOrEqual(frame.maxX, app.frame.maxX)
        }
        let sample = XCTAttachment(screenshot: app.screenshot())
        sample.lifetime = .keepAlways
        add(sample)
    }

    @MainActor func testWideEquations() {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchEnvironment["FOLIO_UI_RUN"] = UUID().uuidString
        app.launchEnvironment["FOLIO_UI_MATH"] = "2"
        app.launch()
        let equations = app.descendants(matching: .any).matching(identifier: "Display equation")
        XCTAssertTrue(equations.element(boundBy: 2).waitForExistence(timeout: 35))
        let wide = equations.element(boundBy: 2)
        XCTAssertGreaterThan(wide.frame.width, app.frame.width - 60)
        let start = wide.frame.minX
        wide.swipeLeft()
        XCTAssertLessThan(wide.frame.minX, start)
    }

    @MainActor func testImageDocument() {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchEnvironment["FOLIO_UI_RUN"] = UUID().uuidString
        app.launchEnvironment["FOLIO_UI_PAGES"] = "1"
        app.launchArguments = ["-AppleLanguages", "(en)", "-AppleLocale", "en_GB"]
        app.launch()
        let options = app.buttons["Options for Chapters"]
        XCTAssertTrue(options.waitForExistence(timeout: 65))
        XCTAssertTrue(app.buttons["Cancel"].waitForNonExistence(timeout: 10))
        XCTAssertTrue(options.wait(for: \.isHittable, toEqual: true, timeout: 10))
        options.tap()
        let rename = app.buttons["Rename"]
        if !rename.waitForExistence(timeout: 4), options.isHittable { options.tap() }
        XCTAssertTrue(rename.waitForExistence(timeout: 8))
        rename.tap()
        let title = app.alerts.textFields.firstMatch
        XCTAssertTrue(title.waitForExistence(timeout: 8))
        title.tap()
        title.typeText(" revised")
        app.alerts.buttons["Save"].tap()
        XCTAssertTrue(app.buttons["Options for Chapters revised"].waitForExistence(timeout: 8))
        app.terminate()
        app.launch()
        let document = app.buttons.matching(NSPredicate(format: "label CONTAINS %@ AND NOT label BEGINSWITH %@", "Chapters revised", "Options for")).firstMatch
        XCTAssertTrue(document.waitForExistence(timeout: 20))
        document.tap()
        let original = app.buttons["Show original pages"]
        XCTAssertTrue(original.waitForExistence(timeout: 12))
        original.tap()
        let next = app.buttons["Next page"]
        XCTAssertTrue(next.waitForExistence(timeout: 10))
        next.tap()
        XCTAssertTrue(app.staticTexts["Page 2 of 2"].waitForExistence(timeout: 8))
        app.buttons["Reading"].tap()
        XCTAssertTrue(original.waitForExistence(timeout: 10))
    }

    @MainActor func testDocumentPicker() {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchEnvironment["FOLIO_UI_RUN"] = UUID().uuidString
        app.launchArguments = ["-AppleLanguages", "(en)", "-AppleLocale", "en_GB"]
        app.launch()
        let options = app.buttons["Library options"]
        XCTAssertTrue(options.waitForExistence(timeout: 40))
        options.tap()
        let documents = app.buttons["Documents"]
        XCTAssertTrue(documents.waitForExistence(timeout: 10))
        documents.tap()
        if !app.buttons["Import document"].waitForExistence(timeout: 4), documents.isHittable {
            documents.tap()
        }
        for label in ["Choose from Files", "Import document"] {
            let button = app.buttons[label]
            XCTAssertTrue(button.waitForExistence(timeout: 12))
            button.tap()
            let cancel = app.buttons["Cancel"].firstMatch
            if !cancel.waitForExistence(timeout: 28) {
                XCTFail("Files did not open from " + label)
                return
            }
            // Dismiss the Files sheet by its navigation area. During the
            // initial animation Cancel can share a hit target with More.
            let top = app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.12))
            let bottom = app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.92))
            top.press(forDuration: 0.15, thenDragTo: bottom)
            XCTAssertTrue(cancel.waitForNonExistence(timeout: 12))
            XCTAssertTrue(app.buttons["Import document"].isHittable)
        }
    }

    @MainActor func testReadAndResume() {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchEnvironment["FOLIO_UI_RUN"] = UUID().uuidString
        app.launchArguments = ["-AppleLanguages", "(en)", "-AppleLocale", "en_GB"]
        app.launch()
        let resume = app.buttons["currentPaper"]
        XCTAssertTrue(resume.waitForExistence(timeout: 10))
        resume.tap()
        let next = app.buttons["Next page"]
        XCTAssertTrue(next.waitForExistence(timeout: 5))
        next.tap()
        XCTAssertTrue(app.buttons["Jump to page, currently 2 of 5"].waitForExistence(timeout: 5))
        app.buttons["Read as text"].tap()
        XCTAssertTrue(app.buttons["Show PDF"].waitForExistence(timeout: 5))
        app.buttons["Appearance"].tap()
        let focus = app.switches["Focus"].firstMatch
        XCTAssertTrue(focus.waitForExistence(timeout: 5))
        let oldValue = focus.value as? String
        focus.tap()
        XCTAssertNotEqual(focus.value as? String, oldValue)
        focus.tap()
        XCTAssertEqual(focus.value as? String, oldValue)
        app.staticTexts["Reading style"].swipeDown()
        XCTAssertTrue(app.buttons["Library"].waitForExistence(timeout: 5))
        app.buttons["Library"].tap()
        XCTAssertTrue(resume.waitForExistence(timeout: 5))
        app.terminate()
        app.launch()
        XCTAssertTrue(resume.waitForExistence(timeout: 8))
        // Enter through the same URL as a cached Home or Lock Screen widget.
        app.open(URL(string: "folio-reader://resume")!)
        XCTAssertTrue(app.buttons["Show PDF"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.buttons["Jump to page, currently 2 of 5"].exists)
        app.buttons["Show PDF"].tap()
        XCTAssertTrue(app.buttons["Read as text"].waitForExistence(timeout: 5))
        app.buttons["Library"].tap()
        app.buttons["Add to library"].tap()
        XCTAssertTrue(app.textFields["Article link, PDF link or arXiv ID"].waitForExistence(timeout: 5))
        app.buttons["Cancel"].tap()
        XCTAssertTrue(resume.waitForExistence(timeout: 5))
        resume.tap()
        XCTAssertTrue(app.buttons["Jump to page, currently 2 of 5"].waitForExistence(timeout: 5))
    }
}
