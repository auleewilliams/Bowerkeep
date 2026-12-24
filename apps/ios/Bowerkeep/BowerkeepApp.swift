import SwiftUI

@main
struct BowerkeepApp: App {
    var body: some Scene {
        WindowGroup {
            #if DEBUG && targetEnvironment(simulator)
            CameraFlow.simulator(arguments: ProcessInfo.processInfo.arguments)
            #else
            ContentView()
            #endif
        }
    }
}
