import Foundation

/// The device composition root shares one SQLite writer and one Scryfall request queue.
struct AppServices: Sendable {
    let repository: any ScanRepository & DeckRepository
    let catalog: any PrintingCatalog
    let valuation: any ValuationService
    let artwork: any ArtworkProviding
    let preferences: any SettingsRepository
    let backup: any BackupService
    let csv: any CollectionCSVExporting

    init(
        database: AppDatabase,
        cards: any HTTPTransport = URLSessionTransport(),
        rates: any HTTPTransport = URLSessionTransport(),
        isExpensive: @escaping @Sendable () async -> Bool = NetworkCost.isExpensive,
        now: @escaping @Sendable () -> Date = { .now },
        catalog: (any PrintingCatalog)? = nil
    ) {
        let client = ScryfallClient(transport: cards)
        repository = database
        preferences = database
        backup = database
        csv = database
        self.catalog = catalog ?? ScryfallCatalog(client: client, cache: database, now: now)
        artwork = CatalogArtworkCache(directory: URL.cachesDirectory.appending(path: "PrintingArtwork"), client: client)
        valuation = ValuationEngine(
            store: database, client: client,
            rates: FrankfurterRates(store: database, transport: rates, now: now),
            isExpensive: isExpensive, now: now
        )
    }

    enum LaunchError: Error { case testHost }

    static func open() async throws -> Self {
        try openDevice(environment: ProcessInfo.processInfo.environment) {
            try FileManager.default.url(
                for: .applicationSupportDirectory, in: .userDomainMask, appropriateFor: nil, create: true
            )
        }
    }

    static func openDevice(environment: [String: String], applicationSupport: () throws -> URL) throws -> Self {
        guard !DeviceAuthorization.isTestLaunch(environment) else { throw LaunchError.testHost }
        let folder = try applicationSupport()
        return try Self(database: AppDatabase(url: folder.appending(path: "Bowerkeep.sqlite")))
    }

    /// Launch is best effort. Collection access never depends on a successful refresh.
    func refreshOnLaunch(updating collection: CollectionModel? = nil) async {
        _ = try? await valuation.refresh(.automatic)
        await collection?.reloadValues()
    }
}
