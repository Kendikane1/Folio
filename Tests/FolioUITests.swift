import XCTest

final class FolioUITests: XCTestCase {
    @MainActor private func swipeBack(_ app: XCUIApplication) {
        let edge = app.coordinate(withNormalizedOffset: CGVector(dx: 0.02, dy: 0.5))
        let end = app.coordinate(withNormalizedOffset: CGVector(dx: 0.74, dy: 0.51))
        edge.press(forDuration: 0.08, thenDragTo: end)
    }

    @MainActor private func pressToDismiss(_ button: XCUIElement, untilGone element: XCUIElement) {
        button.press(forDuration: 0.12)
        if !element.waitForNonExistence(timeout: 2), button.isHittable { button.press(forDuration: 0.12) }
    }

    @MainActor func testDiscover() {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchEnvironment["FOLIO_UI_RUN"] = UUID().uuidString
        app.launch()
        let button = app.buttons["discoverButton"]
        XCTAssertTrue(button.wait(for: \.isHittable, toEqual: true, timeout: 35))
        XCTAssertEqual(button.label, "Discover papers")
        button.tap()
        let sheet = app.navigationBars["Discover"]
        if !sheet.waitForExistence(timeout: 3), button.isHittable { button.press(forDuration: 0.12) }
        XCTAssertTrue(sheet.waitForExistence(timeout: 12))
        XCTAssertTrue(app.staticTexts["Connect to browse new papers — your saved library is always offline."].waitForExistence(timeout: 8))
        let done = sheet.buttons["Done"]
        XCTAssertTrue(done.wait(for: \.isHittable, toEqual: true, timeout: 8))
        pressToDismiss(done, untilGone: sheet)
        XCTAssertTrue(sheet.waitForNonExistence(timeout: 10))
        XCTAssertTrue(button.wait(for: \.isHittable, toEqual: true, timeout: 8))
        XCTAssertTrue(app.buttons["currentPaper"].isHittable)
    }

