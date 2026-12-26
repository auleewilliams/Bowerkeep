import Foundation
import GRDB

/// All access, including migration, goes through a single serialized writer.
/// Synchronous operations on the actor cannot interleave inside a transaction.
actor AppDatabase: CollectionRepository {
    static let applicationID = 0x424F_574B // BOWK

    private(set) var store: DatabaseQueue
    private(set) var deviceID: UUID
    let backupFiles: BackupFiles?
    let backupCheckpoint: @Sendable (BackupCheckpoint) throws -> Void
    var pendingImport: PendingImport?
    var collectionGeneration = UUID()
    var preparedExports: [URL: (generation: UUID, receipt: BackupReceipt)] = [:]

    init(
        url: URL, deviceID: UUID = UUID(),
        exportDirectory: URL = FileManager.default.temporaryDirectory,
        backupCheckpoint: @escaping @Sendable (BackupCheckpoint) throws -> Void = { _ in }
    ) throws {
        let files = BackupFiles(live: url, exportDirectory: exportDirectory)
        try files.recoverIfNeeded()
        files.removeStaging()
        try self.init(
            store: DatabaseQueue(path: url.path), deviceID: deviceID,
            files: files, backupCheckpoint: backupCheckpoint
        )
    }

    /// An omitted writer creates a private in-memory database for tests.
    init(store: DatabaseQueue? = nil, deviceID: UUID = UUID()) throws {
        try self.init(store: store ?? DatabaseQueue(), deviceID: deviceID, files: nil, backupCheckpoint: { _ in })
    }

    private init(
        store queue: DatabaseQueue, deviceID: UUID, files: BackupFiles?,
        backupCheckpoint: @escaping @Sendable (BackupCheckpoint) throws -> Void
    ) throws {
        let migrator = Self.migrations
        try queue.read { try Self.checkSchema($0, migrator: migrator) }
        try migrator.migrate(queue)
        self.backupFiles = files
        self.backupCheckpoint = backupCheckpoint
        self.store = queue
        self.deviceID = try queue.write { db in
            try db.execute(
                sql: "INSERT OR IGNORE INTO settings (key, value) VALUES ('originDeviceID', ?)",
                arguments: [deviceID.uuidString]
            )
            return try Self.originDevice(in: db)
        }
    }

    static func originDevice(in db: Database) throws -> UUID {
        guard let stored = try String.fetchOne(db, sql: "SELECT value FROM settings WHERE key = 'originDeviceID'"),
              let id = UUID(uuidString: stored) else { throw InventoryError.invalidRecord }
        return id
    }

    func useReopenedStore(_ queue: DatabaseQueue, deviceID: UUID) {
        self.store = queue
        self.deviceID = deviceID
    }

    /// Check ownership before GRDB creates its migration table or changes the file header.
    static func checkSchema(_ db: Database, migrator: DatabaseMigrator) throws {
        let identifier = try Int.fetchOne(db, sql: "PRAGMA application_id")
        let applied = try migrator.appliedIdentifiers(db)
        let completed = try migrator.completedMigrations(db)
        guard applied == Set(completed),
              try Int.fetchOne(db, sql: "PRAGMA user_version") == completed.count else {
            throw InventoryError.unsupportedSchema
        }

        if completed.isEmpty {
            // An interrupted first migration may leave only GRDB's empty history table.
            let otherObjects = try Int.fetchOne(db, sql: """
                SELECT COUNT(*) FROM sqlite_schema
                WHERE name NOT GLOB 'sqlite_*'
                  AND NOT (type = 'table' AND name = 'grdb_migrations')
                """)
            guard identifier == 0, otherObjects == 0 else { throw InventoryError.unsupportedSchema }
        } else if identifier != applicationID {
            throw InventoryError.unsupportedSchema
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
        try store.read { try Self.decks(in: $0, includeDeleted: includeDeleted) }
    }

    static func decks(in db: Database, includeDeleted: Bool) throws -> [Deck] {
        let predicate = includeDeleted ? "" : "WHERE deletedAt IS NULL"
        return try Row.fetchAll(db, sql: """
            SELECT * FROM decks \(predicate) ORDER BY name COLLATE NOCASE, id
            """).map(InventoryRows.deck)
    }

    func deleteDeck(_ id: UUID) throws {
        try deleteDeck(id, matchingRevision: nil)
    }

    func deleteDeck(_ id: UUID, matchingRevision: Int64?, finishing sessionID: UUID? = nil) throws {
        try store.write { db in
            let deck = try Self.liveDeck(id, in: db)
            if let matchingRevision, matchingRevision != deck.sync.revision { throw DeckError.staleDeck }
            if let sessionID {
                try Self.endScan(sessionID, at: .now, requiringDeck: id, in: db)
            }
            let now = Date.now.timeIntervalSinceReferenceDate
            try db.execute(sql: """
                UPDATE copies SET deckID = NULL, isCommander = 0,
                    modifiedAt = max(modifiedAt, ?), revision = \(InventoryRows.nextRevisionSQL)
                WHERE deckID = ? AND deletedAt IS NULL
                """, arguments: [now, id])
            try db.execute(sql: """
                UPDATE decks SET modifiedAt = max(modifiedAt, ?), deletedAt = max(modifiedAt, ?),
                    revision = \(InventoryRows.nextRevisionSQL) WHERE id = ?
                """, arguments: [now, now, id])
        }
    }

    static func liveDeck(_ id: UUID, in db: Database) throws -> Deck {
        guard let row = try Row.fetchOne(db, sql: "SELECT * FROM decks WHERE id = ? AND deletedAt IS NULL",
                                         arguments: [id]) else { throw InventoryError.invalidLocation }
        return try InventoryRows.deck(row)
    }
}
