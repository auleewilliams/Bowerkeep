import XCTest

final class ScanSessionFlowTests: XCTestCase {
    @MainActor
    private func launch(_ arguments: [String] = []) -> XCUIApplication {
        continueAfterFailure = false
        executionTimeAllowance = 240
        let app = XCUIApplication()
        app.launchEnvironment["BOWERKEEP_UI_TEST"] = "1"
        app.launchArguments += [
            "-BowerkeepSimulatedScanner", "-BowerkeepTestCatalogue",
            "-AppleLanguages", "(en)", "-AppleLocale", "en_AU"
        ] + arguments
        app.launch()
        return app
    }

    @MainActor
    func testContinuousScanFinishAndUndoThenReviewTheUnresolvedPrintingFromTheSummary() {
        let app = launch()
        let shutter = app.buttons["camera.shutter"]
        let tally = app.buttons["scan.configure"]
        check(tally, value: "0 cards filed")
        tap(shutter)
        check(tally, value: "1 card filed")
        XCTAssertFalse(tally.isEnabled)
        check(tally, value: "Collection")
        capture(app, "Scan with tally")

        tap(shutter)
        let foil = app.buttons["scan.finish.foil"]
        check(foil, label: "A$24.00")
        check(app.buttons["scan.finish.etched"], label: "No price")
        capture(app, "Choose finish")
        tap(foil)
        check(tally, value: "2 cards filed")
        tap(shutter)
        let later = app.buttons["scan.later"]
        check(app.buttons["scan.candidate.MST.12"], label: "Frost Harbour")
        capture(app, "Printing review")
        tap(later)
        check(tally, value: "2 cards filed")
        tap(app.buttons["scan.done"])
        check(app.staticTexts["summary.count"], label: "2 cards filed")
        check(app.staticTexts["summary.unresolved"], label: "1 unresolved")
        check(app.staticTexts["summary.valuable"], label: "1 new")
        check(app.staticTexts["summary.valuable"], label: "A$20")
        check(app.staticTexts["summary.highValue.TST.91.foil"], label: "A$24.00")
        capture(app, "Session summary")
        tap(app.buttons["summary.review"])
        tap(app.buttons["scan.viewAll"])
        let alternate = app.buttons["scan.candidate.ASH.108"]
        check(alternate, label: "Frost Harbour")
        tap(alternate)
        check(app.staticTexts["summary.count"], label: "3 cards filed")
        check(app.staticTexts["summary.unresolved"], label: "0 unresolved")
        XCTAssertTrue(app.buttons["summary.review"].exists)
        XCTAssertFalse(app.buttons["summary.review"].isEnabled)
        tap(app.buttons["summary.again"])
        check(tally, value: "0 cards filed")
        tap(shutter)
        check(tally, value: "1 card filed")
        tap(app.buttons["scan.undo"])
        check(tally, value: "0 cards filed")
        XCTAssertFalse(app.buttons["scan.undo"].isEnabled)
    }

    @MainActor
    func testChooseADeckAndConditionThenCancelFinishAndKeepScanning() {
        let app = launch(["-BowerkeepExampleDeck"])
        let tally = app.buttons["scan.configure"]
        tap(tally)
        tap(app.buttons["scan.destination.Morning mist"])
        tap(app.buttons["scan.condition.played"])
        capture(app, "Scan destination")
        tap(app.buttons["scan.apply"])
        check(tally, value: "Morning mist")
        check(tally, value: "Played")
        let shutter = app.buttons["camera.shutter"]
        tap(shutter)
        check(tally, value: "1 card filed")
        tap(shutter)
        tap(app.buttons["scan.later"])
        tap(shutter)
        tap(app.buttons["scan.candidate.MST.12"])
        check(tally, value: "2 cards filed")
        tap(app.buttons["scan.undo"])
        check(tally, value: "1 card filed")
        tap(app.buttons["scan.done"])
        check(app.staticTexts["summary.count"], label: "1 card filed")
        check(app.staticTexts["summary.destination"], label: "Morning mist")
        check(app.staticTexts["summary.destination"], label: "Played")
        check(app.staticTexts["summary.unresolved"], label: "1 unresolved")
        tap(app.buttons["summary.review"])
        tap(app.buttons["scan.finish.nonfoil"])
        check(app.staticTexts["summary.count"], label: "2 cards filed")
        check(app.staticTexts["summary.unresolved"], label: "0 unresolved")
    }

    @MainActor
    func testPermissionDenialStillAllowsAnExplicitChoiceAndSessionSummary() {
        let app = launch(["-BowerkeepCameraDenied"])
        XCTAssertTrue(app.staticTexts["Camera access is off"].waitForExistence(timeout: 15))
        XCTAssertFalse(app.buttons["camera.shutter"].exists)
        tap(app.buttons["camera.manualSearch"])
        let name = app.textFields["search.query"]
        tap(name)
        name.typeText("River Gate")
        tap(app.buttons["search.submit"])
        let choice = app.buttons["search.choose.TST.42"]
        check(choice, label: "River Gate")
        tap(choice)
        check(app.buttons["scan.configure"], value: "1 card filed")
        tap(app.buttons["scan.done"])
        check(app.staticTexts["summary.count"], label: "1 card filed")
        check(app.staticTexts["summary.destination"], label: "Collection")
        check(app.staticTexts["summary.destination"], label: "Near Mint")
        check(app.staticTexts["summary.unresolved"], label: "0 unresolved")
        tap(app.buttons["summary.again"])
        XCTAssertTrue(app.buttons["camera.manualSearch"].waitForExistence(timeout: 5))
        XCTAssertFalse(app.buttons["camera.shutter"].exists)
    }

