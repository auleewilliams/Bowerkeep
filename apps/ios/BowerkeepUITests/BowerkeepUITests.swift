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

/// Collection and Decks use a different in-memory store for each launch.
enum InventoryTestApp {
    @MainActor
    static func launch(_ app: XCUIApplication, in test: XCTestCase) {
        // XCTest can interrupt launch after the simulator starts the process
        // but before it reports a PID. Register cleanup before that boundary.
        test.addTeardownBlock { @MainActor in
            close(app)
        }
        if app.state != .notRunning { close(app) }
        XCTAssertTrue(app.wait(for: .notRunning, timeout: 15))
        app.launch()
        XCTAssertTrue(app.wait(for: .runningForeground, timeout: 15))
    }

    @MainActor
    static func close(_ app: XCUIApplication) {
        let wasForeground = app.state == .runningForeground
        if wasForeground {
            XCUIDevice.shared.press(.home)
            // On a busy simulator XCTest can still report foreground after
            // SpringBoard appears. Observe both background states as it settles.
            let deadline = ContinuousClock.now + .seconds(45)
            while app.state == .runningForeground && ContinuousClock.now < deadline {
                _ = app.wait(for: .runningBackground, timeout: 1)
            }
        }
        // Reap this process before reporting a failure. Otherwise a failed
        // assertion aborts teardown and the next test inherits a live app.
        let background = app.state
        if background != .notRunning { app.terminate() }
        let terminated = app.wait(for: .notRunning, timeout: 15)
        if wasForeground {
            XCTAssertTrue(
                background == .runningBackground || background == .runningBackgroundSuspended,
                "Unexpected state after Home: \(background.rawValue)"
            )
        }
        XCTAssertTrue(terminated)
    }
}
