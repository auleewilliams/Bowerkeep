import XCTest

final class BackupFlowTests: XCTestCase {
    @MainActor
    private func exampleCollection(extra: [String] = [], scanFirst: Bool = false) -> XCUIApplication {
        continueAfterFailure = false
        executionTimeAllowance = 240
        let app = XCUIApplication()
        app.launchEnvironment["BOWERKEEP_UI_TEST"] = "1"
        app.launchArguments += [
            "-BowerkeepSimulatedScanner", "-BowerkeepTestCatalogue", "-BowerkeepBackupFixture",
            "-AppleLanguages", "(en)", "-AppleLocale", "en_AU"
        ] + extra
        InventoryTestApp.launch(app, in: self)
        if scanFirst {
            tap(app.buttons["camera.shutter"])
            let added = expectation(for: NSPredicate(format: "value CONTAINS '1 card filed'"),
                                    evaluatedWith: app.buttons["scan.configure"])
            wait(for: [added], timeout: 15)
        }
        tap(app.buttons["tab.collection"])
        expect(app.staticTexts["collection.total"], contains: scanFirst ? "4 physical copies" : "3 physical copies")
        tap(app.buttons["collection.settings"])
        return app
    }

    @MainActor
    func testVerifiedBackupOffersTheSystemShareSheet() {
        let app = exampleCollection()
        let create = app.buttons["backup.create"]
        XCTAssertTrue(create.waitForExistence(timeout: 5))
        if !create.isHittable { app.swipeUp() }
        XCTAssertEqual(create.label, "Create .bowerkeep backup")
        expect(app.staticTexts["backup.last"], contains: "No backup yet")
        let export = app.buttons["settings.exportCSV"]
        XCTAssertTrue(export.waitForExistence(timeout: 10))
        XCTAssertTrue(export.wait(for: \.isEnabled, toEqual: true, timeout: 10))
        capture(app, "Backup in Settings")
        tap(create)
        // The system hosts its activity controller in a remote view. Check both
        // that controller and the document offered by this specific action.
        let share = app.otherElements["ShareSheet.RemoteContainerView"]
        XCTAssertTrue(share.waitForExistence(timeout: 10))
        let save = share.cells.matching(
            NSPredicate(format: "label == 'Save to Files'")
        ).firstMatch
        XCTAssertTrue(save.waitForExistence(timeout: 15))
        XCTAssertTrue(save.isHittable)
        XCTAssertFalse(create.isEnabled)
        XCTAssertFalse(export.isEnabled)
        let filename = create.value as? String
        XCTAssertTrue(filename?.hasPrefix("Bowerkeep-") == true)
        XCTAssertTrue(filename?.hasSuffix(".bowerkeep") == true)
        capture(app, "Backup share sheet")
        tap(share.buttons["header.closeButton"])
        XCTAssertTrue(share.waitForNonExistence(timeout: 10))
        XCTAssertTrue(create.wait(for: \.isEnabled, toEqual: true, timeout: 10))
        XCTAssertTrue(create.isHittable)
        XCTAssertNotEqual(create.value as? String, filename)
        XCTAssertTrue(export.isEnabled)
        expect(app.staticTexts["backup.last"], contains: "No backup yet")
        XCTAssertFalse(app.staticTexts["backup.notice"].exists)
    }

