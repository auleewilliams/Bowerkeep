import Foundation
import SwiftUI
import Testing
@testable import Bowerkeep

@MainActor
struct BackupModelTests {
    private struct Folder {
        let url = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        var live: URL { url.appending(path: "library.sqlite") }

        init() throws {
            try FileManager.default.createDirectory(at: url, withIntermediateDirectories: false)
        }

        func remove() {
            try? FileManager.default.removeItem(at: url)
        }
    }

    @Test func onlyACompletedShareRecordsTheVerifiedSnapshotAndRemovesItsOwnFile() async throws {
        let folder = try Folder()
        defer { folder.remove() }
        let store = try AppDatabase(url: folder.live, exportDirectory: folder.url)
        let model = BackupModel(service: store)
        let card = CardPrinting.fixture()
        _ = try await store.add(card, finish: .foil, condition: .played, to: .collection, quantity: 2)
        await model.load()
        #expect(model.lastBackup == nil)
        await model.create()
        let first = try #require(model.exportURL)
        #expect(FileManager.default.fileExists(atPath: first.path))
        #expect(model.lastBackup == nil)
        await model.finishSharing(first, completed: false)
        #expect(!FileManager.default.fileExists(atPath: first.path))
        #expect(model.exportURL == nil)
        #expect(model.lastBackup == nil)

        let before = Date.now
        await model.create()
        let second = try #require(model.exportURL)
        let after = Date.now
        _ = try await store.add(card, finish: .foil, condition: .played, to: .collection, quantity: 3)
        await model.finishSharing(first, completed: true)
        await model.finishSharing(folder.live, completed: true)
        #expect(model.exportURL == second)
        #expect(model.lastBackup == nil)
        #expect(FileManager.default.fileExists(atPath: second.path))
        #expect(FileManager.default.fileExists(atPath: folder.live.path))
        await model.finishSharing(second, completed: true)
        #expect(!FileManager.default.fileExists(atPath: second.path))
        let receipt = try #require(model.lastBackup)
        #expect(receipt.copies == 2)
        #expect((before...after).contains(receipt.createdAt))
        let reopened = BackupModel(service: try AppDatabase(url: folder.live))
        await reopened.load()
        #expect(reopened.lastBackup == receipt)
        let copies = try await store.copies(of: nil, includeDeleted: false)
        #expect(copies.count == 5)
    }

    @Test func restoreRequiresTheLatestExplicitConfirmationAndCannotRunTwice() async throws {
        let folder = try Folder()
        defer { folder.remove() }
        let store = try AppDatabase(url: folder.live, exportDirectory: folder.url)
        let model = BackupModel(service: store)
        let original = try await store.createDeck(named: "Moss")
        _ = try await store.add(.fixture(), finish: .foil, condition: .played, to: .deck(original.id), quantity: 2)
        let file = try await store.createBackup()
        let later = try await store.createDeck(named: "After snapshot")
        await model.inspect(file)
        let cancelled = try #require(model.inspection)
        #expect(cancelled.schemaVersion == AppDatabase.migrations.migrations.count)
        #expect(cancelled.copies == 2)
        #expect(cancelled.decks == 1)
        let unchanged = try await store.decks(includeDeleted: false)
        #expect(unchanged.contains(later))
        await model.cancel(cancelled)
        #expect(model.inspection == nil)
        let candidate = BackupFiles(live: folder.live).candidate
        #expect(!FileManager.default.fileExists(atPath: candidate.path))
        let cancelledResult = await model.confirm(cancelled)
        #expect(!cancelledResult)

        await model.inspect(file)
        let stale = try #require(model.inspection)
        await model.inspect(file)
        let latest = try #require(model.inspection)
        #expect(latest.id != stale.id)
        await model.cancel(stale)
        let staleResult = await model.confirm(stale)
        #expect(!staleResult)
        #expect(model.inspection == latest)
        let current = try await store.decks(includeDeleted: false)
        #expect(current.contains(later))
        let restored = await model.confirm(latest)
        #expect(restored)
        #expect(model.inspection == nil)
        #expect(model.notice == .restored)
        let saved = try await store.decks(includeDeleted: false)
        #expect(saved == [original])
        let latestDeck = try await store.createDeck(named: "After import")
        let replayed = await model.confirm(latest)
        #expect(!replayed)
        let final = try await store.decks(includeDeleted: false)
        #expect(final.contains(latestDeck))
    }

