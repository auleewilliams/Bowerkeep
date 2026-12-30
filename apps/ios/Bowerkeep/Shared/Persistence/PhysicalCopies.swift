import Foundation
import GRDB

extension AppDatabase {
    func add(
        _ printing: CardPrinting, finish: CardFinish, condition: CardCondition,
        to location: InventoryLocation, quantity: Int
    ) throws -> [OwnedCardCopy] {
        try store.write { db in
            try Self.insertCopies(
                printing, finish: finish, condition: condition, to: location,
                quantity: quantity, deviceID: deviceID, in: db
            )
        }
    }

    /// A scan supplies the event ID for its one copy. Manual additions use fresh IDs.
    static func insertCopies(
        _ printing: CardPrinting, finish: CardFinish, condition: CardCondition, to location: InventoryLocation,
        quantity: Int, firstID: UUID = UUID(), deviceID: UUID, in db: Database
    ) throws -> [OwnedCardCopy] {
        guard quantity > 0 else { throw InventoryError.invalidQuantity }
        guard printing.finishes.contains(finish) else { throw InventoryError.unsupportedFinish }
        if let deckID = location.deckID { _ = try Self.liveDeck(deckID, in: db) }
        try InventoryRows.insertPrinting(printing, in: db)
        let stored = try InventoryRows.printing(id: printing.id, in: db)
        guard stored.hasSameIdentity(as: printing) else {
            throw InventoryError.invalidPrinting
        }
        guard stored.finishes.contains(finish) else { throw InventoryError.unsupportedFinish }

        let insert = try db.makeStatement(sql: """
            INSERT INTO copies (id, printingID, finish, condition, deckID, isCommander,
                createdAt, modifiedAt, revision, originDeviceID)
            VALUES (?, ?, ?, ?, ?, 0, ?, ?, 1, ?)
            """)
        let now = Date.now
        let stamp = now.timeIntervalSinceReferenceDate
        let metadata = SyncMetadata(
            createdAt: now, modifiedAt: now, deletedAt: nil, revision: 1, originDeviceID: deviceID
        )
        return try (0..<quantity).map { index in
            let id = index == 0 ? firstID : UUID()
            try insert.execute(arguments: [
                id, printing.id, finish.rawValue, condition.rawValue, location.deckID, stamp, stamp, deviceID
            ])
            return OwnedCardCopy(
                id: id, printingID: printing.id, finish: finish, condition: condition,
                location: location, isCommander: false, sync: metadata
            )
        }
    }

    func update(_ id: UUID, _ change: CopyChange) throws -> OwnedCardCopy {
        try update(id, change, matchingRevision: nil)
    }

    func update(_ id: UUID, _ change: CopyChange, matchingRevision: Int64?) throws -> OwnedCardCopy {
        try store.write { db in
            let original = try Self.copy(id, in: db)
            guard original.sync.deletedAt == nil else { throw InventoryError.missingCopy }
            if let matchingRevision, original.sync.revision != matchingRevision {
                throw InventoryError.staleCopy
            }
            let now = max(Date.now, original.sync.modifiedAt).timeIntervalSinceReferenceDate
            var location = original.location
            var commander = original.isCommander
            var finish = original.finish
            var condition = original.condition
            var deleted: Double?

            switch change {
            case let .move(destination):
                if let deckID = destination.deckID { _ = try Self.liveDeck(deckID, in: db) }
                // Check the stored copy and its revision even for an apparent no-op.
                guard destination != location else { return original }
                commander = false
                location = destination
            case let .undoMove(destination, wasCommander):
                // The original deck may have been removed or the copy edited while the toast was visible.
                guard matchingRevision != nil else { throw InventoryError.staleCopy }
                guard !wasCommander || destination.deckID != nil else { throw InventoryError.invalidLocation }
                if let deckID = destination.deckID { _ = try Self.liveDeck(deckID, in: db) }
                location = destination
                commander = wasCommander
            case let .edit(newFinish, newCondition):
                let card = try InventoryRows.printing(id: original.printingID, in: db)
                guard card.finishes.contains(newFinish) else { throw InventoryError.unsupportedFinish }
                finish = newFinish
                condition = newCondition
            case let .commander(flag):
                guard !flag || location.deckID != nil else { throw InventoryError.invalidLocation }
                commander = flag
            case .delete:
                deleted = now
            }

            try db.execute(sql: """
                UPDATE copies SET deckID = ?, isCommander = ?, finish = ?, condition = ?,
                    modifiedAt = ?, deletedAt = ?, revision = \(InventoryRows.nextRevisionSQL) WHERE id = ?
                """, arguments: [location.deckID, commander, finish.rawValue, condition.rawValue, now, deleted, id])
            return try Self.copy(id, in: db)
        }
    }

    func copies(of printingID: UUID?, includeDeleted: Bool) throws -> [OwnedCardCopy] {
        try store.read { try Self.copies(in: $0, of: printingID, includeDeleted: includeDeleted) }
    }

    private static func copies(
        in db: Database, of printingID: UUID?, includeDeleted: Bool
    ) throws -> [OwnedCardCopy] {
        var sql = "SELECT * FROM copies WHERE 1"
        var arguments = StatementArguments()
        if !includeDeleted { sql += " AND deletedAt IS NULL" }
        if let printingID {
            sql += " AND printingID = ?"
            arguments += [printingID]
        }
        sql += " ORDER BY createdAt, id"
        return try Row.fetchAll(db, sql: sql, arguments: arguments).map(InventoryRows.copy)
    }

    func groups(matching query: InventoryQuery) throws -> [InventoryGroup] {
        try store.read { try Self.groups(in: $0, matching: query) }
    }

    /// A move or deck deletion can affect the detail, its group and location totals.
    /// Read all three from one snapshot. The list alone never materializes every copy.
    func inventorySnapshot(
        includingCopiesOf printingID: UUID?
    ) throws -> (groups: [InventoryGroup], decks: [Deck], copies: [OwnedCardCopy]) {
        try store.read { db in
            let groups = try Self.groups(in: db, matching: .init())
            let decks = try Self.decks(in: db, includeDeleted: false)
            let copies = try printingID.map { try Self.copies(in: db, of: $0, includeDeleted: false) } ?? []
            return (groups, decks, copies)
        }
    }

    private static func groups(in db: Database, matching query: InventoryQuery) throws -> [InventoryGroup] {
        var sql = """
            SELECT p.*, c.finish, c.condition, c.deckID, c.isCommander, COUNT(*) AS quantity
            FROM copies c JOIN printings p ON p.id = c.printingID
            WHERE c.deletedAt IS NULL
            """
        var arguments = StatementArguments()
        switch query.location {
        case .collection: sql += " AND c.deckID IS NULL"
        case let .deck(id):
            sql += " AND c.deckID = ?"
            arguments += [id]
        case nil: break
        }
        sql += """

            GROUP BY c.printingID, c.finish, c.condition, c.deckID, c.isCommander
            ORDER BY p.name COLLATE NOCASE, p.setCode, p.collectorNumber, p.id,
                     c.finish, c.condition, c.deckID, c.isCommander DESC
            """
        return try Row.fetchAll(db, sql: sql, arguments: arguments).map(InventoryRows.group)
    }

    private static func copy(_ id: UUID, in db: Database) throws -> OwnedCardCopy {
        guard let row = try Row.fetchOne(db, sql: "SELECT * FROM copies WHERE id = ?", arguments: [id]) else {
            throw InventoryError.missingCopy
        }
        return try InventoryRows.copy(row)
    }
}
