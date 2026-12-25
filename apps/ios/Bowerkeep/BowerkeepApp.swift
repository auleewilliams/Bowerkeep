import SwiftUI

@main
struct BowerkeepApp: App {
    var body: some Scene {
        WindowGroup {
            #if DEBUG && targetEnvironment(simulator)
            CameraFlow.simulator(arguments: ProcessInfo.processInfo.arguments)
            #else
            ContentView(openCatalog: Self.openCatalog)
            #endif
        }
    }

    /// The device uses one catalogue for both name and exact-printing searches.
    /// Never silently replace an unreadable collection with an empty database.
    private nonisolated static func openCatalog() async throws -> any CardCatalog {
        let folder = try FileManager.default.url(
            for: .applicationSupportDirectory, in: .userDomainMask, appropriateFor: nil, create: true
        )
        let database = try AppDatabase(url: folder.appending(path: "Bowerkeep.sqlite"))
        return ScryfallCatalog(client: ScryfallClient(), cache: database)
    }
}