    @MainActor func testLongDocumentNavigation() {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchEnvironment["FOLIO_UI_RUN"] = UUID().uuidString
        app.launchEnvironment["FOLIO_UI_LONG"] = "1"
        app.launch()
        let back = app.buttons["Documents"]
        XCTAssertTrue(back.waitForExistence(timeout: 35))
        XCTAssertTrue(app.staticTexts["Section 1"].waitForExistence(timeout: 15))
        app.swipeUp()
        app.swipeUp()
        let heading = app.staticTexts.matching(NSPredicate(format: "label BEGINSWITH 'Section '"))
            .allElementsBoundByIndex.first { $0.isHittable && $0.frame.midY > app.frame.midY }
        XCTAssertNotNil(heading)
        let name = heading!.label
        swipeBack(app)
        let item = app.buttons.matching(NSPredicate(format: "label CONTAINS 'Field guide' AND NOT label BEGINSWITH 'Options for'")).firstMatch
        XCTAssertTrue(item.waitForExistence(timeout: 10))
        item.tap()
        XCTAssertTrue(app.staticTexts[name].wait(for: \.isHittable, toEqual: true, timeout: 15))
        back.tap()
        XCTAssertTrue(item.waitForExistence(timeout: 10))
        app.buttons["Library"].tap()
        let paper = app.buttons["currentPaper"]
        XCTAssertTrue(paper.waitForExistence(timeout: 10))
        paper.tap()
        XCTAssertTrue(app.buttons["Next page"].waitForExistence(timeout: 12))
        swipeBack(app)
        XCTAssertTrue(paper.waitForExistence(timeout: 10))
    }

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
        let fitted = equations.element(boundBy: 2)
        let wide = equations.element(boundBy: 3)
        XCTAssertTrue(wide.waitForExistence(timeout: 35))
        XCTAssertGreaterThan(fitted.frame.width, app.frame.width - 60)
        XCTAssertLessThanOrEqual(fitted.frame.maxX, app.frame.maxX)
        XCTAssertGreaterThan(wide.frame.width, app.frame.width)
        let start = wide.frame.minX
        let y = wide.frame.midY / app.frame.height
        let right = app.coordinate(withNormalizedOffset: CGVector(dx: 0.83, dy: y))
        let left = app.coordinate(withNormalizedOffset: CGVector(dx: 0.2, dy: y))
        right.press(forDuration: 0.08, thenDragTo: left)
        XCTAssertLessThan(wide.frame.minX, start - 30)
        XCTAssertEqual(fitted.frame.minX, start, accuracy: 1)
    }

    @MainActor func testDefinitionRefresh() {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchEnvironment["FOLIO_UI_RUN"] = UUID().uuidString
        app.launchEnvironment["FOLIO_UI_MATH"] = "3"
        app.launch()
        let equations = app.descendants(matching: .any).matching(identifier: "Display equation")
        XCTAssertTrue(equations.element(boundBy: 2).waitForExistence(timeout: 35))
        XCTAssertTrue(app.staticTexts["with k = i + j"].exists)
        let refresh = app.buttons["Refresh formatting"]
        openMenu(app.buttons["Reading options"], showing: refresh, timeout: 8)
        refresh.tap()
        let refreshed = app.descendants(matching: .any)["formattingConfirmation"]
        XCTAssertTrue(refreshed.exists || refreshed.waitForExistence(timeout: 6))
        XCTAssertTrue(equations.element(boundBy: 2).waitForExistence(timeout: 8))
        let sample = XCTAttachment(screenshot: app.screenshot())
        sample.lifetime = .keepAlways
        add(sample)
    }

    @MainActor private func openMenu(_ button: XCUIElement, showing item: XCUIElement, timeout: TimeInterval) {
        XCTAssertTrue(button.wait(for: \.isHittable, toEqual: true, timeout: 8))
        button.tap()
        // A tap during a launch transition can be lost. Never toggle an open menu.
        if !item.waitForExistence(timeout: 3), button.isHittable, !item.exists { button.tap() }
        XCTAssertTrue(item.waitForExistence(timeout: timeout))
        XCTAssertTrue(item.wait(for: \.isHittable, toEqual: true, timeout: 8))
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
        let renamed = app.buttons["Options for Chapters revised"]
        XCTAssertTrue(renamed.waitForExistence(timeout: 15))
        let refresh = app.buttons["Refresh formatting"]
        openMenu(renamed, showing: refresh, timeout: 5)
        let confirmation = app.descendants(matching: .any)["formattingConfirmation"]
        XCTAssertFalse(confirmation.exists)
        refresh.tap()
        // Observe the short-lived success label immediately. Retry only a missed
        // selection, never an OCR job that already dismissed the menu.
        let confirmed = confirmation.exists || confirmation.waitForExistence(timeout: 2)
        if !confirmed, refresh.exists, refresh.isHittable { refresh.tap() }
        XCTAssertTrue(confirmed || confirmation.waitForExistence(timeout: 50))
        XCTAssertTrue(refresh.waitForNonExistence(timeout: 5))
        let document = app.buttons.matching(NSPredicate(format: "label CONTAINS %@ AND NOT label BEGINSWITH %@", "Chapters revised", "Options for")).firstMatch
        XCTAssertTrue(document.waitForExistence(timeout: 20))
        document.tap()
        let original = app.buttons["Show original pages"]
        if !original.waitForExistence(timeout: 3), document.isHittable { document.tap() }
        XCTAssertTrue(original.waitForExistence(timeout: 12))
        original.tap()
        let next = app.buttons["Next page"]
        XCTAssertTrue(next.waitForExistence(timeout: 10))
        app.swipeUp()
        XCTAssertTrue(app.staticTexts["Page 2 of 2"].waitForExistence(timeout: 8))
        swipeBack(app)
        XCTAssertTrue(app.staticTexts["Page 1 of 2"].waitForExistence(timeout: 8))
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
        let documents = app.buttons["Documents"]
        openMenu(options, showing: documents, timeout: 10)
        documents.tap()
        if !app.buttons["Import document"].waitForExistence(timeout: 4), documents.isHittable {
            documents.tap()
        }
        for label in ["Choose from Files", "Import document"] {
            let button = app.buttons[label]
            XCTAssertTrue(button.waitForExistence(timeout: 12))
            XCTAssertTrue(button.wait(for: \.isHittable, toEqual: true, timeout: 8))
            button.press(forDuration: 0.2)
            let browse = app.buttons["Browse"].firstMatch
            XCTAssertTrue(browse.waitForExistence(timeout: 28))
            let cancel = app.buttons["Cancel"].firstMatch
            if !cancel.waitForExistence(timeout: 28) {
                XCTFail("Files did not open from " + label)
                return
            }
            XCTAssertTrue(app.navigationBars.firstMatch.waitForExistence(timeout: 5))
            XCTAssertTrue(cancel.wait(for: \.isHittable, toEqual: true, timeout: 8))
            pressToDismiss(cancel, untilGone: cancel)
            XCTAssertTrue(cancel.waitForNonExistence(timeout: 12))
            XCTAssertTrue(browse.waitForNonExistence(timeout: 12))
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
        XCTAssertTrue(resume.wait(for: \.isHittable, toEqual: true, timeout: 5))
        resume.press(forDuration: 0.12)
        let next = app.buttons["Next page"]
        if !next.waitForExistence(timeout: 3), resume.isHittable { resume.press(forDuration: 0.12) }
        XCTAssertTrue(next.waitForExistence(timeout: 10))
        XCTAssertTrue(next.wait(for: \.isHittable, toEqual: true, timeout: 5))
        // Use the same short, single press for both reader controls after presentation.
        next.press(forDuration: 0.12)
        XCTAssertTrue(app.buttons["Jump to page, currently 2 of 5"].waitForExistence(timeout: 5))
        let textMode = app.buttons["Read as text"]
        XCTAssertTrue(textMode.wait(for: \.isHittable, toEqual: true, timeout: 5))
        textMode.press(forDuration: 0.12)
        let showPDF = app.buttons["Show PDF"]
        if !showPDF.waitForExistence(timeout: 3), textMode.isHittable { textMode.press(forDuration: 0.12) }
        XCTAssertTrue(app.buttons["Show PDF"].waitForExistence(timeout: 5))
        app.buttons["Reading options"].tap()
        app.buttons["Refresh formatting"].tap()
        XCTAssertTrue(app.descendants(matching: .any)["formattingConfirmation"].waitForExistence(timeout: 6))
        XCTAssertTrue(app.buttons["Show PDF"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.buttons["Jump to page, currently 2 of 5"].exists)
        app.buttons["Appearance"].tap()
        let focus = app.switches["Focus"].firstMatch
        XCTAssertTrue(focus.waitForExistence(timeout: 5))
        XCTAssertTrue(focus.wait(for: \.isHittable, toEqual: true, timeout: 5))
        // The accessible switch can span the label and the space before the control.
        let control = focus.coordinate(withNormalizedOffset: CGVector(dx: 1, dy: 0.5))
            .withOffset(CGVector(dx: -min(24, focus.frame.width / 2), dy: 0))
        let oldValue = focus.value as? String
        XCTAssertNotNil(oldValue)
        control.press(forDuration: 0.12)
        XCTAssertNotEqual(focus.value as? String, oldValue)
        control.press(forDuration: 0.12)
        XCTAssertEqual(focus.value as? String, oldValue)
        let styleTitle = app.staticTexts["Reading style"]
        let grab = styleTitle.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
        grab.press(forDuration: 0.15, thenDragTo: app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.96)))
        XCTAssertTrue(styleTitle.waitForNonExistence(timeout: 8))
        XCTAssertTrue(app.buttons["Library"].wait(for: \.isHittable, toEqual: true, timeout: 8))
        app.buttons["Library"].tap()
        XCTAssertTrue(resume.waitForExistence(timeout: 5))
        app.terminate()
        app.launch()
        XCTAssertTrue(resume.waitForExistence(timeout: 8))
        // Enter through the same URL as a cached Home or Lock Screen widget.
        app.open(URL(string: "folio-reader://resume")!)
        XCTAssertTrue(app.buttons["Show PDF"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.buttons["Jump to page, currently 2 of 5"].exists)
        let original = app.buttons["Show PDF"]
        XCTAssertTrue(original.wait(for: \.isHittable, toEqual: true, timeout: 5))
        original.press(forDuration: 0.12)
        let readText = app.buttons["Read as text"]
        if !readText.waitForExistence(timeout: 3), original.isHittable { original.press(forDuration: 0.12) }
        XCTAssertTrue(app.buttons["Read as text"].waitForExistence(timeout: 5))
        app.buttons["Library"].tap()
        app.buttons["Add to library"].tap()
        XCTAssertTrue(app.textFields["Article link, PDF link or arXiv ID"].waitForExistence(timeout: 5))
        app.buttons["Cancel"].tap()
        XCTAssertTrue(resume.waitForExistence(timeout: 5))
        XCTAssertTrue(resume.wait(for: \.isHittable, toEqual: true, timeout: 5))
        resume.press(forDuration: 0.12)
        let resumedPage = app.buttons["Jump to page, currently 2 of 5"]
        if !resumedPage.waitForExistence(timeout: 3), resume.isHittable { resume.press(forDuration: 0.12) }
        XCTAssertTrue(app.buttons["Jump to page, currently 2 of 5"].waitForExistence(timeout: 5))
    }
}
