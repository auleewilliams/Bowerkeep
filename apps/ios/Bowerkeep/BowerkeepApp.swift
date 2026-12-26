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
                    makeCamera: { ScanCameraModel.simulator(arguments: arguments, session: $0) }
                )
                .modifier(InspectBuylist(
                    enabled: DeviceAuthorization.isTestLaunch(ProcessInfo.processInfo.environment)
                        && arguments.contains("-BowerkeepInspectHandoff")
                ))
            } else {
                device
            }
            #else
            device
            #endif
        }
    }

    private var device: ContentView {
        ContentView(openServices: AppServices.open)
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

#if DEBUG
/// Capture the actual system handoff in the test host without opening a live website.
private struct InspectBuylist: ViewModifier {
    let enabled: Bool
    @State private var received: String?

    func body(content: Content) -> some View {
        if enabled {
            content
                .environment(\.openURL, OpenURLAction { url in
                    received = url.absoluteString
                    return .handled
                })
                .overlay(alignment: .top) {
                    if let received {
                        Text(verbatim: received)
                            .accessibilityIdentifier("value.openedURL")
                    }
                }
        } else {
            content
        }
    }
}
#endif