    @Test func restoreKeepsActionsLockedUntilReplacementScreensHaveLoaded() async throws {
        let folder = try Folder()
        defer { folder.remove() }
        let store = try AppDatabase(url: folder.live, exportDirectory: folder.url)
        let service = AppServices(database: store, cards: CatalogStub(), rates: CatalogStub())
        let scan = ScanSessionModel(
            repository: store, recognizer: PrintingResolver(catalog: SessionCatalog()), valuation: service.valuation
        )
        let model = BackupModel(service: store)
        try await store.setValueThreshold(1_235)
        let original = try await store.createBackup()
        try await store.setValueThreshold(2_000)
        await model.inspect(original)
        let report = try #require(model.inspection)
        var rebuilt = false
        let actions = BackupActions(model: model, scan: scan, document: .constant(nil)) {
            #expect(model.busy)
            #expect(model.notice != .restored)
            let settings = SettingsModel(preferences: store)
            try? await settings.loadThreshold()
            #expect(settings.threshold == 1_235)
            await model.create()
            #expect(model.exportURL == nil)
            rebuilt = true
        }
        await actions.restore(report)
        #expect(rebuilt && !model.busy)
        #expect(model.notice == .restored)
    }

    @Test func badDocumentsAndFailedInstallationNeverReportSuccessOrRemoveEdits() async throws {
        enum Interruption: Error { case simulated }
        let folder = try Folder()
        defer { folder.remove() }
        let store = try AppDatabase(url: folder.live, exportDirectory: folder.url, backupCheckpoint: { point in
            if point == .afterInstall { throw Interruption.simulated }
        })
        let model = BackupModel(service: store)
        let file = try await store.createBackup()
        let later = try await store.createDeck(named: "Still here")
        let invalid = folder.url.appending(path: "invalid.bowerkeep")
        try Data("not a database".utf8).write(to: invalid)
        await model.inspect(invalid)
        #expect(model.inspection == nil)
        #expect(model.notice == .invalidBackup)
        #expect(!FileManager.default.fileExists(atPath: BackupFiles(live: folder.live).candidate.path))
        await model.inspect(file)
        let report = try #require(model.inspection)
        #expect(model.notice == nil)
        let success = await model.confirm(report)
        #expect(!success)
        #expect(model.inspection == nil)
        #expect(model.notice == .restoreFailed)
        #expect(!model.busy)
        let latest = try await store.createDeck(named: "Still writable")
        let saved = try await store.decks(includeDeleted: false)
        #expect(saved.contains(later))
        #expect(saved.contains(latest))
    }

    @Test func cancellationKeepsTheLastCompletedReceiptAndRestoreReloadsTheImportedState() async throws {
        let folder = try Folder()
        defer { folder.remove() }
        let store = try AppDatabase(url: folder.live, exportDirectory: folder.url)
        let model = BackupModel(service: store)
        await model.create()
        let first = try #require(model.exportURL)
        let saved = folder.url.appending(path: "saved.bowerkeep")
        try FileManager.default.copyItem(at: first, to: saved)
        await model.finishSharing(first, completed: true)
        let receipt = try #require(model.lastBackup)
        #expect(receipt.copies == 0)
        _ = try await store.add(.fixture(), finish: .foil, condition: .played, to: .collection, quantity: 2)
        await model.create()
        let second = try #require(model.exportURL)
        await model.finishSharing(second, completed: false)
        #expect(model.lastBackup == receipt)
        #expect(FileManager.default.fileExists(atPath: saved.path))
        // Even a valid SQLite backup is ineligible when selected as a CSV.
        let csv = folder.url.appending(path: "collection.csv")
        try FileManager.default.copyItem(at: saved, to: csv)
        await model.inspect(csv)
        #expect(model.inspection == nil)
        #expect(model.notice == .invalidBackup)
        #expect(model.lastBackup == receipt)
        let before = try await store.copies(of: nil, includeDeleted: false)
        #expect(before.count == 2)
        await model.inspect(saved)
        let report = try #require(model.inspection)
        #expect(report.copies == 0)
        let restored = await model.confirm(report)
        #expect(restored)
        #expect(model.lastBackup == nil)
        #expect(model.notice == .restored)
        let after = try await store.copies(of: nil, includeDeleted: false)
        #expect(after.isEmpty)
        #expect(FileManager.default.fileExists(atPath: saved.path))
        #expect(FileManager.default.fileExists(atPath: csv.path))
    }

