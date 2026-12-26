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
            try checkInventory(db, importingAt: date)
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

    private static func checkInventory(_ db: Database, importingAt date: Date?) throws {
        _ = try AppDatabase.backupReceipt(in: db)
        _ = try AppDatabase.defaultCondition(in: db)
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
            guard rate.effectiveAt.timeIntervalSinceReferenceDate.isFinite,
                  rate.retrievedAt.timeIntervalSinceReferenceDate.isFinite,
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
