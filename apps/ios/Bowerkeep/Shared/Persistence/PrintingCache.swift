import CryptoKit
import Foundation
import GRDB

extension AppDatabase: CatalogCache {
    func cachedPrintings(for query: CatalogQuery) throws -> [CachedPrinting] {
        try store.read { db in
            let rows: [Row]
            switch query {
            case let .exact(setCode, collectorNumber):
                rows = try Row.fetchAll(db, sql: """
                    SELECT *, cachedAt AS retrieved FROM printings
                    WHERE setCode = ? COLLATE NOCASE AND collectorNumber = ? COLLATE NOCASE
                        AND language = 'en' ORDER BY id
                    """, arguments: [setCode, collectorNumber])
            case let .fuzzy(title):
                // A printing learned by set or ID is also available by its canonical name offline.
                // Only fold apostrophes for name searches. Keep the indexed lookup
                // for ordinary titles, and never change an edition or its stored name.
                let key = title.replacingOccurrences(of: "’", with: "'").replacingOccurrences(of: "‘", with: "'")
                let column = key.contains("'") ? "replace(replace(name, '’', char(39)), '‘', char(39))" : "name"
                let named = try Row.fetchAll(db, sql: """
                    SELECT *, cachedAt AS retrieved FROM printings
                    WHERE \(column) = ? COLLATE swiftCaseInsensitiveCompare AND language = 'en'
                    ORDER BY setCode, collectorNumber, id
                    """, arguments: [key])
                if !named.isEmpty {
                    rows = named
                    break
                }
                // A later refresh by ID must not extend the lifetime of an older fuzzy match.
                rows = try Row.fetchAll(db, sql: """
                    SELECT p.*, min(a.cachedAt, p.cachedAt) AS retrieved
                    FROM catalogAliases a JOIN printings p ON p.id = a.printingID
                    WHERE a.queryKey = ? AND p.language = 'en'
                    """, arguments: [Self.aliasKey(title)])
            case let .editions(seed):
                rows = try Row.fetchAll(db, sql: """
                    SELECT p.*, min(s.cachedAt, p.cachedAt) AS retrieved
                    FROM printingSearches s JOIN printings p ON p.id = s.printingID
                    WHERE s.queryKey = ? AND p.language = 'en'
                    ORDER BY p.setCode, p.collectorNumber, p.id
                    """, arguments: [Self.editionKey(seed)])
            case let .knownEditions(seed):
                rows = try Self.knownEditions(of: seed, in: db)
            case let .ids(ids):
                var matches: [Row] = []
                for index in stride(from: 0, to: ids.count, by: 500) {
                    let chunk = ids[index...].prefix(500)
                    let placeholders = Array(repeating: "?", count: chunk.count).joined(separator: ",")
                    matches += try Row.fetchAll(db, sql: """
                        SELECT *, cachedAt AS retrieved FROM printings
                        WHERE language = 'en' AND id IN (\(placeholders))
                        """, arguments: StatementArguments(chunk))
                }
                rows = matches
            }

            return try rows.map { row in
                let seconds: Double? = try row.decode(forColumn: "retrieved")
                return try CachedPrinting(
                    printing: InventoryRows.printing(row),
                    cachedAt: seconds.map { Date(timeIntervalSinceReferenceDate: $0) }
                )
            }
        }
    }

    func cachePrintings(
        _ printings: [CardPrinting], alias: String?, at date: Date, prices: [PriceRecord], generation: UUID
    ) throws {
        guard generation == collectionGeneration else { throw CancellationError() }
        try store.write { db in
            try Self.save(printings, prices: prices, at: date, in: db)
            if let alias, let first = printings.first {
                guard printings.count == 1 else { throw CatalogError.malformed }
                try db.execute(sql: """
                    INSERT INTO catalogAliases (queryKey, printingID, cachedAt) VALUES (?, ?, ?)
                    ON CONFLICT(queryKey) DO UPDATE SET
                        printingID = excluded.printingID, cachedAt = excluded.cachedAt
                    """, arguments: [Self.aliasKey(alias), first.id, date.timeIntervalSinceReferenceDate])
            }
        }
    }

    func cacheEditionSearch(
        _ printings: [CardPrinting], for seed: CardPrinting, at date: Date, prices: [PriceRecord], generation: UUID
    ) throws {
        guard generation == collectionGeneration else { throw CancellationError() }
        guard printings.contains(where: { $0.hasSameIdentity(as: seed) }) else { throw CatalogError.malformed }
        let key = Self.editionKey(seed)
        let ids = Set(printings.map(\.id))
        try store.write { db in
            // Check inside the transaction so a lookup during pagination cannot
            // be hidden by an incomplete response or renew an old search.
            for row in try Self.knownEditions(of: seed, in: db) {
                let id: UUID = try row.decode(forColumn: "id")
                guard ids.contains(id) else { throw CatalogError.malformed }
            }
            try Self.save(printings, prices: prices, at: date, in: db)
            try db.execute(sql: "DELETE FROM printingSearches WHERE queryKey = ?", arguments: [key])
            let insert = try db.makeStatement(sql: """
                INSERT INTO printingSearches (queryKey, printingID, cachedAt) VALUES (?, ?, ?)
                """)
            for card in printings {
                try insert.execute(arguments: [key, card.id, date.timeIntervalSinceReferenceDate])
            }
        }
    }

    private static func knownEditions(of seed: CardPrinting, in db: Database) throws -> [Row] {
        if let oracle = seed.oracleID {
            return try Row.fetchAll(db, sql: """
                SELECT *, cachedAt AS retrieved FROM printings
                WHERE oracleID = ? AND language = 'en'
                ORDER BY setCode, collectorNumber, id
                """, arguments: [oracle])
        }
        return try Row.fetchAll(db, sql: """
            SELECT *, cachedAt AS retrieved FROM printings
            WHERE name = ? COLLATE swiftCaseInsensitiveCompare AND language = 'en'
            ORDER BY setCode, collectorNumber, id
            """, arguments: [seed.name])
    }

    private static func save(
        _ printings: [CardPrinting], prices: [PriceRecord], at date: Date, in db: Database
    ) throws {
        for card in printings {
            try InventoryRows.insertPrinting(card, in: db, cachedAt: date)
        }
        try savePrices(prices, in: db)
    }

    private static func editionKey(_ seed: CardPrinting) -> Data {
        if let oracle = seed.oracleID { return aliasKey("oracle:" + oracle.uuidString) }
        return aliasKey("name:" + seed.name.lowercased().precomposedStringWithCanonicalMapping)
    }

    /// Preserve repeat lookups without recording the original OCR or search text.
    private static func aliasKey(_ title: String) -> Data {
        Data(SHA256.hash(data: Data(title.utf8)))
    }
}
