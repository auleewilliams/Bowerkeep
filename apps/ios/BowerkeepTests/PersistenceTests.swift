import Foundation
import GRDB
import Testing
@testable import Bowerkeep

extension CardPrinting {
    static func fixture(
        id: UUID = UUID(),
        name: String = "Winter Archive",
        setCode: String = "TST",
        number: String = "42a",
        finishes: Set<CardFinish> = [.nonfoil, .foil]
    ) -> Self {
        Self(
            id: id, oracleID: UUID(), name: name, setCode: setCode,
            setName: "Test Edition", collectorNumber: number, language: "en",
            typeLine: "Artifact", finishes: finishes, imageURL: nil
        )
    }
}

struct PersistenceTests {
    @Test func duplicatesHaveSeparateIdentitiesAndOneLocation() async throws {
        let device = UUID()
        let database = try AppDatabase(deviceID: device)
        let repository: any CollectionRepository = database
        let card = CardPrinting.fixture()
        let deck = try await repository.createDeck(named: "Meadow")
        let added = try await repository.add(card, finish: .foil, condition: .played, to: .collection, quantity: 2)
        #expect(added.count == 2)
        let first = try #require(added.first)
        let second = try #require(added.last)
        #expect(first.id != second.id)
        #expect(first.sync.originDeviceID == device)
        #expect(first.sync.revision == 1)
        let initial = try await repository.groups(matching: .init())
        #expect(initial.map(\.quantity) == [2])
        #expect(initial.first?.printing == card)

        let moved = try await repository.update(first.id, .move(.deck(deck.id)))
        #expect(moved.id == first.id)
        #expect(moved.sync.createdAt == first.sync.createdAt)
        #expect(moved.sync.modifiedAt >= first.sync.modifiedAt)
        #expect(moved.sync.revision == 2)
        let commander = try await repository.update(first.id, .commander(true))
        #expect(commander.isCommander)
        #expect(commander.sync.revision == 3)
        let current = try await repository.copies(of: card.id, includeDeleted: false)
        #expect(Set(current) == [commander, second])
        let scoped = try await repository.groups(matching: .init(location: .deck(deck.id)))
        #expect(scoped.map(\.quantity) == [1])
        #expect(scoped.first?.isCommander == true)

        let returned = try await repository.update(first.id, .move(.collection))
        #expect(!returned.isCommander)
        #expect(returned.location == .collection)
        let merged = try await repository.groups(matching: .init())
        #expect(merged.map(\.quantity) == [2])
    }

