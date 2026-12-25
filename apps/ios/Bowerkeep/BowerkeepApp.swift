import SwiftUI

@main
struct BowerkeepApp: App {
    @State private var services: AppServices?
    @State private var failed = false

    var body: some Scene {
        WindowGroup {
            if let services {
                LibraryTabs {
                    ContentView()
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                        .background(Paper.night.ignoresSafeArea())
                } collection: {
                    CollectionScreen(
                        repository: services.repository, valuation: services.valuation,
                        catalog: services.catalog, artwork: services.artwork, preferences: services.preferences
                    )
                }
                .task {
                    #if !targetEnvironment(simulator)
                    guard !testing else { return }
                    await services.refreshOnLaunch()
                    #endif
                }
            } else if failed {
                ContentUnavailableView {
                    Label("Couldn’t open your collection", systemImage: "externaldrive.badge.exclamationmark")
                } description: {
                    Text("Check that your iPhone is unlocked and has enough storage. Your collection hasn’t been reset.")
                } actions: {
                    Button("Try again") { failed = false }
                        .frame(minHeight: 44)
                }
            } else {
                ProgressView("Opening collection…").task { await open() }
            }
        }
    }

    private var testing: Bool {
        #if targetEnvironment(simulator)
        true
        #else
        let environment = ProcessInfo.processInfo.environment
        return environment["XCTestConfigurationFilePath"] != nil || environment["XCTestBundlePath"] != nil
            || environment["BOWERKEEP_UI_TEST"] == "1"
        #endif
    }

    private func open() async {
        do {
            #if DEBUG
            if testing {
                services = try await ExampleCollection.open(arguments: ProcessInfo.processInfo.arguments)
                return
            }
            #endif
            let opened = try await AppServices.open()
            guard !Task.isCancelled else { return }
            services = opened
        } catch {
            if !Task.isCancelled { failed = true }
        }
    }
}
