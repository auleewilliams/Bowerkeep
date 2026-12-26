import Foundation
import GRDB

extension AppDatabase: DeckRepository {
    /// The picker and each deck row refer to individual physical copies. Read
    /// their printings once, even when many copies share an edition.
    func deckSnapshot() throws -> DeckSnapshot {
        try store.read { db in
            let decks = try Self.decks(in: db, includeDeleted: false)
            let printings = try Row.fetchAll(db, sql: """
                SELECT * FROM printings WHERE id IN (
                    SELECT DISTINCT printingID FROM copies WHERE deletedAt IS NULL
                )
                """).map(InventoryRows.printing)
            let byID = Dictionary(uniqueKeysWithValues: printings.map { ($0.id, $0) })
            let rows = try Row.fetchCursor(db, sql: """
                SELECT c.* FROM copies c LEFT JOIN printings p ON p.id = c.printingID
                WHERE c.deletedAt IS NULL
                ORDER BY c.isCommander DESC, p.name COLLATE NOCASE, p.setCode, p.collectorNumber,
                         c.printingID, c.finish, c.condition, c.id
                """)
            var cards: [DeckCard] = []
            while let row = try rows.next() {
                let copy = try InventoryRows.copy(row)
                guard let printing = byID[copy.printingID] else { throw InventoryError.invalidPrinting }
                cards.append(DeckCard(copy: copy, printing: printing))
            }
            return DeckSnapshot(decks: decks, cards: cards)
        }
    }

    func renameDeck(_ deck: Deck, to name: String) throws -> Deck {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { throw InventoryError.invalidDeckName }
        return try store.write { db in
            let current = try Self.liveDeck(deck.id, in: db)
            guard current.sync.revision == deck.sync.revision else { throw DeckError.staleDeck }
            guard current.name != trimmed else { return current }
            try db.execute(sql: """
                UPDATE decks SET name = ?, modifiedAt = max(modifiedAt, ?),
                    revision = \(InventoryRows.nextRevisionSQL)
                WHERE id = ?
                """, arguments: [trimmed, Date.now.timeIntervalSinceReferenceDate, deck.id])
            return try Self.liveDeck(deck.id, in: db)
        }
    }

    func deleteDeck(_ deck: Deck, finishing sessionID: UUID?) throws {
        try deleteDeck(deck.id, matchingRevision: deck.sync.revision, finishing: sessionID)
    }
}
