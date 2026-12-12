import XCTest

final class FolioUITests: XCTestCase {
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
