import Foundation
import GRDB

extension AppDatabase: MarketStore {
    func ownedPriceKeys() throws -> Set<PriceKey> {
        try store.read { db in
            let rows = try Row.fetchAll(db, sql: """
                SELECT DISTINCT printingID, finish FROM copies WHERE deletedAt IS NULL
                """)
            return try Set(rows.map(Self.priceKey))
        }
    }

    /// Read both inputs in one snapshot. A scanner can ask for a handful of printings
    /// without loading the price history of the entire collection.
    func marketSnapshot(for ids: Set<UUID>?, at date: Date) throws -> MarketSnapshot {
        try store.read { db in
            var prices: [PriceKey: PriceRecord] = [:]
            func collect(_ sql: String, arguments: StatementArguments = []) throws {
                let rows = try Row.fetchCursor(db, sql: sql, arguments: arguments)
                while let row = try rows.next() {
                    let key = try Self.priceKey(row)
                    prices[key] = try PriceRecord(
                        printingID: key.printingID, finish: key.finish,
                        usdMinorUnits: row.decode(forColumn: "minorUnits"),
                        retrievedAt: Date(timeIntervalSinceReferenceDate: row.decode(forColumn: "retrievedAt")),
                        source: row.decode(forColumn: "source")
                    )
                }
            }
            if let ids {
                let keys = Array(ids)
                for index in stride(from: 0, to: keys.count, by: 500) {
                    let page = keys[index...].prefix(500)
                    let placeholders = Array(repeating: "?", count: page.count).joined(separator: ",")
                    try collect("SELECT * FROM prices WHERE printingID IN (\(placeholders))",
                                arguments: StatementArguments(page))
                }
            } else {
                try collect("SELECT * FROM prices")
            }
            return try MarketSnapshot(prices: prices, rate: Self.readRate(db), asOf: date)
        }
    }

    private static func priceKey(_ row: Row) throws -> PriceKey {
        guard let finish = CardFinish(rawValue: try row.decode(forColumn: "finish")) else {
            throw InventoryError.invalidRecord
        }
        return try PriceKey(printingID: row.decode(forColumn: "printingID"), finish: finish)
    }

    /// Called in the same transaction as the catalogue identity checks and upsert.
    /// The shared client serializes requests. Apply validated observations in write order.
    /// A wall-clock timestamp can go backwards and is not a sequence number.
    static func savePrices(_ prices: [PriceRecord], in db: Database) throws {
        guard !prices.isEmpty else { return }
        let upsert = try db.makeStatement(sql: """
            INSERT INTO prices (printingID, finish, currency, minorUnits, source, retrievedAt)
            VALUES (?, ?, ?, ?, ?, ?)
            ON CONFLICT(printingID, finish) DO UPDATE SET
                minorUnits = excluded.minorUnits, source = excluded.source, retrievedAt = excluded.retrievedAt
            """)
        for price in prices {
            try upsert.execute(arguments: [
                price.printingID, price.finish.rawValue, price.currency, price.usdMinorUnits,
                price.source, price.retrievedAt.timeIntervalSinceReferenceDate
            ])
        }
    }

    func cachedRate() throws -> ExchangeRate? {
        try store.read { try Self.readRate($0) }
    }

    private static func readRate(_ db: Database) throws -> ExchangeRate? {
        guard let row = try Row.fetchOne(db, sql: """
            SELECT * FROM exchangeRates WHERE base = 'USD' AND quote = 'AUD'
            """) else { return nil }
        return try decodeRate(row)
    }

    /// Validate a staged exchange rate with the same decoder used by the live collection.
    static func decodeRate(_ row: Row) throws -> ExchangeRate {
        let raw: String = try row.decode(forColumn: "rate")
        // Decimal(string:) alone accepts a numeric prefix followed by invalid text.
        guard raw.wholeMatch(of: #/[0-9]+(?:\.[0-9]+)?/#) != nil,
              let rate = Decimal(string: raw, locale: Locale(identifier: "en_US_POSIX")),
              rate > 0 else { throw InventoryError.invalidRecord }
        return try ExchangeRate(
            audPerUSD: rate,
            effectiveAt: Date(timeIntervalSinceReferenceDate: row.decode(forColumn: "effectiveAt")),
            retrievedAt: Date(timeIntervalSinceReferenceDate: row.decode(forColumn: "retrievedAt")),
            source: row.decode(forColumn: "source")
        )
    }

    func cacheRate(_ rate: ExchangeRate, generation: UUID) throws {
        guard generation == collectionGeneration else { throw CancellationError() }
        guard !rate.audPerUSD.isNaN, rate.audPerUSD > 0 else { throw InventoryError.invalidRecord }
        var value = rate.audPerUSD
        let decimalText = NSDecimalString(&value, Locale(identifier: "en_US_POSIX"))
        try store.write { db in
            try db.execute(sql: """
                INSERT INTO exchangeRates (base, quote, rate, source, effectiveAt, retrievedAt)
                VALUES ('USD', 'AUD', ?, ?, ?, ?)
                ON CONFLICT(base, quote) DO UPDATE SET
                    rate = excluded.rate, source = excluded.source,
                    effectiveAt = excluded.effectiveAt, retrievedAt = excluded.retrievedAt
                WHERE excluded.effectiveAt >= exchangeRates.effectiveAt
                """, arguments: [
                    decimalText, rate.source, rate.effectiveAt.timeIntervalSinceReferenceDate,
                    rate.retrievedAt.timeIntervalSinceReferenceDate
                ])
        }
    }
}