    @Test func invalidWritesLeaveExistingDataUnchanged() async throws {
        let database = try AppDatabase()
        let card = CardPrinting.fixture()
        let copies = try await database.add(card, finish: .foil, condition: .damaged, to: .collection, quantity: 1)
        let original = try #require(copies.first)
        await #expect(throws: InventoryError.invalidLocation) {
            try await database.update(original.id, .move(.deck(UUID())))
        }
        await #expect(throws: InventoryError.invalidLocation) {
            try await database.update(original.id, .commander(true))
        }
        await #expect(throws: InventoryError.unsupportedFinish) {
            try await database.update(original.id, .edit(finish: .etched, condition: .nearMint))
        }
        await #expect(throws: InventoryError.invalidQuantity) {
            try await database.add(card, finish: .foil, condition: .played, to: .collection, quantity: 0)
        }
        let remaining = try await database.copies(of: card.id, includeDeleted: true)
        #expect(remaining == [original])
    }

    @Test func reopenPreservesIdentityAndCollectionIsSQLNull() async throws {
        let directory = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let file = directory.appending(path: "test.sqlite")
        let card = CardPrinting.fixture()
        let saved: OwnedCardCopy
        do {
            let first = try AppDatabase(url: file)
            let added = try await first.add(card, finish: .foil, condition: .played, to: .collection, quantity: 1)
            let copy = try #require(added.first)
            saved = try await first.update(copy.id, .edit(finish: .nonfoil, condition: .damaged))
        }
        let queue = try DatabaseQueue(path: file.path)
        let reopened = try AppDatabase(store: queue)
        let records = try await reopened.copies(of: card.id, includeDeleted: false)
        #expect(records == [saved])
        #expect(saved.finish == .nonfoil)
        #expect(saved.condition == .damaged)
        let count = try await queue.read { db in
            try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM copies WHERE deckID IS NULL AND isCommander = 0")
        }
        #expect(count == 1)
        let extra = try await reopened.add(card, finish: .foil, condition: .nearMint, to: .collection, quantity: 1)
        #expect(extra.first?.sync.originDeviceID == saved.sync.originDeviceID)
    }

    @Test func deletionKeepsTombstonesAndCannotResurrectCopies() async throws {
        let database = try AppDatabase()
        let deck = try await database.createDeck(named: "Dusk")
        let card = CardPrinting.fixture()
        let added = try await database.add(card, finish: .nonfoil, condition: .nearMint, to: .deck(deck.id), quantity: 2)
        let first = try #require(added.first)
        let last = try #require(added.last)
        let removed = try await database.update(first.id, .delete)
        #expect(removed.sync.deletedAt != nil)
        #expect(removed.sync.revision == 2)
        await #expect(throws: InventoryError.missingCopy) {
            try await database.update(first.id, .move(.collection))
        }
        _ = try await database.update(last.id, .commander(true))
        try await database.deleteDeck(deck.id)
        let visible = try await database.copies(of: nil, includeDeleted: false)
        #expect(visible.map(\.id) == [last.id])
        #expect(visible.first?.location == .collection)
        #expect(visible.first?.isCommander == false)
        let history = try await database.copies(of: nil, includeDeleted: true)
        #expect(history.count == 2)
        #expect(history.contains(removed))
        let decks = try await database.decks(includeDeleted: true)
        #expect(decks.first?.sync.deletedAt != nil)
        #expect(decks.first?.sync.revision == 2)
        await #expect(throws: InventoryError.invalidLocation) {
            try await database.update(last.id, .move(.deck(deck.id)))
        }
    }

    @Test func failedDeckDeletionRollsBackEveryMove() async throws {
        let queue = try DatabaseQueue()
        let database = try AppDatabase(store: queue)
        let deck = try await database.createDeck(named: "Dawn")
        let copies = try await database.add(.fixture(), finish: .foil, condition: .played, to: .deck(deck.id), quantity: 3)
        try await queue.write { db in
            try db.execute(sql: """
                CREATE TRIGGER simulateFailure BEFORE UPDATE OF deletedAt ON decks
                BEGIN SELECT RAISE(ABORT, 'simulated interruption'); END
                """)
        }
        await #expect(throws: DatabaseError.self) { try await database.deleteDeck(deck.id) }
        let stored = try await database.copies(of: nil, includeDeleted: true)
        #expect(Set(stored) == Set(copies))
        let decks = try await database.decks(includeDeleted: false)
        #expect(decks.map(\.id) == [deck.id])
    }

    @Test func upgradeFromFirstMigrationPreservesDataAndAddsIndexes() async throws {
        let queue = try DatabaseQueue()
        try AppDatabase.migrations.migrate(queue, upTo: "v1-inventory")
        try await queue.write { db in
            try db.execute(sql: "INSERT INTO settings (key, value) VALUES ('fixture', 'preserve')")
        }
        _ = try AppDatabase(store: queue)
        _ = try AppDatabase(store: queue)
        try await queue.read { db in
            #expect(try String.fetchOne(db, sql: "SELECT value FROM settings WHERE key = 'fixture'") == "preserve")
            #expect(try String.fetchOne(db, sql: "PRAGMA integrity_check") == "ok")
            #expect(try Row.fetchAll(db, sql: "PRAGMA foreign_key_check").isEmpty)
            for table in ["printings", "copies", "decks", "scanSessions", "recognitionEvents", "prices", "exchangeRates", "settings"] {
                #expect(try db.tableExists(table))
            }
            let plan = try Row.fetchAll(db, sql: """
                EXPLAIN QUERY PLAN SELECT id FROM copies WHERE deckID = 'example' AND deletedAt IS NULL
                """)
            #expect(plan.contains { ($0["detail"] as String).contains("INDEX") })
        }
    }

    @Test func newerSchemaIsRejectedWithoutRewritingItsHistory() throws {
        let queue = try DatabaseQueue()
        try AppDatabase.migrations.migrate(queue)
        try queue.write { db in
            try db.execute(sql: "INSERT INTO grdb_migrations (identifier) VALUES ('v999-future')")
        }
        #expect(throws: InventoryError.unsupportedSchema) { try AppDatabase(store: queue) }
        try queue.read { db in
            #expect(try AppDatabase.migrations.appliedIdentifiers(db).contains("v999-future"))
        }
    }

    @Test(arguments: [0, 12345])
    func unrelatedDatabasesAreNeverMigrated(applicationID: Int) throws {
        let queue = try DatabaseQueue()
        try queue.write { db in
            try db.execute(sql: """
                PRAGMA application_id = \(applicationID);
                CREATE TABLE unrelated (marker TEXT);
                INSERT INTO unrelated VALUES ('preserve');
                """)
        }
        #expect(throws: InventoryError.unsupportedSchema) { try AppDatabase(store: queue) }
        try queue.read { db in
            #expect(try Int.fetchOne(db, sql: "PRAGMA application_id") == applicationID)
            #expect(try Int.fetchOne(db, sql: "PRAGMA user_version") == 0)
            #expect(try String.fetchOne(db, sql: "SELECT marker FROM unrelated") == "preserve")
            let tables = try String.fetchAll(db, sql: "SELECT name FROM sqlite_master WHERE type = 'table'")
            #expect(tables == ["unrelated"])
        }
    }

    @Test func incorrectApplicationIDIsRejectedBeforeUpgrade() throws {
        let queue = try DatabaseQueue()
        try AppDatabase.migrations.migrate(queue, upTo: "v1-inventory")
        try queue.write { db in try db.execute(sql: "PRAGMA application_id = 81") }
        #expect(throws: InventoryError.unsupportedSchema) { try AppDatabase(store: queue) }
        try queue.read { db in
            #expect(try Int.fetchOne(db, sql: "PRAGMA user_version") == 1)
            #expect(try Int.fetchOne(db, sql: "PRAGMA application_id") == 81)
        }
    }

    @Test func interruptedFirstMigrationCanResumeFromEmptyHistory() throws {
        let queue = try DatabaseQueue()
        try queue.write { db in
            try db.execute(sql: "CREATE TABLE grdb_migrations (identifier TEXT NOT NULL PRIMARY KEY)")
        }
        _ = try AppDatabase(store: queue)
        try queue.read { db in
            #expect(try AppDatabase.migrations.hasCompletedMigrations(db))
            #expect(try db.tableExists("copies"))
        }
    }

    @Test func tenThousandCopiesReconcileAndQueryWithinTwoSeconds() async throws {
        let database = try AppDatabase()
        for index in 0..<100 {
            let card = CardPrinting.fixture(name: "Fixture \(index)", number: "\(index)")
            _ = try await database.add(card, finish: .nonfoil, condition: .nearMint, to: .collection, quantity: 100)
        }
        let start = ContinuousClock.now
        let groups = try await database.groups(matching: .init(location: .collection))
        let elapsed = start.duration(to: .now)
        print("PERF grouped 10,000 copies in \(elapsed)")
        #expect(groups.count == 100)
        #expect(groups.reduce(0) { $0 + $1.quantity } == 10_000)
        #expect(elapsed < .seconds(2))
    }
}
