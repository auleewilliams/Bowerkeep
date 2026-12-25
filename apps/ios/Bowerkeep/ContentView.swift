import AudioToolbox
import SwiftUI

struct ContentView: View {
    let openServices: @Sendable () async throws -> AppServices
    var makeCamera: @MainActor (ScanSessionModel) -> ScanCameraModel = { session in
        ScanCameraModel(permission: DeviceAuthorization(), camera: DeviceCamera()) {
            [weak session] id, evidence, trigger in
            Task { await session?.accept(evidence, captureID: id, trigger: trigger) }
        }
    }
    @State private var startup = Startup.opening

    private enum Startup {
        case opening
        case ready(ScanCameraModel, ScanSessionModel, AppServices)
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
                        let session = ScanSessionModel(
                            repository: services.repository, recognizer: PrintingResolver(catalog: services.catalog),
                            valuation: services.valuation
                        ) {
                            UINotificationFeedbackGenerator().notificationOccurred(.success)
                            AudioServicesPlaySystemSound(1104)
                        }
                        startup = .ready(makeCamera(session), session, services)
                    } catch {
                        if !Task.isCancelled { startup = .failed }
                    }
                }
        case let .ready(model, session, services):
            // The scanner and optional price refresh share the same writer and request queue.
            CameraFlow(model: model, session: session, catalog: services.catalog, artwork: services.artwork)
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
