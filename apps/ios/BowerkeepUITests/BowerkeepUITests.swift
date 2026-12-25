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