    @Test func overlappingSharesTrackTheirOwnFilesAndReceipt() async throws {
        let folder = try Folder()
        defer { folder.remove() }
        let store = try AppDatabase(url: folder.live, exportDirectory: folder.url)
        let first = BackupModel(service: store)
        let second = BackupModel(service: store)
        await first.create()
        let firstURL = try #require(first.exportURL)
        _ = try await store.add(.fixture(), finish: .foil, condition: .played, to: .collection, quantity: 2)
        await second.create()
        let secondURL = try #require(second.exportURL)
        #expect(firstURL != secondURL)
        await first.finishSharing(firstURL, completed: true)
        #expect(!FileManager.default.fileExists(atPath: firstURL.path))
        #expect(FileManager.default.fileExists(atPath: secondURL.path))
        #expect(first.lastBackup?.copies == 0)
        await second.finishSharing(secondURL, completed: false)
        #expect(!FileManager.default.fileExists(atPath: secondURL.path))
        let saved = try await store.lastBackup()
        #expect(saved?.copies == 0)
        #expect(saved == first.lastBackup)
    }

    @Test func restoringInvalidatesPendingSharesAndDoesNotRemoveTheSelectedDocument() async throws {
        let folder = try Folder()
        defer { folder.remove() }
        let store = try AppDatabase(url: folder.live, exportDirectory: folder.url)
        let selected = try await store.createBackup()
        let original = try Data(contentsOf: selected)
        _ = try await store.add(.fixture(), finish: .foil, condition: .played, to: .collection, quantity: 2)
        let sharing = BackupModel(service: store)
        await sharing.create()
        let temporary = try #require(sharing.exportURL)
        let restoring = BackupModel(service: store)
        await restoring.inspect(selected)
        let report = try #require(restoring.inspection)
        let success = await restoring.confirm(report)
        #expect(success)
        await sharing.finishSharing(temporary, completed: true)
        #expect(!FileManager.default.fileExists(atPath: temporary.path))
        #expect(try Data(contentsOf: selected) == original)
        let saved = try await store.lastBackup()
        #expect(saved == nil)
        let copies = try await store.copies(of: nil, includeDeleted: false)
        #expect(copies.isEmpty)
    }

    @Test func restoreBlocksLateScanWritesAndRetiresOnlyTheReplacedSession() async throws {
        let folder = try Folder()
        defer { folder.remove() }
        let store = try AppDatabase(url: folder.live, exportDirectory: folder.url)
        let catalog = SessionCatalog()
        let services = AppServices(database: store, cards: CatalogStub(), rates: CatalogStub(), isExpensive: { true })
        let scan = ScanSessionModel(
            repository: store, recognizer: PrintingResolver(catalog: catalog), valuation: services.valuation
        )
        let backup = BackupModel(service: store)
        await scan.prepare()
        await scan.selectManually(catalog.river)
        let snapshot = try await store.createBackup()
        await scan.selectManually(catalog.river)
        #expect(scan.count == 2 && scan.canUndo)
        let interrupted = await scan.replacingCollection {
            #expect(!scan.canScan && !scan.canUndo)
            await scan.selectManually(catalog.river)
            await scan.undo()
            return false
        }
        #expect(!interrupted && scan.count == 2 && scan.canUndo)
        await backup.inspect(snapshot)
        let report = try #require(backup.inspection)
        let restored = await scan.replacingCollection { await backup.confirm(report) }
        #expect(restored)
        #expect(!scan.canScan && !scan.canUndo)
        await scan.prepare()
        await scan.selectManually(catalog.river)
        await scan.undo()
        let copies = try await store.copies(of: nil, includeDeleted: true)
        #expect(copies.count == 1 && copies.first?.sync.deletedAt == nil)
        let fresh = ScanSessionModel(
            repository: store, recognizer: PrintingResolver(catalog: catalog), valuation: services.valuation
        )
        await fresh.prepare()
        #expect(fresh.count == 0 && !fresh.canUndo && fresh.canScan)
        await fresh.selectManually(catalog.river)
        let after = try await store.copies(of: nil, includeDeleted: false)
        #expect(after.count == 2)
    }

