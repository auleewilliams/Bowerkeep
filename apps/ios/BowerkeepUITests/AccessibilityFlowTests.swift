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
            ("Scan", "camera.shutter", "camera.shutter"),
            ("Collection", "collection.total", "collection.add"),
            ("Decks", "deck.open.Morning mist", "deck.new"),
            ("Value", "value.terms", "value.refresh")
        ]
        for (name, loaded, action) in screens {
            let tab = app.buttons["tab." + name.lowercased()]
            XCTAssertTrue(tab.waitForExistence(timeout: 15))
            XCTAssertTrue(tab.isEnabled)
            XCTAssertTrue(tab.isHittable)
            if name != "Scan" { tab.tap() }
            let content = app.descendants(matching: .any).matching(identifier: loaded).firstMatch
            XCTAssertTrue(content.waitForExistence(timeout: 15))
            if name == "Scan" {
                try assertFocusReadout(app, value: "No reading, SEEKING EDGES")
            } else if name == "Collection" {
                let filters = try orderedElements(app, identifiers: [
                    "collection.all", "collection.foil", "collection.highValue", "collection.inDecks"
                ])
                for filter in filters {
                    XCTAssertGreaterThanOrEqual(filter.frame.width, 44, filter.identifier)
                    XCTAssertGreaterThanOrEqual(filter.frame.height, 44, filter.identifier)
                }
            }
            let items = try orderedElements(app, identifiers: screens.map { "tab." + $0.0.lowercased() })
            XCTAssertEqual(items.map { $0.label }, screens.map { $0.0 })
            XCTAssertEqual(items.filter { $0.isSelected }.map { $0.label }, [name])
            for item in items {
                XCTAssertGreaterThanOrEqual(item.frame.width, 44)
                XCTAssertGreaterThanOrEqual(item.frame.height, 44)
            }
            try audit(app, action: action)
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
        try audit(app, action: "deck.rename")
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
        XCTAssertEqual(labels["backup.create"], "Create .bowerkeep backup")
        XCTAssertEqual(labels["settings.exportCSV"], "Export CSV")
        try audit(app, action: "settings.threshold")
        app.swipeUp()
        XCTAssertTrue(app.buttons["backup.create"].isHittable)
        capture(app, "File actions at largest text")
    }

    @MainActor
    func testQuickUndoHasAFullTargetAndNamesTheCopyBeingRemoved() throws {
        let app = launch()
        tap(app.buttons["camera.shutter"])
        let undo = app.buttons["scan.toastUndo"]
        XCTAssertTrue(undo.waitForExistence(timeout: 15))
        let feedback = try undo.snapshot()
        XCTAssertEqual(feedback.label, "Undo")
        XCTAssertEqual(feedback.value as? String, "River Gate, TST · 42 · EN, Non-foil")
        XCTAssertGreaterThanOrEqual(feedback.frame.width, 44)
        XCTAssertGreaterThanOrEqual(feedback.frame.height, 44)
    }

    @MainActor
    func testScanUndoIdentifiesTheExactCopyAndSummaryPresentsReviewBeforeRestart() throws {
        let app = launch(largeText: true)
        tap(app.buttons["camera.shutter"])
        let undo = app.buttons["scan.undo"]
        XCTAssertTrue(undo.wait(for: \.isEnabled, toEqual: true, timeout: 15))
        let previous = try undo.snapshot()
        try assertFocusReadout(app, value: "96%, STEADY")
        tap(app.buttons["scan.done"])
        XCTAssertTrue(app.staticTexts["summary.count"].waitForExistence(timeout: 15))
        capture(app, "Scan summary at largest text")
        let actions = try orderedElements(app, identifiers: [
            "summary.count", "summary.destination", "summary.unresolved", "summary.valuable",
            "summary.review", "summary.again"
        ])
        XCTAssertEqual(actions.first?.label, "1 card filed")
        XCTAssertTrue(app.buttons["summary.again"].isHittable)
        try audit(app, action: "summary.again")
        XCTAssertEqual(previous.label, "Undo")
        XCTAssertEqual(previous.value as? String, "River Gate, TST · 42 · EN, Non-foil")
        tap(app.buttons["summary.again"])
        XCTAssertTrue(undo.waitForExistence(timeout: 15))
        XCTAssertFalse(undo.isEnabled)
        XCTAssertNotEqual(undo.value as? String, previous.value as? String)
    }

    @MainActor
    private func assertFocusReadout(_ app: XCUIApplication, value: String) throws {
        let status = try app.descendants(matching: .any).matching(identifier: "camera.confidence").firstMatch.snapshot()
        XCTAssertEqual(status.label, "Title confidence")
        XCTAssertEqual(status.value as? String, value)
        XCTAssertGreaterThanOrEqual(status.frame.width, 44)
        XCTAssertGreaterThanOrEqual(status.frame.height, 44)
        XCTAssertLessThanOrEqual(app.buttons["scan.done"].frame.maxY, status.frame.minY)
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
    private func audit(_ app: XCUIApplication, action: String) throws {
        // XCTest's action audit is macOS-only. Verify each iPhone screen's
        // primary action directly and audit hit regions across the screen.
        let button = app.buttons[action]
        XCTAssertTrue(button.waitForExistence(timeout: 15), action)
        XCTAssertTrue(button.wait(for: \.isEnabled, toEqual: true, timeout: 15), action)
        XCTAssertTrue(button.isHittable, action)
        XCTAssertFalse(button.label.isEmpty, action)
        try app.performAccessibilityAudit(for: [.hitRegion, .sufficientElementDescription, .trait])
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
