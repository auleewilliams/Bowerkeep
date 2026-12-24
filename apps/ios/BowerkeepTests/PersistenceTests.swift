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
        let printingID = UUID()
        let deckID = UUID()
        let commanderID = UUID()
        let deletedID = UUID()
        let deviceID = UUID()
        try AppDatabase.migrations.migrate(queue, upTo: "v1-inventory")
        try await queue.write { db in
            try db.execute(sql: "INSERT INTO settings (key, value) VALUES ('fixture', 'preserve')")
            try db.execute(sql: """
                INSERT INTO printings (id, name, setCode, setName, collectorNumber, language,
                    typeLine, finishes, faceNames)
                VALUES (?, 'Old Archive', 'TST', 'Test Edition', '12b', 'en', 'Artifact', '["foil"]', '[]')
                """, arguments: [printingID])
            try db.execute(sql: """
                INSERT INTO decks (id, name, createdAt, modifiedAt, revision, originDeviceID)
                VALUES (?, 'Autumn', 100, 200, 3, ?)
                """, arguments: [deckID, deviceID])
            try db.execute(sql: """
                INSERT INTO copies (id, printingID, finish, condition, deckID, isCommander, createdAt,
                    modifiedAt, deletedAt, revision, originDeviceID)
                VALUES (?, ?, 'foil', 'nearMint', ?, 1, 101, 201, NULL, 4, ?),
                       (?, ?, 'foil', 'played', NULL, 0, 102, 202, 202, 2, ?)
                """, arguments: [commanderID, printingID, deckID, deviceID, deletedID, printingID, deviceID])
        }
        _ = try AppDatabase(store: queue)
        let reopened = try AppDatabase(store: queue)
        let deck = try await reopened.decks(includeDeleted: false)
        #expect(deck.map(\.id) == [deckID])
        #expect(deck.first?.sync.revision == 3)
        let copies = try await reopened.copies(of: printingID, includeDeleted: true)
        #expect(copies.map(\.id) == [commanderID, deletedID])
        #expect(copies.first?.isCommander == true)
        #expect(copies.first?.location == .deck(deckID))
        #expect(copies.first?.sync.createdAt == Date(timeIntervalSinceReferenceDate: 101))
        #expect(copies.first?.sync.modifiedAt == Date(timeIntervalSinceReferenceDate: 201))
        #expect(copies.first?.sync.revision == 4)
        #expect(copies.last?.sync.deletedAt == Date(timeIntervalSinceReferenceDate: 202))
        #expect(copies.last?.sync.revision == 2)
        #expect(copies.allSatisfy { $0.sync.originDeviceID == deviceID })
        let groups = try await reopened.groups(matching: .init())
        #expect(groups.map(\.quantity) == [1])
        #expect(groups.first?.printing.id == printingID)
        try await queue.read { db in
            let saved = try String.fetchOne(db, sql: "SELECT value FROM settings WHERE key = 'fixture'")
            let integrity = try String.fetchOne(db, sql: "PRAGMA integrity_check")
            let violations = try Row.fetchAll(db, sql: "PRAGMA foreign_key_check")
            #expect(saved == "preserve")
            #expect(integrity == "ok")
            #expect(violations.isEmpty)
            for table in ["printings", "copies", "decks", "scanSessions", "recognitionEvents", "prices", "exchangeRates", "settings"] {
                let exists = try db.tableExists(table)
                #expect(exists)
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
            let identifiers = try AppDatabase.migrations.appliedIdentifiers(db)
            #expect(identifiers.contains("v999-future"))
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
            let identifier = try Int.fetchOne(db, sql: "PRAGMA application_id")
            let version = try Int.fetchOne(db, sql: "PRAGMA user_version")
            let marker = try String.fetchOne(db, sql: "SELECT marker FROM unrelated")
            #expect(identifier == applicationID)
            #expect(version == 0)
            #expect(marker == "preserve")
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
            let version = try Int.fetchOne(db, sql: "PRAGMA user_version")
            let identifier = try Int.fetchOne(db, sql: "PRAGMA application_id")
            #expect(version == 1)
            #expect(identifier == 81)
        }
    }

    @Test func anEmptyDatabaseClaimedByAnotherAppIsNotAvailable() throws {
        let queue = try DatabaseQueue()
        try queue.write { db in try db.execute(sql: "PRAGMA application_id = 12345") }
        #expect(throws: InventoryError.unsupportedSchema) { try AppDatabase(store: queue) }
        try queue.read { db in
            let identifier = try Int.fetchOne(db, sql: "PRAGMA application_id")
            let version = try Int.fetchOne(db, sql: "PRAGMA user_version")
            let tables = try String.fetchAll(db, sql: "SELECT name FROM sqlite_master WHERE type = 'table'")
            #expect(identifier == 12345)
            #expect(version == 0)
            #expect(tables.isEmpty)
        }
    }

    @Test func interruptedFirstMigrationCanResumeFromEmptyHistory() throws {
        let queue = try DatabaseQueue()
        try queue.write { db in
            try db.execute(sql: "CREATE TABLE grdb_migrations (identifier TEXT NOT NULL PRIMARY KEY)")
        }
        _ = try AppDatabase(store: queue)
        try queue.read { db in
            let complete = try AppDatabase.migrations.hasCompletedMigrations(db)
            let copiesExist = try db.tableExists("copies")
            #expect(complete)
            #expect(copiesExist)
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