    @Test func restoringPausesInventoryEditsAndFailureAllowsThemAgain() async throws {
        let store = try AppDatabase()
        let services = AppServices(database: store, cards: CatalogStub(), rates: CatalogStub())
        let scan = ScanSessionModel(
            repository: store, recognizer: PrintingResolver(catalog: SessionCatalog()), valuation: services.valuation
        )
        let collection = CollectionModel(repository: store, edits: scan.edits)
        let decks = DeckModel(repository: store, edits: scan.edits)
        let settings = SettingsModel(preferences: store, edits: scan.edits)
        let card = CardPrinting.fixture()
        let copies = try await collection.add(card, finish: .foil, condition: .played, to: .collection, quantity: 1)
        let copy = try #require(copies.first)
        let failed = await scan.replacingCollection {
            await #expect(throws: CancellationError.self) { try await collection.delete(copy) }
            await #expect(throws: CancellationError.self) { _ = try await decks.create("Blocked") }
            await #expect(throws: CancellationError.self) { try await settings.setDefaultCondition(.damaged) }
            await #expect(throws: CancellationError.self) { try await settings.saveThreshold("88.88") }
            return false
        }
        #expect(!failed && scan.canReplaceCollection)
        let retained = try await store.copies(of: card.id, includeDeleted: false)
        let destinations = try await store.decks(includeDeleted: false)
        let condition = try await store.defaultCondition()
        try #require(retained == [copy] && destinations.isEmpty && condition == .nearMint)
        let preservedThreshold = try await store.valueThreshold()
        #expect(preservedThreshold == ValueThreshold.defaultCents)
        try await settings.saveThreshold("13.50")
        let editedThreshold = try await store.valueThreshold()
        #expect(editedThreshold == 1_350)
        try await settings.setDefaultCondition(.played)
        let deck = try await decks.create("After failure")
        let moved = try await collection.move(copy, to: .deck(deck.id))
        #expect(moved.location == .deck(deck.id))
        #expect(try await store.defaultCondition() == .played)
    }

    @Test func oldEditsCannotChangeAnImportedCollectionWithIdenticalIDsAndRevisions() async throws {
        let folder = try Folder()
        defer { folder.remove() }
        let store = try AppDatabase(url: folder.live, exportDirectory: folder.url)
        let services = AppServices(database: store, cards: CatalogStub(), rates: CatalogStub())
        let scan = ScanSessionModel(
            repository: store, recognizer: PrintingResolver(catalog: SessionCatalog()), valuation: services.valuation
        )
        let collection = CollectionModel(repository: store, edits: scan.edits)
        let decks = DeckModel(repository: store, edits: scan.edits)
        let settings = SettingsModel(preferences: store, edits: scan.edits)
        let deck = try await decks.create("Winter")
        let card = CardPrinting.fixture()
        let copies = try await collection.add(card, finish: .foil, condition: .played, to: .collection, quantity: 1)
        let original = try #require(copies.first)
        let moved = try await collection.move(original, to: .deck(deck.id))
        try #require(collection.canUndoMove(for: moved))

        try await settings.setDefaultCondition(.played)
        try await settings.saveThreshold("13.50")
        let backup = BackupModel(service: store)
        await backup.inspect(try await store.createBackup())
        let report = try #require(backup.inspection)
        let restored = await scan.replacingCollection { await backup.confirm(report) }
        try #require(restored)
        #expect(!collection.canUndoMove && !collection.canUndoMove(for: moved))
        await #expect(throws: CancellationError.self) { _ = try await collection.undoMove() }
        await #expect(throws: CancellationError.self) { _ = try await decks.rename(deck, to: "Late edit") }
        await #expect(throws: CancellationError.self) { try await settings.setDefaultCondition(.nearMint) }
        await #expect(throws: CancellationError.self) { try await settings.saveThreshold("99.99") }
        let threshold = try await store.valueThreshold()
        #expect(threshold == 1_350)
        let retained = try await store.copies(of: card.id, includeDeleted: false)
        let locations = try await store.decks(includeDeleted: false)
        let condition = try await store.defaultCondition()
        #expect(retained == [moved])
        #expect(locations == [deck])
        #expect(condition == .played)
        let fresh = CollectionModel(repository: store)
        let returned = try await fresh.move(moved, to: .collection)
        #expect(returned.id == original.id && returned.location == .collection)
    }

    @Test func aRetiredScannerCannotAuthorizeDeletingAnUnrelatedRestoredDeck() async throws {
        let folder = try Folder()
        defer { folder.remove() }
        let store = try AppDatabase(url: folder.live, exportDirectory: folder.url)
        let services = AppServices(database: store, cards: CatalogStub(), rates: CatalogStub())
        let session = ScanSessionModel(
            repository: store, recognizer: PrintingResolver(catalog: SessionCatalog()), valuation: services.valuation
        )
        let decks = DeckModel(repository: store)
        let deck = try await decks.create("Reed bank")
        await session.prepare()
        #expect(session.destination == .collection)
        let backup = BackupModel(service: store)
        let snapshot = try await store.createBackup()
        await backup.inspect(snapshot)
        let report = try #require(backup.inspection)
        let replaced = await session.replacingCollection { await backup.confirm(report) }
        try #require(replaced)
        // An older callback can have the exact same deck ID and revision as the imported file.
        await #expect(throws: DeckError.pendingScan) { try await decks.delete(deck, scan: session) }
        let remaining = try await store.decks(includeDeleted: false)
        #expect(remaining == [deck])
    }

