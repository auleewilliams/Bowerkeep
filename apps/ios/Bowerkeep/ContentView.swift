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
        case ready(ScanCameraModel, ScanSessionModel, CollectionModel, DeckModel, ValueModel, AppServices)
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
                        let decks = DeckModel(repository: services.repository, valuation: services.valuation)
                        let session = ScanSessionModel(
                            repository: services.repository, recognizer: PrintingResolver(catalog: services.catalog),
                            valuation: services.valuation, preferences: services.preferences
                        ) {
                            UINotificationFeedbackGenerator().notificationOccurred(.success)
                            AudioServicesPlaySystemSound(1104)
                        }
                        collection.scanSession = session
                        let settings = SettingsModel(preferences: services.preferences) { cents in
                            collection.threshold = cents
                            session.threshold = cents
                        }
                        // A damaged preference is repairable from Settings. Keep the
                        // inventory available and flag the fallback amount in Value.
                        try? await settings.loadThreshold()
                        guard !Task.isCancelled else { return }
                        let value = ValueModel(
                            repository: services.repository, valuation: services.valuation, settings: settings
                        ) { market in
                            await session.prices.reloadCached(after: market)
                            await collection.reloadValues()
                            if collection.inventoryObserver === decks { await decks.reloadValues() }
                        }
                        startup = .ready(makeCamera(session), session, collection, decks, value, services)
                    } catch {
                        if !Task.isCancelled { startup = .failed }
                    }
                }
        case let .ready(model, session, collection, decks, value, services):
            // Tabs share the same SQLite writer, catalogue and request queue.
            LibraryTabs {
                CameraFlow(model: model, session: session, catalog: services.catalog, artwork: services.artwork)
                    .preference(key: LibraryTabsHidden.self, value: session.showingSummary)
            } collection: {
                CollectionScreen(
                    model: collection, catalog: services.catalog,
                    artwork: services.artwork, settings: value.settings, csv: services.csv
                )
                // A still or rate request can outlive the camera tab. Subscribe only
                // while browsing so ordinary scans never reload the whole collection.
                .onAppear { session.inventoryObserver = collection }
                .onDisappear {
                    if session.inventoryObserver === collection { session.inventoryObserver = nil }
                }
            } decks: {
                DeckScreen(model: decks, scan: session)
                    .onAppear {
                        session.inventoryObserver = decks
                        collection.inventoryObserver = decks
                    }
                    .onDisappear {
                        if session.inventoryObserver === decks { session.inventoryObserver = nil }
                        if collection.inventoryObserver === decks { collection.inventoryObserver = nil }
                    }
            } value: {
                ValueScreen(model: value)
                    .onAppear {
                        session.inventoryObserver = value
                        collection.inventoryObserver = value
                    }
                    .onDisappear {
                        if session.inventoryObserver === value { session.inventoryObserver = nil }
                        if collection.inventoryObserver === value { collection.inventoryObserver = nil }
                    }
            }
            .task {
                #if !targetEnvironment(simulator)
                guard !DeviceAuthorization.isTestLaunch(ProcessInfo.processInfo.environment) else { return }
                await services.refreshOnLaunch(updating: collection)
                await collection.inventoryObserver?.reloadValues()
                await session.prices.reloadCached()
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
