import XCTest

final class BowerkeepUITests: XCTestCase {
    @MainActor
    func testAppLaunches() {
        let app = XCUIApplication()
        app.launchEnvironment["BOWERKEEP_UI_TEST"] = "1"
        app.launch()

        XCTAssertTrue(app.wait(for: .runningForeground, timeout: 5))

        #if targetEnvironment(simulator)
        let launch = XCTAttachment(data: app.screenshot().pngRepresentation, uniformTypeIdentifier: "public.png")
        launch.name = "Launch"
        launch.lifetime = .keepAlways
        add(launch)
        #endif
    }
}

/// Each simulator test launch uses a new disposable collection.
enum InventoryTestApp {
    // Camera flows have seen XCTest deliver the first update over a minute after Home.
    static let cameraBackgroundTimeout: Duration = .seconds(75)

    @MainActor
    static func launch(_ app: XCUIApplication, in test: XCTestCase, requireForegroundAtTeardown: Bool = false) {
        // XCTest can interrupt launch after the simulator starts the process
        // but before it reports a PID. Register cleanup before that boundary.
        test.addTeardownBlock { @MainActor in
            close(app, requireForeground: requireForegroundAtTeardown)
        }
        if app.state != .notRunning { close(app) }
        XCTAssertTrue(app.wait(for: .notRunning, timeout: 15))
        app.launch()
        XCTAssertTrue(app.wait(for: .runningForeground, timeout: 15))
    }

    @MainActor
    static func close(_ app: XCUIApplication, requireForeground: Bool = false) {
        let initial = app.state
        var backgrounded = false
        if initial == .runningForeground {
            XCUIDevice.shared.press(.home)
            backgrounded = reachedBackground(
                timeout: requireForeground ? cameraBackgroundTimeout : .seconds(45),
                state: { app.state },
                waitForUpdate: { _ = app.wait(for: .runningBackground, timeout: 1) }
            )
        }
        // Reap this process before reporting a failure. Otherwise a failed
        // assertion aborts teardown and the next test inherits a live app.
        let background = app.state
        if background != .notRunning { app.terminate() }
        let terminated = app.wait(for: .notRunning, timeout: 15)
        if requireForeground {
            XCTAssertEqual(initial, .runningForeground, "Camera test left the foreground before Home")
        }
        if initial == .runningForeground {
            XCTAssertTrue(
                backgrounded && (background == .runningBackground || background == .runningBackgroundSuspended),
                "Unexpected state after Home: \(background.rawValue)"
            )
        }
        XCTAssertTrue(terminated)
    }

    @MainActor
    static func reachedBackground(
        timeout: Duration,
        state: () -> XCUIApplication.State,
        waitForUpdate: () -> Void,
        now: () -> ContinuousClock.Instant = { .now }
    ) -> Bool {
        // Stop on any transition, including a premature exit, and require a
        // live background state before the test asks to terminate the app.
        let deadline = now() + timeout
        var current = state()
        while current == .runningForeground && now() < deadline {
            waitForUpdate()
            current = state()
        }
        return current == .runningBackground || current == .runningBackgroundSuspended
    }
}
