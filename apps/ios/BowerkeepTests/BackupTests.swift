import Foundation
import GRDB
import Testing
@testable import Bowerkeep

struct BackupTests {
    private struct Files {
        let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        var live: URL { root.appending(path: "library.sqlite") }
        var incoming: URL { root.appending(path: "import.bowerkeep") }

        init() throws {
            try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        }

        func cleanUp() {
            try? FileManager.default.removeItem(at: root)
        }
    }

    private enum Interruption: Error { case simulated }

    /// Compare every stored column, including revision metadata, tombstones and migration history.
    private func snapshot(_ url: URL) throws -> [String: [[DatabaseValue]]] {
        var config = Configuration()
        config.readonly = true
        let queue = try DatabaseQueue(path: url.path, configuration: config)
        defer { try? queue.close() }
        return try queue.read { db in
            let names = try String.fetchAll(db, sql: """
                SELECT name FROM sqlite_schema WHERE type = 'table' AND name NOT GLOB 'sqlite_*'
                """)
            var tables = [String: [[DatabaseValue]]]()
            for name in names {
                let rows = try Row.fetchAll(db, sql: "SELECT * FROM \(name.quotedDatabaseIdentifier) ORDER BY rowid")
                tables[name] = rows.map { Array($0.databaseValues) }
            }
            return tables
        }
    }

