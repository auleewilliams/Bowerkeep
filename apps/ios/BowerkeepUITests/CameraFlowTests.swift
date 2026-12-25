import XCTest

final class CameraFlowTests: XCTestCase {
    @MainActor
    func testDeniedCameraCanSearchWithoutAPhoto() {
        let app = XCUIApplication()
        app.launchArguments += ["-BowerkeepCameraDenied", "-BowerkeepTestCatalogue"]
        app.launch()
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
        let app = XCUIApplication()
        app.launchArguments += ["-BowerkeepSimulatedScanner", "-BowerkeepTestCatalogue"]
        app.launch()
        let shutter = app.buttons["camera.shutter"]
        XCTAssertTrue(shutter.waitForExistence(timeout: 10))
        XCTAssertTrue(shutter.isHittable)
        XCTAssertEqual(shutter.label, "Capture card")
        XCTAssertTrue(app.buttons["camera.manualSearch"].isHittable)
        attachSimulatorScreen(app, "Scan guide")
        shutter.tap()
        let reading = app.descendants(matching: .any).matching(identifier: "camera.readout").firstMatch
        let recognized = expectation(
            for: NSPredicate(format: "label CONTAINS %@ AND label CONTAINS %@", "River Gate", "0.96"),
            evaluatedWith: reading
        )
        wait(for: [recognized], timeout: 5)
        XCTAssertTrue(shutter.isEnabled)
        attachSimulatorScreen(app, "Simulated reading")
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