    @MainActor
    func testNameSearchCanFindAnOlderPrintingWithoutInferringItFromTheFirstResult() {
        let app = launch(["-BowerkeepCameraDenied"])
        tap(app.buttons["camera.manualSearch"])
        let name = app.textFields["search.query"]
        tap(name)
        name.typeText("Frost Harbour")
        tap(app.buttons["search.submit"])
        let older = app.buttons["search.choose.ASH.108"]
        check(app.buttons["search.choose.MST.12"], label: "Frost Harbour")
        XCTAssertFalse(older.exists)
        tap(app.buttons["search.viewAll.MST.12"])
        check(older, label: "Ash and Snow")
        if !older.isHittable { app.swipeUp() }
        capture(app, "Manual printing choices")
        tap(older)
        check(app.buttons["scan.configure"], value: "1 card filed")
        tap(app.buttons["scan.done"])
        check(app.staticTexts["summary.count"], label: "1 card filed")
        check(app.staticTexts["summary.unresolved"], label: "0 unresolved")
    }

    @MainActor
    func testCompetingPrintingsShowTheFinishBeforeEitherCanFile() {
        let app = launch(["-BowerkeepCompetingScans"])
        tap(app.buttons["camera.shutter"])
        let candidates = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'scan.candidate.TST.42'"))
        XCTAssertTrue(candidates.element(boundBy: 1).waitForExistence(timeout: 15))
        XCTAssertEqual(candidates.count, 2)
        let a = candidates.element(boundBy: 0)
        let b = candidates.element(boundBy: 1)
        capture(app, "Competing scan matches")
        XCTAssertNotEqual(a.identifier, b.identifier)
        let etched = a.label.contains("Etched") ? a : b
        XCTAssertTrue(etched.label.contains("Etched"))
        XCTAssertTrue((a.label.contains("Etched") ? b : a).label.contains("Non-foil"))
        let search = app.buttons["scan.search"]
        if !search.isHittable { app.swipeUp() }
        tap(search)
        let field = app.textFields["search.query"]
        tap(field)
        field.typeText("River Gate")
        tap(app.buttons["search.submit"])
        let choices = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'search.choose.TST.42'"))
        XCTAssertTrue(choices.element(boundBy: 1).waitForExistence(timeout: 15))
        XCTAssertEqual(choices.count, 2)
        let x = choices.element(boundBy: 0)
        let y = choices.element(boundBy: 1)
        XCTAssertNotEqual(x.identifier, y.identifier)
        let selected = x.label.contains("Etched") ? x : y
        XCTAssertTrue(selected.label.contains("Etched"))
        XCTAssertTrue((x.label.contains("Etched") ? y : x).label.contains("Non-foil"))
        if !selected.isHittable { app.swipeUp() }
        tap(selected)
        check(app.buttons["scan.configure"], value: "1 card filed")
        tap(app.buttons["scan.done"])
        check(app.staticTexts["summary.count"], label: "1 card filed")
        check(app.staticTexts["summary.unresolved"], label: "0 unresolved")
    }

    @MainActor
    func testDuplicateDeckNamesAreDistinctInThePickerTallyAndSummary() {
        let app = launch(["-BowerkeepCompetingDecks"])
        let tally = app.buttons["scan.configure"]
        tap(tally)
        let decks = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'scan.destination.Morning mist'"))
        let first = decks.element(boundBy: 0)
        let second = decks.element(boundBy: 1)
        XCTAssertTrue(second.waitForExistence(timeout: 15))
        XCTAssertEqual(decks.count, 2)
        capture(app, "Deck destinations")
        XCTAssertNotEqual(first.identifier, second.identifier)
        XCTAssertNotEqual(first.label, second.label)
        check(app.buttons["scan.destination.collection"], label: "Collection")
        check(app.buttons["scan.destination.Collection (deck 1)"], label: "Collection (deck 1)")
        let name = second.label
        XCTAssertTrue(name.contains("Morning mist"))
        tap(second)
        let selected = expectation(for: NSPredicate(format: "selected == true"), evaluatedWith: second)
        wait(for: [selected], timeout: 10)
        XCTAssertTrue(second.isSelected)
        tap(app.buttons["scan.apply"])
        check(tally, value: name)
        tap(app.buttons["camera.shutter"])
        check(tally, value: "1 card filed")
        tap(app.buttons["scan.done"])
        check(app.staticTexts["summary.destination"], label: name)
        check(app.staticTexts["summary.count"], label: "1 card filed")
    }

    @MainActor
    private func tap(_ element: XCUIElement, file: StaticString = #filePath, line: UInt = #line) {
        // A single accessibility snapshot can take several seconds on the hosted
        // simulator. Require all three conditions together before sending a tap.
        let predicate = NSPredicate(format: "exists == true AND hittable == true AND enabled == true")
        let ready = expectation(for: predicate, evaluatedWith: element)
        wait(for: [ready], timeout: 23)
        XCTAssertTrue(element.exists, "Missing \(element)", file: file, line: line)
        element.tap()
    }

    @MainActor
    private func check(_ element: XCUIElement, label: String) {
        let match = expectation(for: NSPredicate(format: "exists == true AND label CONTAINS %@", label),
                                evaluatedWith: element)
        wait(for: [match], timeout: 15)
    }

    @MainActor
    private func check(_ element: XCUIElement, value: String) {
        let match = expectation(for: NSPredicate(format: "exists == true AND value CONTAINS %@", value),
                                evaluatedWith: element)
        wait(for: [match], timeout: 15)
    }

    @MainActor
    private func capture(_ app: XCUIApplication, _ title: String) {
        #if targetEnvironment(simulator)
        let image = XCTAttachment(data: app.screenshot().pngRepresentation, uniformTypeIdentifier: "public.png")
        image.name = title
        image.lifetime = .keepAlways
        add(image)
        #endif
    }
}