    private func populate(_ file: URL) async throws {
        let queue = try DatabaseQueue(path: file.path)
        defer { try? queue.close() }
        let store = try AppDatabase(store: queue)
        try await store.setDefaultCondition(.played)
        try await store.setValueThreshold(1_235)
        let card = CardPrinting.fixture(finishes: [.foil, .etched])
        try await store.cachePrintings([card], alias: "winter archiv", at: Date(timeIntervalSinceReferenceDate: 500))
        try await store.cacheEditionSearch(
            [card], for: card, at: Date(timeIntervalSinceReferenceDate: 500), prices: []
        )
        let deck = try await store.createDeck(named: "Lanterns")
        let old = try await store.createDeck(named: "Former deck")
        try await store.deleteDeck(old.id)
        let copies = try await store.add(card, finish: .etched, condition: .played, to: .deck(deck.id), quantity: 3)
        _ = try await store.update(try #require(copies.first).id, .commander(true))
        _ = try await store.update(try #require(copies.last).id, .delete)
        let session = UUID()
        try await queue.write { db in
            try db.execute(sql: """
                INSERT INTO scanSessions (id, deckID, defaultCondition, startedAt, endedAt,
                    createdAt, modifiedAt, revision, originDeviceID)
                VALUES (?, ?, 'played', 1, 2, 1, 2, 2, ?)
                """, arguments: [session, deck.id, deck.sync.originDeviceID])
            try db.execute(sql: """
                INSERT INTO recognitionEvents (id, sessionID, recordedAt, outcome, confidence, candidates,
                    resolvedPrintingID, corrected, latencyMilliseconds, createdAt, modifiedAt, revision, originDeviceID)
                VALUES (?, ?, 2, 'reviewed', 0.7, json_array(?), ?, 1, 50, 2, 2, 1, ?)
                """, arguments: [UUID(), session, card.id.uuidString, card.id, deck.sync.originDeviceID])
            try db.execute(sql: """
                INSERT INTO prices (printingID, finish, currency, minorUnits, source, retrievedAt)
                VALUES (?, 'etched', 'USD', 1275, 'Fixture', 500)
                """, arguments: [card.id])
            try db.execute(sql: """
                INSERT INTO exchangeRates (base, quote, rate, source, effectiveAt, retrievedAt)
                VALUES ('USD', 'AUD', '1.506', 'Fixture', 400, 500);
                INSERT INTO settings (key, value) VALUES ('testPreference', 'kept');
                """)
        }
    }

    @Test func roundTripPreservesEveryTableAndReopensForReadingAndWriting() async throws {
        let files = try Files()
        defer { files.cleanUp() }
        try await populate(files.live)
        let before = try snapshot(files.live)
        let store = try AppDatabase(url: files.live)
        let backup: any BackupService = store
        let file = try await backup.createBackup()
        defer { try? FileManager.default.removeItem(at: file) }
        #expect(file.pathExtension == "bowerkeep")
        #expect(try snapshot(file) == before)

        try await store.setDefaultCondition(.damaged)
        try await store.setValueThreshold(2_345)
        let previous = try await store.createDeck(named: "After snapshot")
        let inspection = try await backup.inspect(file)
        #expect(inspection.copies == 2)
        #expect(inspection.decks == 1)
        #expect(inspection.schemaVersion == AppDatabase.migrations.migrations.count)
        let decks = try await store.decks(includeDeleted: true)
        #expect(decks.contains(previous))
        let beforeRestore = try snapshot(files.live)
        try await backup.restore(inspection)
        #expect(try snapshot(files.live) == before)
        let restoredCondition = try await store.defaultCondition()
        #expect(restoredCondition == .played)
        let restoredThreshold = try await store.valueThreshold()
        #expect(restoredThreshold == 1_235)
        let rollback = files.live.appendingPathExtension("rollback")
        #expect(try snapshot(rollback) == beforeRestore)
        let active = try await store.copies(of: nil, includeDeleted: false)
        #expect(active.count == 2)
        let commanders = active.filter(\.isCommander)
        #expect(commanders.count == 1)
        let commander = try #require(commanders.first)
        let moved = try await store.update(commander.id, .move(.collection))
        #expect(!moved.isCommander)
        let reopened = try AppDatabase(url: files.live)
        let matches = try await reopened.cachedPrintings(for: .fuzzy("winter archiv"))
        #expect(matches.map(\.printing.id) == [commander.printingID])
        #expect(matches.first?.cachedAt == Date(timeIntervalSinceReferenceDate: 500))
        let seed = try #require(matches.first?.printing)
        let editions = try await reopened.cachedPrintings(for: .editions(seed))
        #expect(editions.map(\.printing) == [seed])
        #expect(editions.first?.cachedAt == Date(timeIntervalSinceReferenceDate: 500))
        let retrieved = Date(timeIntervalSinceReferenceDate: 500)
        let market = try await reopened.marketSnapshot(for: [commander.printingID], at: retrieved)
        let quote = market.value(for: commander.printingID, finish: .etched)
        #expect(quote.price?.usdMinorUnits == 1_275)
        #expect(quote.price?.source == "Fixture")
        #expect(quote.price?.retrievedAt == retrieved)
        #expect(quote.rate?.audPerUSD == 1.506)
        #expect(quote.rate?.source == "Fixture")
        #expect(quote.rate?.effectiveAt == Date(timeIntervalSinceReferenceDate: 400))
        #expect(quote.rate?.retrievedAt == retrieved)
        #expect(quote.audMinorUnits == 1_920)
        #expect(market.value(for: commander.printingID, finish: .foil).audMinorUnits == nil)
        let saved = try await reopened.copies(of: nil, includeDeleted: true)
        #expect(saved.count == 3)
        #expect(saved.contains(moved))
        #expect(saved.filter { $0.sync.deletedAt != nil }.count == 1)
        let created = try await reopened.createDeck(named: "After restore")
        #expect(created.sync.originDeviceID == commander.sync.originDeviceID)
    }

    @Test func restoreIsBoundToTheInspectedSnapshotAndCannotBeReplayed() async throws {
        let files = try Files()
        defer { files.cleanUp() }
        try await populate(files.incoming)
        let expected = try snapshot(files.incoming)
        let store = try AppDatabase(url: files.live)
        let backup: any BackupService = store
        let current = try await store.createDeck(named: "Untouched")
        let inspection = try await backup.inspect(files.incoming)
        let forged = BackupInspection(id: inspection.id, schemaVersion: inspection.schemaVersion, copies: 0, decks: 0)
        await #expect(throws: (any Error).self) { try await backup.restore(forged) }
        let unchanged = try await store.decks(includeDeleted: false)
        #expect(unchanged == [current])

        let confirmed = try await backup.inspect(files.incoming)
        try Data("different file".utf8).write(to: files.incoming, options: .atomic)
        try await backup.restore(confirmed)
        #expect(try snapshot(files.live) == expected)
        let next = try await store.createDeck(named: "Newer edit")
        await #expect(throws: (any Error).self) { try await backup.restore(confirmed) }
        let final = try await store.decks(includeDeleted: true)
        #expect(final.contains(next))
        #expect(next.sync.originDeviceID == final.first(where: { $0.name == "Lanterns" })?.sync.originDeviceID)
    }

    @Test(arguments: AppDatabase.migrations.migrations.indices)
    func inspectMigratesAPrivateCopyOfEachSupportedVersion(index: Int) async throws {
        let files = try Files()
        defer { files.cleanUp() }
        let queue = try DatabaseQueue(path: files.incoming.path)
        let migrator = AppDatabase.migrations
        try migrator.migrate(queue, upTo: migrator.migrations[index])
        let device = UUID()
        let deck = UUID()
        try await queue.write { db in
            try db.execute(sql: "INSERT INTO settings (key, value) VALUES ('originDeviceID', ?)",
                           arguments: [device.uuidString])
            try db.execute(sql: """
                INSERT INTO decks (id, name, createdAt, modifiedAt, revision, originDeviceID)
                VALUES (?, 'Legacy', 10, 42, 7, ?)
                """, arguments: [deck, device])
        }
        try queue.close()
        let original = try Data(contentsOf: files.incoming)
        let store = try AppDatabase(url: files.live)
        let backup: any BackupService = store
        let report = try await backup.inspect(files.incoming)
        #expect(report.schemaVersion == index + 1)
        #expect(report.decks == 1)
        #expect(report.copies == 0)
        try await backup.restore(report)
        #expect(try Data(contentsOf: files.incoming) == original)
        let reopened = try AppDatabase(url: files.live)
        let rows = try await reopened.decks(includeDeleted: false)
        #expect(rows.first?.id == deck)
        #expect(rows.first?.sync.revision == 7)
        #expect(try snapshot(files.live)["grdb_migrations"]?.count == migrator.migrations.count)
    }

    enum Invalid: CaseIterable {
        case empty, csv, truncated, future, foreign, incomplete, brokenIndex, orphan, trigger
        case unreadableFinish, badOrigin, violatedCheck, unsupportedFinish, deletedDeck, missingEdition
        case badCandidateIDs, invalidRate, nonpositiveRate, malformedReceipt, negativeReceipt, invalidCondition
        case negativeThreshold, malformedThreshold
        case exhaustedCopy, exhaustedDeck, exhaustedSession, exhaustedEvent
        case rateAfterRetrieval, futureObservation, infiniteObservation, infiniteRetrieval
        case infiniteQuote, infiniteCopyEdit, invisibleDeckName, outOfRangeQuote, infiniteAlias, infiniteSearch
        case infiniteSession, infiniteEvent, infinitePrinting, infiniteDeckDeletion, outOfRangeReceipt
    }

    @Test(arguments: Invalid.allCases)
    func invalidImportsNeverTouchTheCurrentCollection(problem: Invalid) async throws {
        let files = try Files()
        defer { files.cleanUp() }
        try await populate(files.live)
        let store = try AppDatabase(url: files.live)
        let backup: any BackupService = store
        let before = try snapshot(files.live)
        try await populate(files.incoming)
        switch problem {
        case .empty:
            try Data().write(to: files.incoming)
        case .csv:
            try Data("quantity,card\n1,Fixture\n".utf8).write(to: files.incoming)
        case .truncated:
            let bytes = try Data(contentsOf: files.incoming)
            try bytes.prefix(bytes.count / 2).write(to: files.incoming)
        default:
            var config = Configuration()
            config.foreignKeysEnabled = false
            let queue = try DatabaseQueue(path: files.incoming.path, configuration: config)
            try await queue.write { db in
                switch problem {
                case .future: try db.execute(sql: "PRAGMA user_version = 999")
                case .foreign: try db.execute(sql: "PRAGMA application_id = 42")
                case .incomplete: try db.execute(sql: "DELETE FROM grdb_migrations WHERE identifier = 'v1-inventory'")
                case .brokenIndex: try db.execute(sql: "DROP INDEX printings_exact")
                case .orphan: try db.execute(sql: "DELETE FROM printings")
                case .missingEdition:
                    try db.execute(sql: "UPDATE printingSearches SET printingID = ?", arguments: [UUID()])
                case .violatedCheck:
                    try db.execute(sql: "PRAGMA ignore_check_constraints = ON; UPDATE copies SET revision = 0")
                case .exhaustedCopy:
                    try db.execute(sql: "UPDATE copies SET revision = ? WHERE deletedAt IS NULL", arguments: [Int64.max])
                case .exhaustedDeck:
                    try db.execute(sql: "UPDATE decks SET revision = ? WHERE deletedAt IS NULL", arguments: [Int64.max])
                case .exhaustedSession:
                    try db.execute(sql: "UPDATE scanSessions SET revision = ?", arguments: [Int64.max])
                case .exhaustedEvent:
                    try db.execute(sql: "UPDATE recognitionEvents SET revision = ?", arguments: [Int64.max])
                case .unsupportedFinish:
                    try db.execute(sql: "UPDATE copies SET finish = 'nonfoil'")
                case .deletedDeck:
                    try db.execute(sql: "UPDATE decks SET deletedAt = modifiedAt")
                case .badCandidateIDs:
                    try db.execute(sql: "UPDATE recognitionEvents SET candidates = '[1]'")
                case .invalidRate:
                    try db.execute(sql: "UPDATE exchangeRates SET rate = '1.5oops'")
                case .nonpositiveRate:
                    try db.execute(sql: "UPDATE exchangeRates SET rate = '-1'")
                case .rateAfterRetrieval:
                    try db.execute(sql: "UPDATE exchangeRates SET effectiveAt = retrievedAt + 1")
                case .futureObservation:
                    let future = Date.distantFuture.timeIntervalSinceReferenceDate
                    try db.execute(sql: "UPDATE exchangeRates SET effectiveAt = ?, retrievedAt = ?",
                                   arguments: [future, future])
                case .infiniteObservation:
                    try db.execute(sql: "UPDATE exchangeRates SET effectiveAt = ?", arguments: [-Double.infinity])
                case .infiniteRetrieval:
                    try db.execute(sql: "UPDATE exchangeRates SET retrievedAt = ?", arguments: [Double.infinity])
                case .infiniteQuote:
                    try db.execute(sql: "UPDATE prices SET retrievedAt = ?", arguments: [Double.infinity])
                case .infiniteCopyEdit:
                    try db.execute(sql: "UPDATE copies SET modifiedAt = ?", arguments: [-Double.infinity])
                case .invisibleDeckName:
                    try db.execute(sql: "UPDATE decks SET name = char(160) WHERE deletedAt IS NULL")
                case .outOfRangeQuote:
                    // Beyond the range of a signed 64-bit time interval for scheduling price changes.
                    try db.execute(sql: "UPDATE prices SET retrievedAt = ?", arguments: [1.0e20])
                case .infiniteAlias:
                    try db.execute(sql: "UPDATE catalogAliases SET cachedAt = ?", arguments: [Double.infinity])
                case .infiniteSearch:
                    try db.execute(sql: "UPDATE printingSearches SET cachedAt = ?", arguments: [-Double.infinity])
                case .infiniteSession:
                    try db.execute(sql: "UPDATE scanSessions SET endedAt = ?", arguments: [Double.infinity])
                case .infiniteEvent:
                    try db.execute(sql: "UPDATE recognitionEvents SET recordedAt = ?", arguments: [-Double.infinity])
                case .infinitePrinting:
                    try db.execute(sql: "UPDATE printings SET cachedAt = ?", arguments: [Double.infinity])
                case .infiniteDeckDeletion:
                    try db.execute(sql: "UPDATE decks SET deletedAt = ? WHERE deletedAt IS NOT NULL",
                                   arguments: [Double.infinity])
                case .outOfRangeReceipt:
                    try db.execute(sql: """
                        INSERT INTO settings (key, value) VALUES ('lastBackup', '{"createdAt":1e20,"copies":2}')
                        """)
                case .negativeThreshold:
                    try db.execute(sql: "UPDATE settings SET value = '-1' WHERE key = 'valueThreshold'")
                case .malformedThreshold:
                    try db.execute(sql: "UPDATE settings SET value = '20 AUD' WHERE key = 'valueThreshold'")
                case .invalidCondition:
                    try db.execute(sql: "UPDATE settings SET value = 'unknown' WHERE key = 'defaultCondition'")
                case .malformedReceipt:
                    try db.execute(sql: "INSERT INTO settings (key, value) VALUES ('lastBackup', 'unreadable')")
                case .negativeReceipt:
                    try db.execute(sql: """
                        INSERT INTO settings (key, value) VALUES ('lastBackup', '{"createdAt":500,"copies":-1}')
                        """)
                case .trigger:
                    try db.execute(sql: """
                        CREATE TRIGGER preventEdit BEFORE UPDATE ON copies
                        BEGIN SELECT RAISE(ABORT, 'bad import'); END
                        """)
                case .unreadableFinish: try db.execute(sql: "UPDATE printings SET finishes = '[\"unknown\"]'")
                case .badOrigin: try db.execute(sql: "UPDATE settings SET value = 'x' WHERE key = 'originDeviceID'")
                case .empty, .csv, .truncated: break
                }
            }
            try queue.close()
        }
        let original = try Data(contentsOf: files.incoming)
        await #expect(throws: (any Error).self) { try await backup.inspect(files.incoming) }
        #expect(try Data(contentsOf: files.incoming) == original)
        #expect(try snapshot(files.live) == before)
        let groups = try await store.groups(matching: .init())
        #expect(groups.reduce(0) { $0 + $1.quantity } == 2)
    }

    @Test func clockChangesDoNotBlockRetrievalTimestampsOrPrivateRollback() async throws {
        let files = try Files()
        defer { files.cleanUp() }
        let pending = files.live.appendingPathExtension("restore-pending")
        try await populate(pending)
        try await populate(files.incoming)
        let future = Date.distantFuture.timeIntervalSinceReferenceDate
        let original = try DatabaseQueue(path: pending.path)
        try await original.write { db in
            try db.execute(sql: "UPDATE exchangeRates SET effectiveAt = ?, retrievedAt = ?",
                           arguments: [future, future])
        }
        try original.close()
        let before = try snapshot(pending)
        // A clock adjustment must never prevent recovery of our own previous database.
        let store = try AppDatabase(url: files.live, exportDirectory: files.root)
        #expect(try snapshot(files.live) == before)
        // Publishing the same observation as a verified export would give the user
        // a document the app refuses to inspect on this device.
        await #expect(throws: InventoryError.invalidRecord) { try await store.createBackup() }
        let filesLeft = try FileManager.default.contentsOfDirectory(atPath: files.root.path)
        #expect(filesLeft.filter { $0.hasSuffix(".bowerkeep") } == [files.incoming.lastPathComponent])
        let receipt = try await store.lastBackup()
        #expect(receipt == nil)
        #expect(try snapshot(files.live) == before)
        let incoming = try DatabaseQueue(path: files.incoming.path)
        try await incoming.write { db in
            try db.execute(sql: "UPDATE exchangeRates SET retrievedAt = ?", arguments: [future])
            try db.execute(sql: "UPDATE prices SET retrievedAt = ?", arguments: [future])
        }
        try incoming.close()
        let expected = try snapshot(files.incoming)
        let report = try await store.inspect(files.incoming)
        try await store.restore(report)
        #expect(try snapshot(files.live) == expected)
        #expect(try snapshot(files.live.appendingPathExtension("rollback")) == before)
    }

    @Test(arguments: [BackupCheckpoint.writingRollback, .beforeInstall, .afterInstall, .afterReopen])
    func everyInterruptionPreservesTheOriginalAndItsWriter(point: BackupCheckpoint) async throws {
        let files = try Files()
        defer { files.cleanUp() }
        try await populate(files.live)
        try await populate(files.incoming)
        let store = try AppDatabase(url: files.live, backupCheckpoint: { step in
            if step == point { throw Interruption.simulated }
        })
        let backup: any BackupService = store
        let report = try await backup.inspect(files.incoming)
        let latest = try await store.createDeck(named: "Created after inspection")
        let original = try snapshot(files.live)
        await #expect(throws: Interruption.self) { try await backup.restore(report) }
        #expect(try snapshot(files.live) == original)
        let live = try await store.decks(includeDeleted: false)
        #expect(live.contains(latest))
        let writable = try await store.createDeck(named: "Still writable")
        let reopened = try AppDatabase(url: files.live)
        let saved = try await reopened.decks(includeDeleted: false)
        #expect(saved.contains(writable))
        #expect(saved.contains(latest))
    }

    @Test func interruptedBackupWriteNeverPublishesAPartialFile() async throws {
        let files = try Files()
        defer { files.cleanUp() }
        try await populate(files.live)
        let original = try snapshot(files.live)
        let store = try AppDatabase(url: files.live, exportDirectory: files.root, backupCheckpoint: { step in
            if step == .writingExport { throw Interruption.simulated }
        })
        let backup: any BackupService = store
        await #expect(throws: Interruption.self) { try await backup.createBackup() }
        #expect(try snapshot(files.live) == original)
        let filesLeft = try FileManager.default.contentsOfDirectory(atPath: files.root.path)
        #expect(filesLeft.filter { $0.hasSuffix(".bowerkeep") }.isEmpty)
    }

    @Test(arguments: [BackupCheckpoint.writingExport, .writingRollback])
    func replacingTheCommittedSnapshotCannotPublishOrRestoreAnOlderEdit(phase: BackupCheckpoint) async throws {
        let files = try Files()
        defer { files.cleanUp() }
        try await populate(files.live)
        try await populate(files.incoming)
        let earlier = try Data(contentsOf: files.live)
        let store = try AppDatabase(url: files.live, exportDirectory: files.root, backupCheckpoint: { step in
            if step == .afterInstall { throw Interruption.simulated }
            guard step == phase else { return }
            let manager = FileManager.default
            let output: URL
            if step == .writingRollback {
                output = BackupFiles(live: files.live).current
            } else {
                let documents = try manager.contentsOfDirectory(at: files.root, includingPropertiesForKeys: nil)
                output = try #require(documents.first {
                    $0.pathExtension == "bowerkeep" && $0.lastPathComponent.hasPrefix("Bowerkeep-")
                })
            }
            // Leave in-progress SQLite pages alone. At the last checkpoint the
            // writer's file descriptor and the published path can diverge.
            guard !manager.fileExists(atPath: output.path + "-journal"),
                  let size = try output.resourceValues(forKeys: [.fileSizeKey]).fileSize, size > 0 else { return }
            try earlier.write(to: output, options: .atomic)
        })
        let report = try await store.inspect(files.incoming)
        let decks = try await store.decks(includeDeleted: false)
        let deck = try #require(decks.first)
        let latest = try await store.renameDeck(deck, to: "Edited since inspection")
        let expected = try snapshot(files.live)
        if phase == .writingRollback {
            await #expect(throws: InventoryError.invalidRecord) { try await store.restore(report) }
        } else {
            await #expect(throws: InventoryError.invalidRecord) { try await store.createBackup() }
            let names = try FileManager.default.contentsOfDirectory(atPath: files.root.path)
            #expect(names.filter { $0.hasSuffix(".bowerkeep") } == [files.incoming.lastPathComponent])
            await store.discardInspection(report)
        }
        #expect(try snapshot(files.live) == expected)
        let written = try await store.createDeck(named: "Still writable")
        let reopened = try AppDatabase(url: files.live)
        let saved = try await reopened.decks(includeDeleted: false)
        #expect(saved.contains(latest) && saved.contains(written))
    }

