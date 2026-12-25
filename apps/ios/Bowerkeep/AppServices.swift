import Foundation

/// The device composition root shares one SQLite writer and one Scryfall request queue.
struct AppServices: Sendable {
    let repository: any ScanRepository & CollectionRepository
    let catalog: any PrintingCatalog
    let valuation: any ValuationService
    let artwork: any ArtworkProviding
    let backup: any BackupService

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
        backup = database
        self.catalog = catalog ?? ScryfallCatalog(client: client, cache: database, now: now)
        artwork = CatalogArtworkCache(directory: URL.cachesDirectory.appending(path: "PrintingArtwork"), client: client)
        valuation = ValuationEngine(
            store: database, client: client,
            rates: FrankfurterRates(store: database, transport: rates, now: now),
            isExpensive: isExpensive, now: now
        )
    }

    static func open() async throws -> Self {
        let folder = try FileManager.default.url(
            for: .applicationSupportDirectory, in: .userDomainMask, appropriateFor: nil, create: true
        )
        return try Self(database: AppDatabase(url: folder.appending(path: "Bowerkeep.sqlite")))
    }

    /// Launch is best effort. Collection access never depends on a successful refresh.
    func refreshOnLaunch() async {
        _ = try? await valuation.refresh(.automatic)
    }
}
