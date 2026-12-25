import XCTest

final class CameraFlowTests: XCTestCase {
    @MainActor
    private func makeTestApp() -> XCUIApplication {
        let app = XCUIApplication()
        app.launchEnvironment["BOWERKEEP_UI_TEST"] = "1"
        app.launchArguments += ["-AppleLanguages", "(en)", "-AppleLocale", "en_AU"]
        return app
    }

    @MainActor
    func testDeniedCameraCanSearchWithoutAPhoto() {
        let app = makeTestApp()
        app.launchArguments += ["-BowerkeepCameraDenied", "-BowerkeepTestCatalogue"]
        app.launch()
        defer { close(app) }
        let denied = app.staticTexts["Camera access is off"]
        XCTAssertTrue(denied.waitForExistence(timeout: 10))
        XCTAssertFalse(app.buttons["camera.shutter"].exists && app.buttons["camera.shutter"].isEnabled)
        let manual = app.buttons["camera.manualSearch"]
        XCTAssertTrue(manual.isHittable)
        XCTAssertEqual(manual.label, "Search manually")
        attachSimulatorScreen(app, "Camera denied")
        manual.tap()
        let field = app.textFields["search.query"]
        XCTAssertTrue(field.waitForExistence(timeout: 5))
        field.tap()
        field.typeText("River Gate")
        app.buttons["search.submit"].tap()
        XCTAssertTrue(app.staticTexts["River Gate"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.staticTexts["TST · 42 · EN"].exists)
        attachSimulatorScreen(app, "Manual search")
        app.buttons["search.close"].tap()
        XCTAssertTrue(denied.waitForExistence(timeout: 5))
    }

    @MainActor
    func testSimulatedScannerHasANamedShutter() {
        let app = makeTestApp()
        app.launchArguments += ["-BowerkeepSimulatedScanner", "-BowerkeepTestCatalogue"]
        app.launch()
        defer { close(app) }
        let shutter = app.buttons["camera.shutter"]
        XCTAssertTrue(shutter.waitForExistence(timeout: 10))
        XCTAssertTrue(shutter.isHittable)
        XCTAssertEqual(shutter.label, "Capture card")
        XCTAssertTrue(app.buttons["camera.manualSearch"].isHittable)
        attachSimulatorScreen(app, "Scan guide")
        shutter.tap()
        waitForFooter("TST · 42 · EN", in: app)
        let reading = app.descendants(matching: .any).matching(identifier: "camera.readout").firstMatch
        let recognized = expectation(
            for: NSPredicate(format: "label CONTAINS %@ AND label CONTAINS %@", "River Gate", "0.96"),
            evaluatedWith: reading
        )
        wait(for: [recognized], timeout: 5)
        XCTAssertTrue(reading.label.contains("TST · 42 · EN"), reading.label)
        XCTAssertTrue(shutter.isEnabled)
        attachSimulatorScreen(app, "Simulated reading")
    }

    @MainActor
    func testGuideAndControlsRemainUsableAtTheLargestTextSize() {
        let app = makeTestApp()
        app.launchArguments += [
            "-BowerkeepSimulatedScanner", "-BowerkeepTestCatalogue",
            "-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryAccessibilityXXXL"
        ]
        app.launch()
        defer { close(app) }
        let shutter = app.buttons["camera.shutter"]
        XCTAssertTrue(shutter.waitForExistence(timeout: 10))
        XCTAssertTrue(shutter.isHittable)
        shutter.tap()
        waitForFooter("TST · 42 · EN", in: app)
        let reading = app.descendants(matching: .any).matching(identifier: "camera.readout").firstMatch
        let recognized = expectation(
            for: NSPredicate(format: "label CONTAINS %@ AND label CONTAINS %@", "River Gate", "0.96"),
            evaluatedWith: reading
        )
        wait(for: [recognized], timeout: 5)
        XCTAssertTrue(app.buttons["camera.manualSearch"].isHittable)
        XCTAssertTrue(shutter.isHittable)
        XCTAssertLessThanOrEqual(reading.frame.maxY, shutter.frame.minY)
        attachSimulatorScreen(app, "Large text scan")
        let guide = app.descendants(matching: .any).matching(identifier: "camera.guide").firstMatch
        XCTAssertTrue(guide.waitForExistence(timeout: 5))
        XCTAssertEqual(guide.label, "Card guide")
        XCTAssertGreaterThan(guide.frame.width, 0)
        XCTAssertLessThanOrEqual(guide.frame.maxY, reading.frame.minY)
        XCTAssertGreaterThanOrEqual(guide.frame.minY, app.buttons["camera.manualSearch"].frame.maxY)
        XCTAssertEqual(guide.frame.height, guide.frame.width * 7 / 5, accuracy: 2)
    }

    @MainActor
    func testLongOCRTextCannotMoveTheGuideOrItsVisionCrop() {
        let app = makeTestApp()
        app.launchArguments += [
            "-BowerkeepSimulatedScanner", "-BowerkeepTestCatalogue", "-BowerkeepLongReadout",
            "-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryAccessibilityXXXL"
        ]
        app.launch()
        defer { close(app) }
        let guide = app.descendants(matching: .any).matching(identifier: "camera.guide").firstMatch
        XCTAssertTrue(guide.waitForExistence(timeout: 10))
        let before = guide.frame
        XCTAssertGreaterThan(before.width, 0)
        app.buttons["camera.shutter"].tap()
        waitForFooter("ABCDE · 12345a · EN", in: app)
        let reading = app.descendants(matching: .any).matching(identifier: "camera.readout").firstMatch
        let recognized = expectation(
            for: NSPredicate(format: "label CONTAINS %@ AND label CONTAINS %@", "Mist Beyond", "12345a"),
            evaluatedWith: reading
        )
        wait(for: [recognized], timeout: 5)
        XCTAssertTrue(reading.label.contains("Mist Beyond the Long River"), reading.label)
        XCTAssertTrue(reading.label.contains("ABCDE · 12345a · EN"), reading.label)
        XCTAssertTrue(reading.label.contains("0.96"), reading.label)
        attachSimulatorScreen(app, "Long scan readout")
        XCTAssertEqual(guide.frame, before)
        XCTAssertLessThanOrEqual(guide.frame.maxY, reading.frame.minY)
        XCTAssertLessThanOrEqual(reading.frame.maxY, app.buttons["camera.shutter"].frame.minY)
        let feedback = app.descendants(matching: .any)
            .matching(NSPredicate(format: "label BEGINSWITH %@", "Added Mist Beyond the Long River")).firstMatch
        XCTAssertTrue(feedback.waitForExistence(timeout: 5))
        XCTAssertGreaterThan(feedback.frame.height, 0)
        XCTAssertGreaterThanOrEqual(feedback.frame.minY, guide.frame.maxY)
        XCTAssertLessThanOrEqual(feedback.frame.maxY, reading.frame.minY)
        XCTAssertEqual(guide.frame, before)
    }

    @MainActor
    private func close(_ app: XCUIApplication) {
        app.terminate()
        XCTAssertTrue(app.wait(for: .notRunning, timeout: 15))
    }

    @MainActor
    private func waitForFooter(_ text: String, in app: XCUIApplication) {
        // Wait for the captured footer to replace the live preview before
        // querying the same accessibility element for title and confidence.
        let footer = app.descendants(matching: .any).matching(
            NSPredicate(format: "identifier == %@ AND label CONTAINS %@", "camera.readout", text)
        ).firstMatch
        XCTAssertTrue(footer.waitForExistence(timeout: 15))
    }

    @MainActor
    private func attachSimulatorScreen(_ app: XCUIApplication, _ name: String) {
        #if targetEnvironment(simulator)
        let screenshot = XCTAttachment(data: app.screenshot().pngRepresentation, uniformTypeIdentifier: "public.png")
        screenshot.name = name
        screenshot.lifetime = .keepAlways
        add(screenshot)
        #endif
    }
}