    @Test func appRegistersItsOwnBackupDocumentType() throws {
        let info = try #require(Bundle.main.infoDictionary)
        let exports = try #require(info["UTExportedTypeDeclarations"] as? [[String: Any]])
        let exported = exports.first { $0["UTTypeIdentifier"] as? String == "au.com.leew.bowerkeep.backup" }
        let type = try #require(exported)
        let tags = try #require(type["UTTypeTagSpecification"] as? [String: Any])
        #expect(tags["public.filename-extension"] as? [String] == ["bowerkeep"])
        let documents = try #require(info["CFBundleDocumentTypes"] as? [[String: Any]])
        #expect(documents.contains {
            ($0["LSItemContentTypes"] as? [String])?.contains("au.com.leew.bowerkeep.backup") == true
        })
    }

    @Test func nextLaunchRecoversWhenInstallationWasNeverConfirmed() async throws {
        let files = try Files()
        defer { files.cleanUp() }
        let interrupted = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: interrupted) }
        try await populate(files.live)
        try await populate(files.incoming)
        let original = try snapshot(files.live)
        let store = try AppDatabase(url: files.live, backupCheckpoint: { step in
            if step == .afterInstall {
                // Freeze the files exactly as they would be left on disk if the process stopped now.
                try FileManager.default.copyItem(at: files.root, to: interrupted)
                throw Interruption.simulated
            }
        })
        let backup: any BackupService = store
        let report = try await backup.inspect(files.incoming)
        await #expect(throws: Interruption.self) { try await backup.restore(report) }
        let previouslyInterrupted = interrupted.appending(path: files.live.lastPathComponent)
        let recovered = try AppDatabase(url: previouslyInterrupted)
        #expect(try snapshot(previouslyInterrupted) == original)
        let change = try await recovered.createDeck(named: "After relaunch")
        let nextLaunch = try AppDatabase(url: previouslyInterrupted)
        let current = try await nextLaunch.decks(includeDeleted: false)
        #expect(current.contains(change))
    }

    @Test func aNewInspectionInvalidatesAnEarlierConfirmationEvenIfTheNewFileIsInvalid() async throws {
        let files = try Files()
        defer { files.cleanUp() }
        try await populate(files.incoming)
        let store = try AppDatabase(url: files.live)
        let backup: any BackupService = store
        let current = try await store.createDeck(named: "Existing")
        let earlier = try await backup.inspect(files.incoming)
        try Data("invalid".utf8).write(to: files.incoming, options: .atomic)
        await #expect(throws: (any Error).self) { try await backup.inspect(files.incoming) }
        await #expect(throws: (any Error).self) { try await backup.restore(earlier) }
        let unchanged = try await store.decks(includeDeleted: false)
        #expect(unchanged == [current])
    }

    @Test func aJournalLeftByTheUnconfirmedReplacementCannotBlockRecoveryAtLaunch() async throws {
        let files = try Files()
        defer { files.cleanUp() }
        try await populate(files.live)
        let original = try snapshot(files.live)
        // Freeze the pre-restore database in the same location used by install().
        let pending = files.live.appendingPathExtension("restore-pending")
        try FileManager.default.moveItem(at: files.live, to: pending)
        try await populate(files.live)
        // The process stopped during the replacement writer check and left an incomplete journal.
        let journal = URL(fileURLWithPath: files.live.path + "-journal")
        try Data(repeating: 0, count: 512).write(to: journal)
        let recovered = try AppDatabase(url: files.live)
        #expect(try snapshot(files.live) == original)
        #expect(!FileManager.default.fileExists(atPath: pending.path))
        #expect(!FileManager.default.fileExists(atPath: journal.path))
        let deck = try await recovered.createDeck(named: "Reopened")
        let reopened = try AppDatabase(url: files.live)
        let live = try await reopened.decks(includeDeleted: false)
        #expect(live.contains(deck))
    }

    @Test func recoveryNeverMovesAnOrdinaryJournalWithoutAVerifiedRollback() async throws {
        let files = try Files()
        defer { files.cleanUp() }
        try await populate(files.live)
        let original = try Data(contentsOf: files.live)
        let journal = URL(fileURLWithPath: files.live.path + "-journal")
        let bytes = Data(repeating: 7, count: 512)
        try bytes.write(to: journal)
        let recovery = BackupFiles(live: files.live)
        try recovery.recoverIfNeeded()
        #expect(try Data(contentsOf: journal) == bytes)
        #expect(try Data(contentsOf: files.live) == original)

        let pending = files.live.appendingPathExtension("restore-pending")
        let incomplete = Data("interrupted write".utf8)
        try incomplete.write(to: pending)
        #expect(throws: (any Error).self) { try recovery.recoverIfNeeded() }
        #expect(try Data(contentsOf: journal) == bytes)
        #expect(try Data(contentsOf: files.live) == original)
        #expect(try Data(contentsOf: pending) == incomplete)
    }

    @Test func recoveryCanResumeAfterAReplacementSidecarHasAlreadyBeenMoved() async throws {
        let files = try Files()
        defer { files.cleanUp() }
        let manager = FileManager.default
        let pending = files.live.appendingPathExtension("restore-pending")
        try await populate(pending)
        let original = try snapshot(pending)
        try await populate(files.live)
        let stage = files.live.appendingPathExtension("restore-stage")
        try manager.createDirectory(at: stage, withIntermediateDirectories: false)
        try Data(repeating: 1, count: 64).write(to: stage.appending(path: "interrupted-wal"))
        let empty = URL(fileURLWithPath: files.live.path + "-shm")
        try Data().write(to: empty)
        let recovered = try AppDatabase(url: files.live)
        #expect(try snapshot(files.live) == original)
        #expect(!manager.fileExists(atPath: empty.path))
        #expect(!manager.fileExists(atPath: stage.path))
        let copies = try await recovered.copies(of: nil, includeDeleted: false)
        #expect(copies.count == 2)
    }

    @Test func inspectionRejectsNonRegularDocumentsAndLeavesTheOriginalIntact() async throws {
        let files = try Files()
        defer { files.cleanUp() }
        let store = try AppDatabase(url: files.live, exportDirectory: files.root)
        let manager = FileManager.default
        let original = try await store.createBackup()
        let before = try Data(contentsOf: original)
        let directory = files.root.appending(path: "Folder.bowerkeep")
        try manager.createDirectory(at: directory, withIntermediateDirectories: false)
        try manager.createSymbolicLink(at: files.incoming, withDestinationURL: original)
        for url in [directory, files.incoming] {
            await #expect(throws: (any Error).self) { try await store.inspect(url) }
        }
        #expect(try Data(contentsOf: original) == before)
        let report = try await store.inspect(original)
        #expect(report.copies == 0)
    }

    @Test func aReadOnlyDocumentProducesAWritableCollectionWithoutModifyingTheSource() async throws {
        let files = try Files()
        defer { files.cleanUp() }
        try await populate(files.incoming)
        let manager = FileManager.default
        try manager.setAttributes([.posixPermissions: 0o444], ofItemAtPath: files.incoming.path)
        let original = try Data(contentsOf: files.incoming)
        let store = try AppDatabase(url: files.live)
        let backup: any BackupService = store
        let report = try await backup.inspect(files.incoming)
        try await backup.restore(report)
        let newDeck = try await store.createDeck(named: "Writable")
        let reopened = try AppDatabase(url: files.live)
        let saved = try await reopened.decks(includeDeleted: false)
        #expect(saved.contains(newDeck))
        let attributes = try manager.attributesOfItem(atPath: files.incoming.path)
        #expect((attributes[.posixPermissions] as? NSNumber)?.intValue == 0o444)
        #expect(try Data(contentsOf: files.incoming) == original)
    }

    @Test func aLegacyPrintingAcceptedByTheRepositoryDoesNotBlockRollbackCreation() async throws {
        let files = try Files()
        defer { files.cleanUp() }
        let store = try AppDatabase(url: files.live)
        _ = try await store.add(.fixture(name: " "), finish: .foil, condition: .played, to: .collection, quantity: 1)
        let before = try snapshot(files.live)
        let backup: any BackupService = store
        let file = try await backup.createBackup()
        defer { try? FileManager.default.removeItem(at: file) }
        #expect(try snapshot(file) == before)
        let report = try await backup.inspect(file)
        try await backup.restore(report)
        #expect(try snapshot(files.live) == before)
    }

    @Test(arguments: [BackupCheckpoint.beforeInstall, .afterInstall])
    func changingDataWithoutChangingCountsRollsBackTheWholeCollection(point: BackupCheckpoint) async throws {
        let files = try Files()
        defer { files.cleanUp() }
        try await populate(files.live)
        try await populate(files.incoming)
        let original = try snapshot(files.live)
        let store = try AppDatabase(url: files.live, backupCheckpoint: { step in
            guard step == point else { return }
            let file = step == .beforeInstall ? BackupFiles(live: files.live).candidate : files.live
            let altered = try DatabaseQueue(path: file.path)
            defer { try? altered.close() }
            try altered.write { db in
                try db.execute(sql: "UPDATE decks SET name = 'Changed in transit'")
            }
        })
        let backup: any BackupService = store
        let report = try await backup.inspect(files.incoming)
        await #expect(throws: InventoryError.invalidRecord) { try await backup.restore(report) }
        #expect(try snapshot(files.live) == original)
        let added = try await store.createDeck(named: "After rollback")
        let saved = try await store.decks(includeDeleted: false)
        #expect(saved.contains(added))
    }

    enum RollbackDamage: CaseIterable, Sendable { case changedDeck, truncated, removed }

    @Test(arguments: RollbackDamage.allCases)
    func aChangedRollbackStopsInstallationWhileTheOriginalWriterIsStillOpen(_ damage: RollbackDamage) async throws {
        let files = try Files()
        defer { files.cleanUp() }
        try await populate(files.live)
        try await populate(files.incoming)
        let store = try AppDatabase(url: files.live, backupCheckpoint: { step in
            // Simulate an install failure if we reached it with a damaged rollback.
            if step == .afterInstall { throw Interruption.simulated }
            guard step == .beforeInstall else { return }
            let file = BackupFiles(live: files.live).current
            switch damage {
            case .changedDeck:
                let altered = try DatabaseQueue(path: file.path)
                defer { try? altered.close() }
                try altered.write { db in
                    try db.execute(sql: "UPDATE decks SET name = 'Changed rollback' WHERE deletedAt IS NULL")
                }
            case .truncated:
                try Data("incomplete".utf8).write(to: file)
            case .removed:
                try FileManager.default.removeItem(at: file)
            }
        })
        let backup: any BackupService = store
        let inspection = try await backup.inspect(files.incoming)
        let edit = try await store.createDeck(named: "Latest edit")
        let original = try snapshot(files.live)
        await #expect(throws: InventoryError.invalidRecord) { try await backup.restore(inspection) }
        #expect(try snapshot(files.live) == original)
        #expect(!FileManager.default.fileExists(atPath: files.live.appendingPathExtension("restore-pending").path))
        let written = try await store.createDeck(named: "Still writable")
        let reopened = try AppDatabase(url: files.live)
        let another = try await reopened.createDeck(named: "After relaunch")
        let saved = try await reopened.decks(includeDeleted: false)
        #expect(saved.contains(edit))
        #expect(saved.contains(written))
        #expect(saved.contains(another))
    }

    private enum RollbackLocation: Sendable { case pending, staged }

    @Test(arguments: RollbackDamage.allCases, [true, false])
    func aDamagedPendingRollbackCannotReplaceTheLastEdits(
        _ damage: RollbackDamage, interrupt: Bool
    ) async throws {
        try await checkRollback(damage, location: .pending, interrupt: interrupt)
    }

    @Test(arguments: RollbackDamage.allCases, [true, false])
    func aDamagedStagedRollbackRecoversFromTheVerifiedPendingCopy(
        _ damage: RollbackDamage, interrupt: Bool
    ) async throws {
        try await checkRollback(damage, location: .staged, interrupt: interrupt)
    }

    private func checkRollback(
        _ damage: RollbackDamage, location: RollbackLocation, interrupt: Bool
    ) async throws {
        try await checkRecovery(interrupt: interrupt) { live in
            let pending = location == .pending
                ? live.appendingPathExtension("restore-pending")
                : BackupFiles(live: live).current
            switch damage {
            case .changedDeck:
                let changed = try DatabaseQueue(path: pending.path)
                defer { try? changed.close() }
                try changed.write { db in
                    try db.execute(sql: "UPDATE decks SET name = 'Changed rollback' WHERE deletedAt IS NULL")
                }
            case .truncated:
                try Data("incomplete".utf8).write(to: pending)
            case .removed:
                try FileManager.default.removeItem(at: pending)
            }
        }
    }

    enum RecoveryFault: CaseIterable, Sendable {
        case emptyDigest, incorrectDigest, lostDigest, stagedJournal, pendingJournal, stagedWAL, pendingSHM
    }

    @Test(arguments: RecoveryFault.allCases, [true, false])
    func redundantRollbackSurvivesASingleMetadataOrSidecarFailure(
        _ fault: RecoveryFault, interrupt: Bool
    ) async throws {
        try await checkRecovery(interrupt: interrupt) { live in
            let staged = BackupFiles(live: live).current
            let pending = live.appendingPathExtension("restore-pending")
            let digest = staged.deletingLastPathComponent().appending(path: "rollback.sha256")
            switch fault {
            case .emptyDigest: try Data().write(to: digest)
            case .incorrectDigest: try Data(repeating: 7, count: 32).write(to: digest)
            case .lostDigest: try FileManager.default.removeItem(at: digest)
            case .stagedJournal: try Data().write(to: URL(fileURLWithPath: staged.path + "-journal"))
            case .pendingJournal: try Data().write(to: URL(fileURLWithPath: pending.path + "-journal"))
            case .stagedWAL: try Data().write(to: URL(fileURLWithPath: staged.path + "-wal"))
            case .pendingSHM: try Data().write(to: URL(fileURLWithPath: pending.path + "-shm"))
            }
        }
    }

    private func checkRecovery(
        interrupt: Bool, damage: @escaping @Sendable (URL) throws -> Void
    ) async throws {
        let files = try Files()
        defer { files.cleanUp() }
        let interrupted = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: interrupted) }
        try await populate(files.live)
        try await populate(files.incoming)
        let store = try AppDatabase(url: files.live, backupCheckpoint: { step in
            guard step == .afterInstall else { return }
            try damage(files.live)
            // Independently reopen the exact state that a terminated process left on disk.
            try FileManager.default.copyItem(at: files.root, to: interrupted)
            if interrupt { throw Interruption.simulated }
        })
        let report = try await store.inspect(files.incoming)
        let edit = try await store.createDeck(named: "After inspection")
        let original = try snapshot(files.live)
        await #expect(throws: (any Error).self) { try await store.restore(report) }

        let path = interrupted.appending(path: files.live.lastPathComponent)
        let recovered = try AppDatabase(url: path)
        #expect(try snapshot(path) == original)
        _ = try await recovered.createDeck(named: "Writable after relaunch")
        // An orphaned rollback journal must not block the next legitimate restore.
        let anotherReport = try await recovered.inspect(files.incoming)
        try await recovered.restore(anotherReport)
        let imported = try snapshot(files.incoming)
        #expect(try snapshot(path) == imported)
        try #require(try snapshot(files.live) == original)
        let another = try await store.createDeck(named: "Still writable")
        let reopened = try AppDatabase(url: files.live)
        let decks = try await reopened.decks(includeDeleted: false)
        #expect(decks.contains(edit) && decks.contains(another))
    }

    @Test(arguments: [true, false])
    func recoveryCannotGuessBetweenDifferentValidSnapshotsWithoutAMatchingDigest(missing: Bool) async throws {
        let files = try Files()
        defer { files.cleanUp() }
        let rollback = BackupFiles(live: files.live)
        let staged = rollback.current
        let directory = staged.deletingLastPathComponent()
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let pending = files.live.appendingPathExtension("restore-pending")
        try await populate(files.live)
        try await populate(staged)
        try await populate(pending)
        if !missing {
            try Data(repeating: 7, count: 32).write(to: directory.appending(path: "rollback.sha256"))
        }
        let verified = try Data(contentsOf: staged)
        let alternative = try Data(contentsOf: pending)
        let live = try Data(contentsOf: files.live)
        try #require(verified != alternative)
        #expect(throws: (any Error).self) { try rollback.recoverIfNeeded() }
        #expect(try Data(contentsOf: staged) == verified)
        #expect(try Data(contentsOf: pending) == alternative)
        #expect(try Data(contentsOf: files.live) == live)
    }

    @Test func discardedInspectionsDeleteTheirPrivateCopyAndCannotBeConfirmed() async throws {
        let files = try Files()
        defer { files.cleanUp() }
        try await populate(files.incoming)
        let store = try AppDatabase(url: files.live)
        let backup: any BackupService = store
        let original = try snapshot(files.live)
        let report = try await backup.inspect(files.incoming)
        let candidate = BackupFiles(live: files.live).candidate
        #expect(FileManager.default.fileExists(atPath: candidate.path))
        await backup.discardInspection(report)
        #expect(!FileManager.default.fileExists(atPath: candidate.path))
        await #expect(throws: (any Error).self) { try await backup.restore(report) }
        #expect(try snapshot(files.live) == original)
    }
}

