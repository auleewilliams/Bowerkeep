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

    static func open(arguments: [String]) async throws -> AppServices {
        let memory = try DatabaseQueue()
        let store = try AppDatabase(store: memory)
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
        if arguments.contains("-BowerkeepUnreadableExample") {
            try await memory.write { db in
                try db.execute(sql: "ALTER TABLE copies RENAME TO unavailableCopies")
            }
        }
        if arguments.contains("-BowerkeepRejectMove") {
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
#endif