    @Test func openingADocumentBeforeSettingsLoadsKeepsTheReceiptAfterCancellation() async throws {
        let folder = try Folder()
        defer { folder.remove() }
        let store = try AppDatabase(url: folder.live, exportDirectory: folder.url)
        let previous = try await store.createBackup()
        let receipt = try await store.finishSharing(previous, completed: true)
        #expect(receipt != nil)
        let file = try await store.createBackup()
        let model = BackupModel(service: store)
        await model.inspect(file)
        let details = try #require(model.inspection)
        await model.cancel(details)
        #expect(model.lastBackup == receipt)
    }

    @Test func lateActivityCallbacksCannotCancelOrRecordADifferentShare() async throws {
        let folder = try Folder()
        defer { folder.remove() }
        let store = try AppDatabase(url: folder.live, exportDirectory: folder.url)
        let model = BackupModel(service: store)
        await model.create()
        let old = try #require(model.exportURL)
        await model.finishSharing(old, completed: false)
        await model.create()
        let current = try #require(model.exportURL)
        await model.finishSharing(old, completed: true)
        #expect(model.exportURL == current && model.lastBackup == nil)
        #expect(FileManager.default.fileExists(atPath: current.path))
        await model.finishSharing(current, completed: true)
        let receipt = try #require(model.lastBackup)
        await model.finishSharing(current, completed: false)
        #expect(model.exportURL == nil && model.lastBackup == receipt)
        let saved = try await store.lastBackup()
        #expect(saved == receipt)
    }

    @Test(arguments: [false, true])
    func aSecondAcceptedDocumentWhileInspectingAlwaysGetsANewReview(sameURL: Bool) async throws {
        let folder = try Folder()
        defer { folder.remove() }
        let first = folder.url.appending(path: "First.bowerkeep")
        let second = sameURL ? first : folder.url.appending(path: "Second.bowerkeep")
        let service = HeldInspection()
        let model = BackupModel(service: service)
        let initial = Task { await model.inspect(first) }
        await service.waitUntilStarted()
        await model.inspect(second)
        await service.resume()
        await initial.value
        let received = await service.documents
        #expect(received == [first, second])
        let removed = await service.removed
        #expect(removed.map(\.copies) == [1])
        #expect(model.inspection?.copies == 2 && !model.busy)
    }

    @Test func aPendingFinishOrDeferredReadingCannotBeSilentlyDiscardedByRestore() async throws {
        let store = try AppDatabase()
        let catalog = SessionCatalog()
        let services = AppServices(database: store, cards: CatalogStub(), rates: CatalogStub(), isExpensive: { true })
        let scan = ScanSessionModel(
            repository: store, recognizer: PrintingResolver(catalog: catalog), valuation: services.valuation
        )
        await scan.prepare()
        await scan.selectManually(catalog.glade)
        #expect(scan.needsChoice)
        let first = await scan.replacingCollection {
            Issue.record("Pending finish must keep its session")
            return true
        }
        #expect(!first && scan.finishPrinting == catalog.glade)
        await scan.deferChoice()
        let second = await scan.replacingCollection {
            Issue.record("Deferred decision must keep its session")
            return true
        }
        #expect(!second && scan.unresolvedCount == 1)
        await scan.end()
        scan.reviewNext()
        await scan.chooseFinish(.foil)
        #expect(scan.unresolvedCount == 0 && scan.count == 1)
    }
}

private actor HeldInspection: BackupService {
    private let started = AsyncStream<Void>.makeStream()
    private let released = AsyncStream<Void>.makeStream()
    private(set) var documents: [URL] = []
    private(set) var removed: [BackupInspection] = []

    func waitUntilStarted() async { for await _ in started.stream {} }
    func resume() { released.continuation.finish() }

    func inspect(_ url: URL) async throws -> BackupInspection {
        documents.append(url)
        if documents.count == 1 {
            started.continuation.finish()
            for await _ in released.stream {}
        }
        return BackupInspection(id: UUID(), schemaVersion: 1, copies: documents.count, decks: 0)
    }

    func discardInspection(_ inspection: BackupInspection) { removed.append(inspection) }
    func createBackup() throws -> URL { throw InventoryError.invalidRecord }
    func finishSharing(_ url: URL, completed: Bool) -> BackupReceipt? { nil }
    func lastBackup() -> BackupReceipt? { nil }
    func restore(_ inspection: BackupInspection) throws { throw InventoryError.invalidRecord }
}
