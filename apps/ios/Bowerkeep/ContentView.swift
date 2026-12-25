import SwiftUI

struct ContentView: View {
    let openServices: @Sendable () async throws -> AppServices
    let makeCamera: @MainActor () -> ScanCameraModel
    @State private var startup = Startup.opening

    private enum Startup {
        case opening
        case ready(ScanCameraModel, CollectionModel, AppServices)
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
                        let collection = CollectionModel(repository: services.repository, valuation: services.valuation)
                        startup = .ready(makeCamera(), collection, services)
                    } catch {
                        if !Task.isCancelled { startup = .failed }
                    }
                }
        case let .ready(model, collection, services):
            // Tabs share the same SQLite writer, catalogue and request queue.
            LibraryTabs {
                CameraFlow(model: model, catalog: services.catalog)
            } collection: {
                CollectionScreen(
                    model: collection, catalog: services.catalog,
                    artwork: services.artwork, preferences: services.preferences
                )
            }
            .task {
                #if !targetEnvironment(simulator)
                guard !DeviceAuthorization.isTestLaunch(ProcessInfo.processInfo.environment) else { return }
                await services.refreshOnLaunch(updating: collection)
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
