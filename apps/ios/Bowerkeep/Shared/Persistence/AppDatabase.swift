import Foundation
import GRDB

/// All access, including migration, goes through a single serialized writer.
/// Synchronous operations on the actor cannot interleave inside a transaction.
actor AppDatabase: CollectionRepository {
    let store: DatabaseQueue
    let deviceID: UUID

    init(url: URL, deviceID: UUID = UUID()) throws {
        try self.init(store: DatabaseQueue(path: url.path), deviceID: deviceID)
    }

    /// An omitted writer creates a private in-memory database for tests.
    init(store: DatabaseQueue? = nil, deviceID: UUID = UUID()) throws {
        let queue = try store ?? DatabaseQueue()
        let migrator = Self.migrations
        try queue.read { db in
            let applied = try migrator.appliedIdentifiers(db)
            let completed = try migrator.completedMigrations(db)
            guard applied == Set(completed),
                  try Int.fetchOne(db, sql: "PRAGMA user_version") == completed.count else {
                throw InventoryError.unsupportedSchema
            }
        }
        try migrator.migrate(queue)
        self.store = queue
        self.deviceID = try queue.write { db in
            try db.execute(
                sql: "INSERT OR IGNORE INTO settings (key, value) VALUES ('originDeviceID', ?)",
                arguments: [deviceID.uuidString]
            )
            guard let stored = try String.fetchOne(db, sql: "SELECT value FROM settings WHERE key = 'originDeviceID'"),
                  let id = UUID(uuidString: stored) else { throw InventoryError.invalidRecord }
            return id
        }
    }

    func createDeck(named name: String) throws -> Deck {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { throw InventoryError.invalidDeckName }
        let id = UUID()
        let now = Date.now.timeIntervalSinceReferenceDate
        return try store.write { db in
            try db.execute(sql: """
                INSERT INTO decks (id, name, createdAt, modifiedAt, revision, originDeviceID)
                VALUES (?, ?, ?, ?, 1, ?)
                """, arguments: [id, trimmed, now, now, deviceID])
            return try Self.liveDeck(id, in: db)
        }
    }

    func decks(includeDeleted: Bool) throws -> [Deck] {
        try store.read { db in
            let predicate = includeDeleted ? "" : "WHERE deletedAt IS NULL"
            return try Row.fetchAll(db, sql: """
                SELECT * FROM decks \(predicate) ORDER BY name COLLATE NOCASE, id
                """).map(InventoryRows.deck)
        }
    }

    func deleteDeck(_ id: UUID) throws {
        try store.write { db in
            _ = try Self.liveDeck(id, in: db)
            let now = Date.now.timeIntervalSinceReferenceDate
            try db.execute(sql: """
                UPDATE copies SET deckID = NULL, isCommander = 0,
                    modifiedAt = max(modifiedAt, ?), revision = revision + 1
                WHERE deckID = ? AND deletedAt IS NULL
                """, arguments: [now, id])
            try db.execute(sql: """
                UPDATE decks SET modifiedAt = max(modifiedAt, ?), deletedAt = max(modifiedAt, ?),
                    revision = revision + 1 WHERE id = ?
                """, arguments: [now, now, id])
        }
    }

    static func liveDeck(_ id: UUID, in db: Database) throws -> Deck {
        guard let row = try Row.fetchOne(db, sql: "SELECT * FROM decks WHERE id = ? AND deletedAt IS NULL",
                                         arguments: [id]) else { throw InventoryError.invalidLocation }
        return try InventoryRows.deck(row)
    }
}
