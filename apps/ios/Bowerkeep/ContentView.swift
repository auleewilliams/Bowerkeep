import SwiftUI

struct ContentView: View {
    let openCatalog: @Sendable () async throws -> any CardCatalog
    @State private var startup = Startup.opening

    private enum Startup {
        case opening
        case ready(ScanCameraModel, any CardCatalog)
        case failed
    }

    var body: some View {
        switch startup {
        case .opening:
            ProgressView("Opening collection…")
                .task {
                    do {
                        let catalog = try await openCatalog()
                        guard !Task.isCancelled else { return }
                        let model = ScanCameraModel(permission: DeviceAuthorization(), camera: DeviceCamera())
                        startup = .ready(model, catalog)
                    } catch {
                        if !Task.isCancelled { startup = .failed }
                    }
                }
        case let .ready(model, catalog):
            CameraFlow(model: model, catalog: catalog)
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
