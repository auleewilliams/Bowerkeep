import Foundation
import GRDB

/// Only files that match a shipped schema are eligible for migration or replacement.
struct BackupContents: Equatable, Sendable {
    let version: Int
    let copies: Int
    let decks: Int
    let deviceID: UUID

    static func read(_ url: URL, importingAt date: Date? = nil) throws -> Self {
        var config = Configuration()
        config.readonly = true
        config.prepareDatabase { db in
            try db.execute(sql: "PRAGMA trusted_schema = OFF; PRAGMA cell_size_check = ON")
        }
        let queue = try DatabaseQueue(path: url.path, configuration: config)
        defer { try? queue.close() }
        return try verify(queue, importingAt: date)
    }

    static func verify(_ queue: DatabaseQueue, importingAt date: Date? = nil) throws -> Self {
        let migrator = AppDatabase.migrations
        let version = try queue.read { db in
            guard try Int.fetchOne(db, sql: "PRAGMA application_id") == AppDatabase.applicationID,
                  let value = try Int.fetchOne(db, sql: "PRAGMA user_version"),
                  value > 0, value <= migrator.migrations.count else {
                throw InventoryError.unsupportedSchema
            }
            return value
        }
        // Compare the complete schema before consulting imported tables. A matching
        // header alone does not exclude extra triggers, views or altered constraints.
        let reference = try DatabaseQueue()
        try migrator.migrate(reference, upTo: migrator.migrations[version - 1])
        let expected = try reference.read(schema)
        return try queue.read { db in
            guard try schema(db) == expected,
                  try String.fetchOne(db, sql: "PRAGMA journal_mode") == "delete" else {
                throw InventoryError.unsupportedSchema
            }
            try AppDatabase.checkSchema(db, migrator: migrator)
            guard try String.fetchAll(db, sql: "PRAGMA integrity_check") == ["ok"],
                  try Row.fetchOne(db, sql: "PRAGMA foreign_key_check") == nil else {
                throw InventoryError.invalidRecord
            }
            try checkInventory(db, version: version, importingAt: date)
            guard let copies = try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM copies WHERE deletedAt IS NULL"),
                  let decks = try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM decks WHERE deletedAt IS NULL") else {
                throw InventoryError.invalidRecord
            }
            return try Self(version: version, copies: copies, decks: decks, deviceID: AppDatabase.originDevice(in: db))
        }
    }

    private static func schema(_ db: Database) throws -> [[DatabaseValue]] {
        try Row.fetchAll(db, sql: """
            SELECT type, name, tbl_name, sql FROM sqlite_schema
            WHERE name NOT GLOB 'sqlite_*' ORDER BY type, name
            """).map { Array($0.databaseValues) }
    }

    // SQLite REAL can hold infinities and dates outside the range used by
    // Foundation formatting and expiry timers. Allow both distant endpoints
    // so a changed device clock never prevents recovery of a local snapshot.
    private static let supportedDates = Date.distantPast...Date.distantFuture

    private static func checkDates(_ db: Database, version: Int) throws {
        let sync = ["createdAt", "modifiedAt", "deletedAt"]
        var dates = [
            "copies": sync, "decks": sync,
            "scanSessions": sync + ["startedAt", "endedAt"],
            "recognitionEvents": sync + ["recordedAt"],
            "printings": ["cachedAt"], "prices": ["retrievedAt"]
        ]
        if version >= 3 { dates["catalogAliases"] = ["cachedAt"] }
        if version >= 4 { dates["printingSearches"] = ["cachedAt"] }
        let bounds: StatementArguments = [
            "earliest": supportedDates.lowerBound.timeIntervalSinceReferenceDate,
            "latest": supportedDates.upperBound.timeIntervalSinceReferenceDate
        ]
        // Only fixed schema names enter the query. NULL is valid for an open
        // session, a live record or an uncached printing.
        for (table, columns) in dates {
            let invalid = columns.map { "\($0) NOT BETWEEN :earliest AND :latest" }.joined(separator: " OR ")
            let sql = "SELECT 1 FROM \(table) WHERE \(invalid) LIMIT 1"
            guard try Row.fetchOne(db, sql: sql, arguments: bounds) == nil else {
                throw InventoryError.invalidRecord
            }
        }
    }

    private static func checkInventory(_ db: Database, version: Int, importingAt date: Date?) throws {
        try checkDates(db, version: version)
        if let receipt = try AppDatabase.backupReceipt(in: db), !supportedDates.contains(receipt.createdAt) {
            throw InventoryError.invalidRecord
        }
        _ = try AppDatabase.defaultCondition(in: db)
        _ = try AppDatabase.valueThreshold(in: db)
        // SQLite's trim constraint covers ASCII. Match create and rename for Unicode too.
        let names = try String.fetchCursor(db, sql: "SELECT name FROM decks")
        while let name = try names.next() {
            guard !name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                throw InventoryError.invalidRecord
            }
        }
        let printings = try Row.fetchCursor(db, sql: "SELECT * FROM printings")
        while let row = try printings.next() {
            try InventoryRows.validatePrinting(InventoryRows.printing(row))
        }
        let decoder = JSONDecoder()
        let candidates = try String.fetchCursor(db, sql: "SELECT candidates FROM recognitionEvents")
        while let value = try candidates.next() {
            _ = try decoder.decode([UUID].self, from: Data(value.utf8))
        }
        let rates = try Row.fetchCursor(db, sql: "SELECT * FROM exchangeRates")
        while let row = try rates.next() {
            let rate = try AppDatabase.decodeRate(row)
            // A later observation cannot have been known at retrieval. Accepting
            // one could prevent a subsequent, valid rate from replacing it.
            guard supportedDates.contains(rate.effectiveAt), supportedDates.contains(rate.retrievedAt),
                  rate.effectiveAt <= rate.retrievedAt else { throw InventoryError.invalidRecord }
            // An imported future observation could block every current rate.
            // A clock correction must never block recovery of our own rollback.
            if let date, rate.effectiveAt > date { throw InventoryError.invalidRecord }
        }
        // Reserve the largest integer. InventoryRows.nextRevisionSQL keeps
        // later edits and their rollback snapshots inside the same range.
        let invalidRevision = try Row.fetchOne(db, sql: """
            SELECT 1 FROM copies WHERE revision < 1 OR revision = :maximum
            UNION ALL SELECT 1 FROM decks WHERE revision < 1 OR revision = :maximum
            UNION ALL SELECT 1 FROM scanSessions WHERE revision < 1 OR revision = :maximum
            UNION ALL SELECT 1 FROM recognitionEvents WHERE revision < 1 OR revision = :maximum
            LIMIT 1
            """, arguments: ["maximum": Int64.max])
        guard invalidRevision == nil else { throw InventoryError.invalidRecord }
        // These relationships cross tables and cannot be expressed by a single CHECK.
        let invalid = try Row.fetchOne(db, sql: """
            SELECT 1 FROM copies c
            JOIN printings p ON p.id = c.printingID
            LEFT JOIN decks d ON d.id = c.deckID
            WHERE (c.deletedAt IS NULL AND d.deletedAt IS NOT NULL)
                OR NOT EXISTS (SELECT 1 FROM json_each(p.finishes) WHERE value = c.finish)
            LIMIT 1
            """)
        guard invalid == nil else { throw InventoryError.invalidRecord }
    }
}