extension BackupTests {
    @Test func aBackupFromScanPreservesUndoAndReviewDecisionsThroughTheSharedWriter() async throws {
        let files = try Files()
        defer { files.cleanUp() }
        let store = try AppDatabase(url: files.live, exportDirectory: files.root)
        let catalog = SessionCatalog()
        let services = AppServices(
            database: store, cards: CatalogStub(), rates: CatalogStub(), isExpensive: { true }, catalog: catalog
        )
        let matched = try await services.catalog.exact(setCode: "TST", collectorNumber: "42")
        let card = try #require(matched.printings.first)
        #expect(card.id == catalog.river.id)
        let repository = services.repository
        let deck = try await repository.createDeck(named: "Morning mist")
        let session = ScanContext(id: UUID(), destination: .deck(deck.id), condition: .played, startedAt: .now)
        func decision(_ id: UUID, reviewed: Bool = false) -> ScanRecord {
            ScanRecord(
                id: id, recordedAt: .now, confidence: 0.96, candidates: [card.id],
                latencyMilliseconds: 52, reviewed: reviewed, resolvingDeferred: reviewed
            )
        }
        let cancelled = try await repository.fileScan(card, finish: .nonfoil, record: decision(UUID()), in: session)
        try await repository.undoScan(cancelled, in: session.id)
        let pending = UUID()
        try await repository.deferScan(decision(pending), in: session)
        try await repository.deferScan(decision(UUID()), in: session)
        try await repository.endScan(session.id, at: .now)
        let reviewed = try await repository.fileScan(
            card, finish: .nonfoil, record: decision(pending, reviewed: true), in: session
        )

        let before = try snapshot(files.live)
        #expect(before["scanSessions"]?.count == 1)
        #expect(before["recognitionEvents"]?.count == 3)
        let url = try await services.backup.createBackup()
        try await repository.deleteDeck(deck.id)
        let inspection = try await services.backup.inspect(url)
        #expect(inspection.copies == 1)
        #expect(inspection.decks == 1)
        try await services.backup.restore(inspection)
        #expect(try snapshot(files.live) == before)
        let restored = try await repository.copies(of: card.id, includeDeleted: true)
        #expect(restored.filter { $0.sync.deletedAt != nil }.map(\.id) == [cancelled.id])
        #expect(restored.filter { $0.sync.deletedAt == nil } == [reviewed])
        #expect(reviewed.id == pending)
        #expect(reviewed.location == .deck(deck.id))
        let moved = try await repository.update(reviewed.id, .move(.collection))
        #expect(moved.id == reviewed.id)
        #expect(moved.location == .collection)
    }
}

