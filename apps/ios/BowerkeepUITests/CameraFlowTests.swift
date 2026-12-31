import XCTest

final class CameraFlowTests: XCTestCase {
    override func setUpWithError() throws {
        try super.setUpWithError()
        executionTimeAllowance = 240
    }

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
        _ = capturedReading(in: app, title: "River Gate", footer: "TST · 42 · EN")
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
        let reading = capturedReading(in: app, title: "River Gate", footer: "TST · 42 · EN")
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
        let reading = capturedReading(in: app, title: "Mist Beyond the Long River", footer: "ABCDE · 12345a · EN")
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
    func testShutdownRequiresALiveBackgroundStateEvenWhenDeliveryIsDelayed() {
        @MainActor func observed(_ next: XCUIApplication.State, after delay: Duration) -> Bool {
            let start = ContinuousClock.now
            var now = start
            func state() -> XCUIApplication.State {
                now < start + delay ? .runningForeground : next
            }
            return reachedBackground(state: state, wait: { target, timeout in
                now = now + .seconds(timeout)
                return state() == target
            }, now: { now })
        }

        // XCTest delivered the background update 60.129 s after Home on CI.
        XCTAssertTrue(observed(.runningBackground, after: .milliseconds(60_129)))
        XCTAssertTrue(observed(.runningBackgroundSuspended, after: .milliseconds(60_129)))
        XCTAssertFalse(observed(.notRunning, after: .seconds(1)))
        XCTAssertFalse(observed(.unknown, after: .seconds(1)))
        XCTAssertFalse(observed(.runningForeground, after: .zero))
    }

    @MainActor
    private func close(_ app: XCUIApplication) {
        XCUIDevice.shared.press(.home)
        // Home returns before the app has finished leaving the foreground.
        // Let the camera stop before asking XCTest to terminate the test host.
        XCTAssertTrue(reachedBackground(state: { app.state }, wait: { app.wait(for: $0, timeout: $1) }))
        app.terminate()
        XCTAssertTrue(app.wait(for: .notRunning, timeout: 15))
    }

    @MainActor
    private func reachedBackground(
        state: () -> XCUIApplication.State,
        wait: (XCUIApplication.State, TimeInterval) -> Bool,
        now: () -> ContinuousClock.Instant = { .now }
    ) -> Bool {
        let suspended = wait(.runningBackgroundSuspended, 10)
        return suspended || state() == .runningBackground
    }

    @MainActor
    private func capturedReading(in app: XCUIApplication, title: String, footer: String) -> XCUIElement {
        // Match the captured title, footer and confidence in one accessibility
        // snapshot. Separate remote lookups can span different preview frames.
        let reading = app.descendants(matching: .any).matching(NSPredicate(
            format: "identifier == %@ AND label CONTAINS %@ AND label CONTAINS %@ AND label CONTAINS %@",
            "camera.readout", title, footer, "0.96"
        )).firstMatch
        XCTAssertTrue(reading.waitForExistence(timeout: 15))
        let label = reading.label
        XCTAssertTrue(label.contains(title), label)
        XCTAssertTrue(label.contains(footer), label)
        XCTAssertTrue(label.contains("0.96"), label)
        return reading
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
