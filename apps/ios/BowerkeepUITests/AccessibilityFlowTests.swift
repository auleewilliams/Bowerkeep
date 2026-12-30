import XCTest

final class AccessibilityFlowTests: XCTestCase {
    @MainActor
    private func launch(largeText: Bool = false) -> XCUIApplication {
        continueAfterFailure = false
        executionTimeAllowance = 240
        let app = XCUIApplication()
        app.launchEnvironment["BOWERKEEP_UI_TEST"] = "1"
        app.launchArguments += [
            "-BowerkeepSimulatedScanner", "-BowerkeepTestCatalogue", "-BowerkeepExampleCollection",
            "-AppleLanguages", "(en)", "-AppleLocale", "en_AU"
        ]
        if largeText {
            app.launchArguments += [
                "-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryAccessibilityXXXL"
            ]
        }
        InventoryTestApp.launch(app, in: self)
        return app
    }

    @MainActor
    func testPrimaryScreensExposeOrderedNamedTabsAndAccessibleActions() throws {
        let app = launch()
        let screens = [
            ("Scan", "camera.shutter"), ("Collection", "collection.total"),
            ("Decks", "deck.open.Morning mist"), ("Value", "value.terms")
        ]
        for (name, loaded) in screens {
            let tab = app.buttons["tab." + name.lowercased()]
            XCTAssertTrue(tab.waitForExistence(timeout: 15))
            if name != "Scan" { tab.tap() }
            let content = app.descendants(matching: .any).matching(identifier: loaded).firstMatch
            XCTAssertTrue(content.waitForExistence(timeout: 15))
            let items = try orderedElements(app, identifiers: screens.map { "tab." + $0.0.lowercased() })
            XCTAssertEqual(items.map { $0.label }, screens.map { $0.0 })
            XCTAssertEqual(items.filter { $0.isSelected }.map { $0.label }, [name])
            for item in items {
                XCTAssertGreaterThanOrEqual(item.frame.width, 44)
                XCTAssertGreaterThanOrEqual(item.frame.height, 44)
            }
            try audit(app)
        }
    }

    @MainActor
    func testLargestTypeKeepsDeckNavigationClearOfEditingControls() throws {
        let app = launch(largeText: true)
        tap(app.buttons["tab.decks"])
        tap(app.buttons["deck.open.Morning mist"])
        XCTAssertTrue(app.staticTexts["deck.commanders"].waitForExistence(timeout: 15))
        capture(app, "Deck actions at largest text")
        let navigation = try orderedElements(app, identifiers: ["deck.back", "deck.rename", "deck.delete"])
        XCTAssertEqual(navigation.map { $0.label }, ["Back to decks", "Rename", "Delete deck"])
        for button in navigation {
            XCTAssertGreaterThanOrEqual(button.frame.width, 44)
            XCTAssertGreaterThanOrEqual(button.frame.height, 44)
        }
        let back = try XCTUnwrap(navigation.first)
        for edit in navigation.dropFirst() {
            XCTAssertLessThanOrEqual(back.frame.maxY, edit.frame.minY)
        }
        try audit(app)
        tap(app.buttons["deck.rename"])
        XCTAssertTrue(app.textFields["deck.name"].waitForExistence(timeout: 15))
    }

    @MainActor
    func testSettingsReadValuesWithTheirMeaningBeforeTheFileActionsAtLargestType() throws {
        let app = launch(largeText: true)
        tap(app.buttons["tab.collection"])
        tap(app.buttons["collection.settings"])
        let export = app.buttons["settings.exportCSV"]
        XCTAssertTrue(export.waitForExistence(timeout: 15))
        XCTAssertTrue(export.wait(for: \.isEnabled, toEqual: true, timeout: 15))
        capture(app, "Settings at largest text")
        let items = try orderedElements(app, identifiers: [
            "settings.threshold", "settings.condition", "settings.confidence",
            "backup.last", "backup.create", "backup.restore", "settings.exportCSV"
        ])
        let labels = items.reduce(into: [String: String]()) { $0[$1.identifier] = $1.label }
        XCTAssertEqual(labels["settings.threshold"], "High-value threshold, A$20.00")
        XCTAssertEqual(labels["settings.condition"], "Default condition, Near Mint")
        XCTAssertEqual(labels["settings.confidence"], "Auto-add confidence gate, 0.85. Below this, cards go to review.")
        XCTAssertEqual(labels["backup.last"], "Last backup, No backup yet")
        XCTAssertEqual(labels["settings.exportCSV"], "Export CSV")
        try audit(app)
        app.swipeUp()
        XCTAssertTrue(app.buttons["backup.create"].isHittable)
        capture(app, "File actions at largest text")
    }

    @MainActor
    func testScanUndoIdentifiesTheExactCopyAndSummaryPresentsReviewBeforeRestart() throws {
        let app = launch(largeText: true)
        tap(app.buttons["camera.shutter"])
        let undo = app.buttons["scan.undo"]
        XCTAssertTrue(undo.wait(for: \.isEnabled, toEqual: true, timeout: 15))
        let previous = try undo.snapshot()
        tap(app.buttons["scan.done"])
        XCTAssertTrue(app.staticTexts["summary.count"].waitForExistence(timeout: 15))
        capture(app, "Scan summary at largest text")
        let actions = try orderedElements(app, identifiers: [
            "summary.count", "summary.destination", "summary.unresolved", "summary.valuable",
            "summary.review", "summary.again"
        ])
        XCTAssertEqual(actions.first?.label, "1 card filed")
        XCTAssertTrue(app.buttons["summary.again"].isHittable)
        try audit(app)
        XCTAssertEqual(previous.label, "Undo")
        XCTAssertEqual(previous.value as? String, "River Gate, TST · 42 · EN, Non-foil")
        tap(app.buttons["summary.again"])
        XCTAssertTrue(undo.waitForExistence(timeout: 15))
        XCTAssertFalse(undo.isEnabled)
        XCTAssertNotEqual(undo.value as? String, previous.value as? String)
    }

    /// Use one immutable accessibility tree, walking children in their exposed
    /// order. A missing, duplicated or reordered element must fail the check.
    @MainActor
    private func orderedElements(
        _ app: XCUIApplication, identifiers: [String]
    ) throws -> [any XCUIElementSnapshot] {
        var stack = [try app.snapshot()]
        var found: [any XCUIElementSnapshot] = []
        while let item = stack.popLast() {
            if identifiers.contains(item.identifier) { found.append(item) }
            stack.append(contentsOf: item.children.reversed())
        }
        XCTAssertEqual(found.map { $0.identifier }, identifiers)
        return found
    }

    @MainActor
    private func audit(_ app: XCUIApplication) throws {
        // XCTest reports every issue from these audits. The geometry, label
        // and Dynamic Type assertions above cover the app's specific controls.
        try app.performAccessibilityAudit(for: [.action, .sufficientElementDescription, .trait])
    }

    @MainActor
    private func tap(_ button: XCUIElement) {
        XCTAssertTrue(button.waitForExistence(timeout: 15))
        XCTAssertTrue(button.isEnabled || button.wait(for: \.isEnabled, toEqual: true, timeout: 15))
        button.tap()
    }

    @MainActor
    private func capture(_ app: XCUIApplication, _ name: String) {
        #if targetEnvironment(simulator)
        let capture = XCTAttachment(data: app.screenshot().pngRepresentation, uniformTypeIdentifier: "public.png")
        capture.name = name
        capture.lifetime = .keepAlways
        add(capture)
        #endif
    }
}
