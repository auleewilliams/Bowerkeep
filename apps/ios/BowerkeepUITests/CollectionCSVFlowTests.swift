import XCTest

final class CollectionCSVFlowTests: XCTestCase {
    @MainActor
    func testSettingsDescribeInspectionOnlyAndPresentTheCSVInTheSystemShareSheet() {
        continueAfterFailure = false
        executionTimeAllowance = 240
        let app = XCUIApplication()
        app.launchEnvironment["BOWERKEEP_UI_TEST"] = "1"
        app.launchArguments += [
            "-BowerkeepSimulatedScanner", "-BowerkeepTestCatalogue", "-BowerkeepExampleCollection",
            "-AppleLanguages", "(en)", "-AppleLocale", "en_AU"
        ]
        InventoryTestApp.launch(app, in: self)
        let collection = app.buttons["tab.collection"]
        XCTAssertTrue(collection.waitForExistence(timeout: 10))
        collection.tap()
        let settings = app.buttons["collection.settings"]
        XCTAssertTrue(settings.waitForExistence(timeout: 5))
        settings.tap()

        let create = app.buttons["backup.create"]
        let restore = app.buttons["backup.restore"]
        XCTAssertTrue(create.waitForExistence(timeout: 10))
        XCTAssertTrue(restore.waitForExistence(timeout: 10))
        XCTAssertTrue(create.wait(for: \.isEnabled, toEqual: true, timeout: 10))
        XCTAssertTrue(restore.isEnabled)
        let export = app.buttons["settings.exportCSV"]
        XCTAssertTrue(export.waitForExistence(timeout: 5))
        if !export.isHittable { app.swipeUp() }
        XCTAssertTrue(export.isHittable)
        XCTAssertGreaterThanOrEqual(export.frame.height, 44)
        XCTAssertEqual(export.label, "Export CSV")
        let explanation = app.staticTexts["For inspection and sharing. Not a restore format."]
        XCTAssertTrue(explanation.waitForExistence(timeout: 5))
        #if targetEnvironment(simulator)
        let screenshot = XCTAttachment(data: app.screenshot().pngRepresentation, uniformTypeIdentifier: "public.png")
        screenshot.name = "CSV export in Settings"
        screenshot.lifetime = .keepAlways
        add(screenshot)
        #endif
        export.tap()
        // iOS hosts the activity controller in a remote view. Verify the real
        // system container and its own actionable Files destination.
        let share = app.otherElements["ShareSheet.RemoteContainerView"]
        XCTAssertTrue(share.waitForExistence(timeout: 10))
        // Verify a real system activity, without choosing a recipient or sending data.
        let save = share.cells.matching(
            NSPredicate(format: "label == 'Save to Files'")
        ).firstMatch
        XCTAssertTrue(save.waitForExistence(timeout: 15))
        XCTAssertTrue(save.isHittable)
        XCTAssertFalse(export.isEnabled)
        XCTAssertFalse(create.isEnabled)
        XCTAssertFalse(restore.isEnabled)
        XCTAssertEqual(export.value as? String, "Bowerkeep Collection.csv")
        #if targetEnvironment(simulator)
        let sheet = XCTAttachment(data: app.screenshot().pngRepresentation, uniformTypeIdentifier: "public.png")
        sheet.name = "CSV share sheet"
        sheet.lifetime = .keepAlways
        add(sheet)
        #endif
        let close = share.buttons["header.closeButton"]
        XCTAssertTrue(close.waitForExistence(timeout: 5))
        close.tap()
        XCTAssertTrue(share.waitForNonExistence(timeout: 10))
        XCTAssertTrue(export.wait(for: \.isEnabled, toEqual: true, timeout: 10))
        XCTAssertTrue(export.isHittable)
        XCTAssertNotEqual(export.value as? String, "Bowerkeep Collection.csv")
        XCTAssertFalse(app.staticTexts["settings.csvError"].exists)
        XCTAssertTrue(create.isEnabled)
        XCTAssertTrue(restore.isEnabled)
    }
}
