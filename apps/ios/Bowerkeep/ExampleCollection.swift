#if DEBUG
import Foundation
import GRDB

/// Invented cards only. Use the same storage and grouping paths as normal browsing.
enum ExampleCollection {
    private struct Offline: HTTPTransport {
        func send(_ request: URLRequest) async throws -> HTTPResponse {
            throw URLError(.notConnectedToInternet)
        }
    }

    private static let backupFolder = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)

    static var selectedBackup: URL? {
        guard ProcessInfo.processInfo.environment["BOWERKEEP_UI_TEST"] == "1",
              ProcessInfo.processInfo.arguments.contains("-BowerkeepBackupFixture") else { return nil }
        return backupFolder.appending(path: "Sample.bowerkeep")
    }

    /// Exercise the real SQLite file replacement with a disposable collection.
    private static func backupExample(document: URL, damaged: Bool) async throws -> AppServices {
        let manager = FileManager.default
        try manager.createDirectory(at: backupFolder, withIntermediateDirectories: true)
        let store = try AppDatabase(url: backupFolder.appending(path: "Sample.sqlite"), exportDirectory: backupFolder)
        let catalog = SimulatedCatalog()
        let deck = try await store.createDeck(named: "Morning mist")
        _ = try await store.add(catalog.printing, finish: .nonfoil, condition: .played, to: .deck(deck.id), quantity: 2)
        try await store.setDefaultCondition(.played)
        try await store.setValueThreshold(1_235)
        let verified = try await store.createBackup()
        try manager.copyItem(at: verified, to: document)
        _ = try await store.finishSharing(verified, completed: false)
        if damaged { try Data("Invalid example".utf8).write(to: document) }
        _ = try await store.add(catalog.printing, finish: .nonfoil, condition: .nearMint, to: .collection, quantity: 1)
        try await store.setDefaultCondition(.nearMint)
        try await store.setValueThreshold(ValueThreshold.defaultCents)
        return AppServices(
            database: store, cards: Offline(), rates: Offline(), isExpensive: { true }, catalog: catalog
        )
    }

    static func open(arguments: [String]) async throws -> AppServices {
        if let selectedBackup {
            return try await backupExample(
                document: selectedBackup, damaged: arguments.contains("-BowerkeepDamagedBackup")
            )
        }
        let memory: DatabaseQueue?
        let store: AppDatabase
        if arguments.contains("-BowerkeepUnreadableExample") || arguments.contains("-BowerkeepRejectMove") {
            let queue = try DatabaseQueue()
            memory = queue
            store = try AppDatabase(store: queue)
        } else {
            // A normal simulated session must support the same file replacement
            // as the device. Give each launch its own disposable database.
            memory = nil
            let file = FileManager.default.temporaryDirectory
                .appending(path: "Bowerkeep-Example-\(UUID().uuidString).sqlite")
            store = try AppDatabase(url: file)
        }
        let catalog = SimulatedCatalog(includeCompeting: arguments.contains("-BowerkeepCompetingScans"))
        let now = Date.now
        let quotes = CardFinish.allCases.map { finish in
            PriceRecord(
                printingID: catalog.glade.id, finish: finish,
                usdMinorUnits: finish == .etched ? nil : (finish == .foil ? 1_600 : 300),
                retrievedAt: now, source: "Sample market"
            )
        }
        try await store.cachePrintings(catalog.cards, alias: nil, at: now, prices: quotes)
        let river = catalog.printing
        if !arguments.contains("-BowerkeepExampleCollection") {
            try await store.cacheRate(ExchangeRate(
                audPerUSD: 1.5, effectiveAt: now, retrievedAt: now, source: "Sample"
            ))
        }
        if arguments.contains("-BowerkeepCompetingDecks") {
            for name in ["Collection", "Morning mist", "Morning mist"] {
                _ = try await store.createDeck(named: name)
            }
        }
        try await populate(store, river: river, arguments: arguments)
        if arguments.contains("-BowerkeepSimilarPrintings") {
            let oracle = UUID()
            let sameFinish = arguments.contains("-BowerkeepMatchingFinishes")
            let sameEdition = arguments.contains("-BowerkeepIdenticalEditions")
            let variants = [1999, sameEdition ? 1999 : 2026].map { year in
                CardPrinting(
                    id: UUID(), oracleID: oracle, name: "Quiet Arch", setCode: "WLD", setName: "Wild lands",
                    collectorNumber: "74", language: "en", typeLine: "Land",
                    finishes: sameFinish || year == 1999 ? [.nonfoil] : [.foil], imageURL: nil,
                    releaseYear: year, frame: year == 1999 ? "1997" : "2015"
                )
            }
            try await store.cachePrintings(variants, alias: nil, at: .now)
            if sameFinish {
                for variant in variants {
                    _ = try await store.add(variant, finish: .nonfoil, condition: .nearMint, to: .collection, quantity: 1)
                }
            }
        }
        // Only this disposable in-memory writer can be used for the failure fixtures.
        if let memory, arguments.contains("-BowerkeepUnreadableExample") {
            try await memory.write { db in
                try db.execute(sql: "ALTER TABLE copies RENAME TO unavailableCopies")
            }
        }
        if let memory, arguments.contains("-BowerkeepRejectMove") {
            _ = try await store.add(river, finish: .nonfoil, condition: .nearMint, to: .collection, quantity: 48)
            try await memory.write { db in
                try db.execute(sql: """
                    CREATE TRIGGER rejectMove BEFORE UPDATE OF deckID ON copies
                    BEGIN SELECT RAISE(ABORT, 'simulated interruption'); END
                    """)
            }
        }
        // Exercise the real offline cache for the two editions sharing a printed number.
        return AppServices(
            database: store, cards: Offline(), rates: Offline(), isExpensive: { true },
            catalog: arguments.contains("-BowerkeepSimilarPrintings") ? nil : catalog
        )
    }

    static func populate(_ store: AppDatabase, river: CardPrinting, arguments: [String]) async throws {
        let populate = arguments.contains("-BowerkeepExampleCollection")
        guard populate || arguments.contains("-BowerkeepExampleDeck") else { return }
        let deck = try await store.createDeck(named: "Morning mist")
        guard populate else { return }
        let location = InventoryLocation.deck(deck.id)
        let now = Date.now
        let day = arguments.contains("-BowerkeepFixedRateDay") ? Date(timeIntervalSince1970: 1_704_153_600) : now
        try await store.cacheRate(ExchangeRate(
            audPerUSD: 1.5, effectiveAt: day, retrievedAt: now, source: "Sample rate"
        ))
        func example(
            _ name: String, _ code: String, _ number: String, _ type: String, _ finish: CardFinish = .nonfoil
        ) -> CardPrinting {
            CardPrinting(
                id: UUID(), oracleID: UUID(), name: name, setCode: code,
                setName: code == "MST" ? "Mists of Winter" : "Test Edition",
                collectorNumber: number, language: "en", typeLine: type,
                finishes: [finish], imageURL: nil, releaseYear: 2026, frame: "2015"
            )
        }
        let samples: [(CardPrinting, CardFinish, CardCondition, InventoryLocation, Int, Int64?)] = [
            (example("Beacon of Reed", "MST", "17", "Artifact"), .nonfoil, .nearMint, .collection, 1, 2_430),
            (example("Cloudfall", "MST", "38", "Instant", .foil), .foil, .played, location, 1, 1_880),
            (example("Hushed Vale", "TST", "54", "Land"), .nonfoil, .nearMint, .collection, 4, 72),
            (river, .nonfoil, .nearMint, .collection, 2, 540),
            (example("Rook of Snow", "MST", "69", "Creature — Bird", .etched), .etched, .nearMint, location, 1, 1_900),
            (example("Silver Drift", "MST", "82", "Enchantment"), .nonfoil, .damaged, .collection, 1, nil),
            (example("Still Clearing", "TST", "118", "Land", .foil), .foil, .nearMint, .collection, 2, 320),
            (example("Wind on the Water", "MST", "134", "Sorcery"), .nonfoil, .played, .collection, 3, 14)
        ]
        for (card, finish, condition, destination, count, price) in samples {
            let quote = PriceRecord(
                printingID: card.id, finish: finish, usdMinorUnits: price, retrievedAt: now, source: "Sample market"
            )
            try await store.cachePrintings([card], alias: nil, at: now, prices: [quote])
            _ = try await store.add(card, finish: finish, condition: condition, to: destination, quantity: count)
        }
    }
}

// Only synthetic fixtures populate the cache without a network round trip.
// Live callers must supply the generation captured before awaiting the response.
extension AppDatabase {
    func cachePrintings(
        _ printings: [CardPrinting], alias: String?, at date: Date, prices: [PriceRecord] = []
    ) throws {
        try cachePrintings(printings, alias: alias, at: date, prices: prices, generation: collectionGeneration)
    }

    func cacheEditionSearch(
        _ printings: [CardPrinting], for seed: CardPrinting, at date: Date, prices: [PriceRecord]
    ) throws {
        try cacheEditionSearch(printings, for: seed, at: date, prices: prices, generation: collectionGeneration)
    }

    func cacheRate(_ rate: ExchangeRate) throws {
        try cacheRate(rate, generation: collectionGeneration)
    }
}
#endif
