import XCTest

final class ValueFlowTests: XCTestCase {
    @MainActor
    private func launch(extra: [String] = []) -> XCUIApplication {
        continueAfterFailure = false
        executionTimeAllowance = 240
        let app = XCUIApplication()
        app.launchEnvironment["BOWERKEEP_UI_TEST"] = "1"
        app.launchArguments += [
            "-BowerkeepSimulatedScanner", "-BowerkeepTestCatalogue", "-BowerkeepExampleCollection",
            "-BowerkeepInspectHandoff", "-AppleLanguages", "(en)", "-AppleLocale", "en_AU"
        ] + extra
        app.launch()
        XCTAssertTrue(app.wait(for: .runningForeground, timeout: 15))
        return app
    }

    @MainActor
    func testPublicBuylistReceivesOnlyItsURLAfterTheDisclaimer() {
        let app = launch()
        tap(app.buttons["tab.value"])
        expect(app.staticTexts["value.threshold"], "A$20")
        expect(app.staticTexts["value.terms"], "Verify current acceptance terms")
        expect(app.staticTexts["value.nearMint"], "Near Mint only")
        let etched = app.staticTexts["value.nearMint.MST.69"]
        expect(etched, "Rook of Snow")
        expect(etched, "Etched")
        expect(etched, "A$28.50")
        expect(app.staticTexts["value.other.MST.38"], "Played")
        expect(app.staticTexts["value.other.MST.38"], "A$28.20")
        XCTAssertFalse(app.staticTexts["value.nearMint.MST.38"].exists)
        expect(app.staticTexts["value.unconfirmed.MST.82"], "No price")
        XCTAssertFalse(app.staticTexts["value.nearMint.TST.42"].exists)
        capture(app, "Value")
        tap(app.buttons["value.refresh"])
        expect(app.staticTexts["value.refreshStatus"], "checked")
        let link = app.descendants(matching: .any).matching(identifier: "value.buylist").firstMatch
        if !link.isHittable { app.swipeUp() }
        expect(app.staticTexts["value.disclaimer"], "Never a confirmed offer")
        XCTAssertTrue(link.isHittable)
        XCTAssertGreaterThanOrEqual(link.frame.height, 44)
        tap(link)
        // The test host intercepts the system OpenURLAction before leaving the app.
        let received = app.staticTexts["value.openedURL"]
        XCTAssertTrue(received.waitForExistence(timeout: 10))
        XCTAssertEqual(received.label, "https://www.mtgmate.com.au/buylist/")
    }

    @MainActor
    func testChangingTheThresholdUpdatesCollectionValueAndTheScanSummary() {
        let app = launch()
        tap(app.buttons["tab.collection"])
        tap(app.buttons["collection.settings"])
        let threshold = app.buttons["settings.threshold"]
        expect(threshold, "A$20.00")
        tap(threshold)
        let field = app.textFields["threshold.amount"]
        tap(field)
        field.typeText("8.10")
        capture(app, "Edit threshold")
        tap(app.buttons["threshold.save"])
        expect(threshold, "A$8.10")
        capture(app, "Value settings")
        tap(app.buttons["settings.done"])
        expect(app.buttons["collection.highValue"], "A$8.10+")
        tap(app.buttons["collection.highValue"])
        expect(app.buttons["collection.row.TST.42"].firstMatch, "River Gate")
        tap(app.buttons["tab.value"])
        expect(app.staticTexts["value.threshold"], "A$8.10")
        let river = app.staticTexts["value.nearMint.TST.42"]
        expect(river, "2 copies")
        expect(river, "A$16.20 total")
        expect(river, "A$8.10 each")
        capture(app, "Grouped values")
        tap(app.buttons["tab.scan"])
        tap(app.buttons["camera.shutter"])
        let filed = expectation(
            for: NSPredicate(format: "value CONTAINS %@", "1 card filed"), evaluatedWith: app.buttons["scan.configure"]
        )
        wait(for: [filed], timeout: 15)
        tap(app.buttons["scan.done"])
        expect(app.staticTexts["summary.valuable"], "1 new high-value card at A$8.10")
    }

    @MainActor
    func testLargestTextKeepsThePerCopyValueAndConditionAccessible() {
        let app = launch(extra: ["-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryAccessibilityXXXL"])
        tap(app.buttons["tab.value"])
        let first = app.staticTexts["value.nearMint.MST.17"]
        expect(first, "Near Mint")
        expect(first, "A$36.45 each")
        expect(first, "Sample market")
        let refresh = app.buttons["value.refresh"]
        XCTAssertGreaterThanOrEqual(refresh.frame.height, 44)
        XCTAssertTrue(refresh.isHittable)
        capture(app, "Value large text")
    }

    @MainActor
    private func expect(_ element: XCUIElement, _ text: String) {
        let match = expectation(for: NSPredicate(format: "exists == true AND label CONTAINS %@", text),
                                evaluatedWith: element)
        wait(for: [match], timeout: 15)
    }

    @MainActor
    private func tap(_ element: XCUIElement, file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertTrue(element.waitForExistence(timeout: 15), file: file, line: line)
        XCTAssertTrue(element.isEnabled || element.wait(for: \.isEnabled, toEqual: true, timeout: 10),
                      file: file, line: line)
        element.tap()
    }

    @MainActor
    private func capture(_ app: XCUIApplication, _ name: String) {
        #if targetEnvironment(simulator)
        let image = XCTAttachment(data: app.screenshot().pngRepresentation, uniformTypeIdentifier: "public.png")
        image.name = name
        image.lifetime = .keepAlways
        add(image)
        #endif
    }
}
