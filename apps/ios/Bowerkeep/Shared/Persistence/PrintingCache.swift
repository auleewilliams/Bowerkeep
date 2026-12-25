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
                let named = try Row.fetchAll(db, sql: """
                    SELECT *, cachedAt AS retrieved FROM printings
                    WHERE name = ? COLLATE swiftCaseInsensitiveCompare AND language = 'en'
                    ORDER BY setCode, collectorNumber, id
                    """, arguments: [title])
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
        _ printings: [CardPrinting], alias: String?, at date: Date, prices: [PriceRecord] = []
    ) throws {
        try store.write { db in
            for card in printings {
                try InventoryRows.insertPrinting(card, in: db, cachedAt: date)
            }
            try Self.savePrices(prices, in: db)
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

    /// Preserve repeat lookups without recording the original OCR or search text.
    private static func aliasKey(_ title: String) -> Data {
        Data(SHA256.hash(data: Data(title.utf8)))
    }
}
