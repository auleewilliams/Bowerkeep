import SwiftUI

@main
struct BowerkeepApp: App {
    var body: some Scene {
        WindowGroup {
            #if DEBUG
            if useSimulatedScanner {
                ContentView(
                    openServices: { try await ExampleCollection.open(arguments: ProcessInfo.processInfo.arguments) },
                    makeCamera: { ScanCameraModel.simulator(arguments: ProcessInfo.processInfo.arguments, session: $0) }
                )
            } else {
                ContentView(openServices: AppServices.open)
            }
            #else
            ContentView(openServices: AppServices.open)
            #endif
        }
    }

    #if DEBUG
    private var useSimulatedScanner: Bool {
        #if targetEnvironment(simulator)
        true
        #else
        DeviceAuthorization.isTestLaunch(ProcessInfo.processInfo.environment)
        #endif
    }
    #endif
}
