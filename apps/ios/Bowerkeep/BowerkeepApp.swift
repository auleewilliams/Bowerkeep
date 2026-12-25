import SwiftUI

@main
struct BowerkeepApp: App {
    var body: some Scene {
        WindowGroup {
            #if DEBUG
            if useSimulatedScanner {
                let arguments = ProcessInfo.processInfo.arguments
                ContentView(
                    openServices: { try await ExampleCollection.open(arguments: arguments) },
                    makeCamera: { ScanCameraModel.simulator(arguments: arguments) }
                )
            } else {
                device
            }
            #else
            device
            #endif
        }
    }

    private var device: ContentView {
        ContentView(
            openServices: AppServices.open,
            makeCamera: { ScanCameraModel(permission: DeviceAuthorization(), camera: DeviceCamera()) }
        )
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
