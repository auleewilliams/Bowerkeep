import SwiftUI

struct ContentView: View {
    let openServices: @Sendable () async throws -> AppServices
    @State private var startup = Startup.opening

    private enum Startup {
        case opening
        case ready(ScanCameraModel, AppServices)
        case failed
    }

    var body: some View {
        switch startup {
        case .opening:
            ProgressView("Opening collection…")
                .task {
                    do {
                        let services = try await openServices()
                        guard !Task.isCancelled else { return }
                        let model = ScanCameraModel(permission: DeviceAuthorization(), camera: DeviceCamera())
                        startup = .ready(model, services)
                    } catch {
                        if !Task.isCancelled { startup = .failed }
                    }
                }
        case let .ready(model, services):
            // The scanner and optional price refresh share the same writer and request queue.
            CameraFlow(model: model, catalog: services.catalog)
                .task {
                    #if !targetEnvironment(simulator)
                    guard !DeviceAuthorization.isTestLaunch(ProcessInfo.processInfo.environment) else { return }
                    await services.refreshOnLaunch()
                    #endif
                }
        case .failed:
            ContentUnavailableView {
                Label("Couldn’t open your collection", systemImage: "externaldrive.badge.exclamationmark")
            } description: {
                Text("Check that your iPhone is unlocked and has enough storage. Your collection hasn’t been reset.")
            } actions: {
                Button("Try again") { startup = .opening }
                    .frame(minHeight: 44)
            }
        }
    }
}
