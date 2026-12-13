import XCTest

final class FolioUITests: XCTestCase {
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