private actor SuspendedBackupResponse: HTTPTransport {
    private let started = AsyncStream<Void>.makeStream()
    private let released = AsyncStream<Void>.makeStream()
    private let response: HTTPResponse
    private let next: HTTPResponse
    private var requested = false

    init(_ response: HTTPResponse, next: HTTPResponse) {
        self.response = response
        self.next = next
    }

    func send(_ request: URLRequest) async throws -> HTTPResponse {
        if requested { return next }
        requested = true
        started.continuation.finish()
        for await _ in released.stream {}
        return response
    }

    func waitUntilRequested() async {
        for await _ in started.stream {}
    }

    func resume() { released.continuation.finish() }

    func unblock() {
        started.continuation.finish()
        resume()
    }
}

extension BackupTests {
    @Test(arguments: ["exact", "fuzzy", "editions", "batch", "price", "rate"])
    func responsesRequestedBeforeRestoreCannotChangeTheReplacement(operation: String) async throws {
        let files = try Files()
        defer { files.cleanUp() }
        let store = try AppDatabase(url: files.live, exportDirectory: files.root)
        let original = try await store.createBackup()
        let expected = try snapshot(original)
        let date = Date(timeIntervalSince1970: 1_704_196_800)
        let id = UUID()
        let json = CatalogStub.card(id)
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        let card = try decoder.decode(ScryfallCard.self, from: Data(json.utf8)).printing()
        let rate = CatalogStub.reply(#"{"date":"2024-01-02","base":"USD","quote":"AUD","rate":1.5}"#)
        let response: HTTPResponse
        switch operation {
        case "rate": response = rate
        case "exact", "fuzzy": response = CatalogStub.reply(json)
        case "editions":
            response = CatalogStub.reply(#"{"object":"list","has_more":false,"total_cards":1,"data":[\#(json)]}"#)
        default: response = CatalogStub.list([json])
        }
        let held = SuspendedBackupResponse(response, next: CatalogStub.reply(json))
        let rateTransport: any HTTPTransport = operation == "rate" ? held : CatalogStub([rate])
        let services = AppServices(
            database: store, cards: held, rates: rateTransport,
            isExpensive: { false }, now: { date }
        )
        if operation == "price" || operation == "rate" {
            _ = try await store.add(card, finish: .foil, condition: .played, to: .collection, quantity: 1)
            if operation == "rate" {
                let quote = PriceRecord(printingID: id, finish: .foil, usdMinorUnits: 500,
                                        retrievedAt: date, source: "Fixture")
                try await store.cachePrintings([card], alias: nil, at: date, prices: [quote])
            }
        }
        let report = try await store.inspect(original)
        let watchdog = Task {
            try await Task.sleep(for: .seconds(15))
            Issue.record("Timed out waiting for the scripted response")
            await held.unblock()
        }
        defer { watchdog.cancel() }
        let pending = Task {
            switch operation {
            case "exact": _ = try? await services.catalog.exact(setCode: "TST", collectorNumber: "42a")
            case "fuzzy": _ = try? await services.catalog.fuzzy(name: "Dawn and Dusk")
            case "editions": _ = try? await services.catalog.allPrintings(of: card)
            case "batch": _ = try? await services.catalog.batch(ids: [id])
            default: _ = try? await services.valuation.refresh(.manual)
            }
        }
        await held.waitUntilRequested()
        try await store.restore(report)
        await held.resume()
        await pending.value
        #expect(try snapshot(files.live) == expected)
        // The shared services can still fetch results requested after replacement.
        _ = try await services.catalog.exact(setCode: "TST", collectorNumber: "42a")
        let saved = try await store.cachedPrintings(for: .ids([id]))
        #expect(saved.map(\.printing.id) == [id])
    }
}

extension BackupTests {
    @Test(arguments: ["copies", "decks"])
    func anEditNearTheRevisionLimitCannotBreakTheNextBackup(table: String) async throws {
        let files = try Files()
        defer { files.cleanUp() }
        let store = try AppDatabase(url: files.live, exportDirectory: files.root)
        let deck = try await store.createDeck(named: "Evening")
        let copies = try await store.add(.fixture(), finish: .foil, condition: .nearMint, to: .deck(deck.id), quantity: 2)
        let first = try #require(copies.first)
        let file = try await store.createBackup()
        let queue = try DatabaseQueue(path: file.path)
        try await queue.write { db in
            if table == "copies" {
                try db.execute(sql: "UPDATE copies SET revision = ? WHERE id = ?", arguments: [Int64.max - 2, first.id])
            } else {
                try db.execute(sql: "UPDATE decks SET revision = ? WHERE id = ?", arguments: [Int64.max - 1, deck.id])
            }
        }
        try queue.close()
        let incoming = try await store.inspect(file)
        try await store.restore(incoming)
        let edited = try await store.update(first.id, .edit(finish: .foil, condition: .played))
        let before = try snapshot(files.live)
        if table == "copies" {
            #expect(edited.sync.revision == Int64.max - 1)
            await #expect(throws: (any Error).self) { _ = try await store.update(first.id, .delete) }
        }
        if table == "decks" {
            let decks = try await store.decks(includeDeleted: false)
            let current = try #require(decks.first { $0.id == deck.id })
            await #expect(throws: (any Error).self) { _ = try await store.renameDeck(current, to: "Dawn") }
            #expect(try snapshot(files.live) == before)
        }
        // Deleting a deck moves its copies and then tombstones the deck. Both steps must roll back.
        await #expect(throws: (any Error).self) { try await store.deleteDeck(deck.id) }
        #expect(try snapshot(files.live) == before)
        let next = try await store.createBackup()
        #expect(try snapshot(next) == before)
        _ = try await store.createDeck(named: "Later")
        let replacement = try await store.inspect(next)
        try await store.restore(replacement)
        #expect(try snapshot(files.live) == before)
    }

    @Test func scanHistoryCannotOverflowAndInvalidateTheRollbackSnapshot() async throws {
        let files = try Files()
        defer { files.cleanUp() }
        let store = try AppDatabase(url: files.live, exportDirectory: files.root)
        let card = SessionCatalog().river
        let session = ScanContext(id: UUID(), destination: .collection, condition: .nearMint, startedAt: .now)
        let record = ScanRecord(
            id: UUID(), recordedAt: .now, confidence: 0.95, candidates: [card.id],
            latencyMilliseconds: 38, reviewed: false, resolvingDeferred: false
        )
        let copy = try await store.fileScan(card, finish: .nonfoil, record: record, in: session)
        let file = try await store.createBackup()
        let queue = try DatabaseQueue(path: file.path)
        try await queue.write { db in
            try db.execute(sql: "UPDATE scanSessions SET revision = ?", arguments: [Int64.max - 1])
            try db.execute(sql: "UPDATE recognitionEvents SET revision = ?", arguments: [Int64.max - 1])
        }
        try queue.close()
        let incoming = try await store.inspect(file)
        try await store.restore(incoming)
        let before = try snapshot(files.live)
        await #expect(throws: (any Error).self) { try await store.undoScan(copy, in: session.id) }
        await #expect(throws: (any Error).self) { try await store.endScan(session.id, at: .now) }
        #expect(try snapshot(files.live) == before)
        let next = try await store.createBackup()
        #expect(try snapshot(next) == before)
    }

    @Test func ordinarySimulatedScanningCanRestoreAUserSelectedDocument() async throws {
        let services = try await ExampleCollection.open(arguments: [])
        let repository = services.repository
        let card = CardPrinting.fixture()
        let original = try await repository.add(card, finish: .foil, condition: .played, to: .collection, quantity: 1)
        let file = try await services.backup.createBackup()
        defer { try? FileManager.default.removeItem(at: file) }
        _ = try await repository.add(card, finish: .foil, condition: .nearMint, to: .collection, quantity: 2)
        let inspection = try await services.backup.inspect(file)
        #expect(inspection.copies == 1)
        _ = try await services.backup.finishSharing(file, completed: false)
        try await services.backup.restore(inspection)
        let restored = try await repository.copies(of: card.id, includeDeleted: true)
        #expect(restored == original)
    }
}