    @MainActor
    func testInspectionShowsCountsAndOnlyExplicitConfirmationReplacesTheCollection() {
        let app = exampleCollection()
        let restore = app.buttons["backup.restore"]
        XCTAssertTrue(restore.waitForExistence(timeout: 5))
        if !restore.isHittable { app.swipeUp() }
        XCTAssertTrue(app.staticTexts[
            "Counts are shown for review first. The current database is kept as a rollback."
        ].waitForExistence(timeout: 5))
        XCTAssertGreaterThanOrEqual(restore.frame.height, 44)
        tap(restore)
        expect(app.staticTexts["restore.copies"], contains: "2 physical copies")
        expect(app.staticTexts["restore.decks"], contains: "1 deck")
        XCTAssertTrue(app.buttons["restore.confirm"].isHittable)
        XCTAssertGreaterThanOrEqual(app.buttons["restore.confirm"].frame.height, 44)
        XCTAssertTrue(app.buttons["restore.cancel"].isHittable)
        XCTAssertGreaterThanOrEqual(app.buttons["restore.cancel"].frame.height, 44)
        let version = app.staticTexts["restore.schema"]
        XCTAssertTrue(version.waitForExistence(timeout: 5))
        XCTAssertTrue(version.label.localizedCaseInsensitiveContains("schema"))
        XCTAssertNotNil(version.label.range(of: "[1-9][0-9]*", options: .regularExpression))
        capture(app, "Review backup")
        tap(app.buttons["restore.cancel"])
        tap(app.buttons["settings.done"])
        expect(app.staticTexts["collection.total"], contains: "3 physical copies")

        tap(app.buttons["collection.settings"])
        XCTAssertTrue(restore.waitForExistence(timeout: 5))
        if !restore.isHittable { app.swipeUp() }
        tap(restore)
        expect(app.staticTexts["restore.copies"], contains: "2 physical copies")
        tap(app.buttons["restore.confirm"])
        expect(app.staticTexts["backup.notice"], contains: "Collection restored")
        expect(app.buttons["settings.condition"], contains: "Played")
        expect(app.buttons["settings.threshold"], contains: "A$12.35")
        tap(app.buttons["settings.done"])
        expect(app.staticTexts["collection.total"], contains: "2 physical copies")
        let restored = app.buttons["collection.row.TST.42"].firstMatch
        expect(restored, contains: "Morning mist")
        expect(restored, contains: "2 copies")
        tap(app.buttons["tab.value"])
        expect(app.staticTexts["value.threshold"], contains: "A$12.35")
    }

    @MainActor
    func testInvalidImportLeavesTheCollectionAndItsPreferencesUsable() {
        let app = exampleCollection(extra: ["-BowerkeepDamagedBackup"])
        tap(app.buttons["backup.restore"])
        expect(app.staticTexts["backup.notice"], contains: "Couldn’t verify this backup")
        XCTAssertFalse(app.buttons["restore.confirm"].exists)
        expect(app.buttons["settings.condition"], contains: "Near Mint")
        tap(app.buttons["settings.done"])
        expect(app.staticTexts["collection.total"], contains: "3 physical copies")
    }

    @MainActor
    func testRestoringClearsTheOldScanAndUndoBeforeTheNextCapture() {
        let app = exampleCollection(scanFirst: true)
        tap(app.buttons["backup.restore"])
        expect(app.staticTexts["restore.copies"], contains: "2 physical copies")
        tap(app.buttons["restore.confirm"])
        expect(app.staticTexts["backup.notice"], contains: "Collection restored")
        tap(app.buttons["settings.done"])
        expect(app.staticTexts["collection.total"], contains: "2 physical copies")
        tap(app.buttons["tab.scan"])
        let tally = app.buttons["scan.configure"]
        let empty = expectation(
            for: NSPredicate(format: "value CONTAINS '0 cards filed' AND value CONTAINS 'Played'"),
            evaluatedWith: tally
        )
        wait(for: [empty], timeout: 15)
        XCTAssertFalse(app.buttons["scan.undo"].isEnabled)
        tap(app.buttons["camera.shutter"])
        let added = expectation(for: NSPredicate(format: "value CONTAINS '1 card filed'"), evaluatedWith: tally)
        wait(for: [added], timeout: 15)
        tap(app.buttons["tab.collection"])
        expect(app.staticTexts["collection.total"], contains: "3 physical copies")
    }

    @MainActor
    private func tap(_ element: XCUIElement, file: StaticString = #filePath, line: UInt = #line) {
        guard element.waitForExistence(timeout: 10) else {
            XCTFail("Missing backup control", file: file, line: line)
            return
        }
        element.tap()
    }

    @MainActor
    private func expect(
        _ element: XCUIElement, contains text: String, file: StaticString = #filePath, line: UInt = #line
    ) {
        let change = expectation(for: NSPredicate(format: "label CONTAINS[c] %@", text), evaluatedWith: element)
        wait(for: [change], timeout: 15)
        XCTAssertTrue(element.label.localizedCaseInsensitiveContains(text), file: file, line: line)
    }

    @MainActor
    private func capture(_ app: XCUIApplication, _ name: String) {
        #if targetEnvironment(simulator)
        let screenshot = XCTAttachment(data: app.screenshot().pngRepresentation, uniformTypeIdentifier: "public.png")
        screenshot.name = name
        screenshot.lifetime = .keepAlways
        add(screenshot)
        #endif
    }
}
