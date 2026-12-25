import SwiftUI

@main
struct BowerkeepApp: App {
    @State private var services: AppServices?

    var body: some Scene {
        WindowGroup {
            ContentView()
                .task {
                    #if !targetEnvironment(simulator)
                    let environment = ProcessInfo.processInfo.environment
                    guard services == nil, environment["XCTestConfigurationFilePath"] == nil,
                          environment["XCTestBundlePath"] == nil, environment["BOWERKEEP_UI_TEST"] != "1",
                          let opened = try? await AppServices.open() else { return }
                    services = opened
                    await opened.refreshOnLaunch()
                    #endif
                }
        }
    }
}
