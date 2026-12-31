import Foundation
import GRDB
import Testing
@testable import Bowerkeep

@Suite(.timeLimit(.minutes(2)))
@MainActor
struct DeckModelTests {
    @Test func availableSearchTracksEachMatchingCopyAndItsCurrentLocation() async throws {
        let store = try AppDatabase()
        let deck = try await store.createDeck(named: "Sunset")
        let printing = CardPrinting.fixture(name: "Héron’s Flight", setCode: "WNT", number: "02a")
        let copies = try await store.add(printing, finish: .foil, condition: .played, to: .collection, quantity: 2)
        _ = try await store.add(.fixture(), finish: .nonfoil, condition: .nearMint, to: .collection, quantity: 1)
        let model = DeckModel(repository: store)
        await model.reload()
        let matches = model.available(matching: "heron's flight")
        #expect(Set(matches.map(\.id)) == Set(copies.map(\.id)))
        #expect(model.available(matching: "  wnt · 02A · en  ").map(\.id) == matches.map(\.id))
        #expect(model.available(matching: "\n  ").map(\.id) == model.available.map(\.id))
        let chosen = try #require(matches.first)
        try await model.move(chosen, to: .deck(deck.id))
        #expect(model.available(matching: "HÉRON’S").map(\.id) == Array(matches.dropFirst()).map(\.id))
        #expect(model.deck(deck.id)?.cards.map(\.id) == [chosen.id])
    }

    private func basic(_ name: String, type: String = "Basic Land — Island") -> CardPrinting {
        CardPrinting(
            id: UUID(), oracleID: UUID(), name: name, setCode: "TST", setName: "Example",
            collectorNumber: "9", language: "en", typeLine: type, finishes: [.nonfoil], imageURL: nil
        )
    }

    @Test func namesPreserveIdentityAndRejectEmptyOrStaleEdits() async throws {
        let store = try AppDatabase()
        let model = DeckModel(repository: store)
        await model.reload()
        #expect(model.hasSnapshot && model.decks.isEmpty)
        await #expect(throws: InventoryError.invalidDeckName) { try await model.create(" \n ") }
        let first = try await model.create("  Summer rain  ")
        #expect(first.name == "Summer rain")
        let second = try await model.create(first.name)
        let names = Set(model.decks.map(\.label))
        #expect(names == ["Summer rain (deck 1)", "Summer rain (deck 2)"])
        await #expect(throws: InventoryError.invalidDeckName) { try await model.rename(first, to: "\t") }
        let renamed = try await model.rename(first, to: " Mist on the hill\n")
        #expect(renamed.id == first.id)
        #expect(renamed.name == "Mist on the hill")
        #expect(renamed.sync.revision == first.sync.revision + 1)
        #expect(renamed.sync.originDeviceID == first.sync.originDeviceID)
        #expect(renamed.sync.createdAt == first.sync.createdAt)
        #expect(renamed.sync.modifiedAt >= first.sync.modifiedAt)
        #expect(model.deck(second.id)?.label == second.name)
        await #expect(throws: DeckError.staleDeck) { try await model.rename(first, to: "Out of date") }
        await #expect(throws: DeckError.staleDeck) { try await model.delete(first) }
        let reopened = DeckModel(repository: store)
        await reopened.reload()
        #expect(reopened.deck(first.id)?.deck == renamed)
        #expect(reopened.deck(second.id)?.deck == second)
    }

    @Test func movingAndMarkingAlwaysUseOneCurrentCopyIncludingTwoCommanders() async throws {
        let store = try AppDatabase()
        let one = try await store.createDeck(named: "Dawn")
        let two = try await store.createDeck(named: "Dusk")
        let original = try await store.add(
            .fixture(), finish: .foil, condition: .played, to: .collection, quantity: 3
        )
        let model = DeckModel(repository: store)
        await model.reload()
        let first = try #require(model.available.first)
        try await model.move(first, to: .deck(one.id))
        let second = try #require(model.available.first)
        try await model.move(second, to: .deck(one.id))
        let allocated = try #require(model.deck(one.id))
        #expect(allocated.cards.count == 2)
        #expect(model.available.count == 1)
        for card in allocated.cards { try await model.markCommander(card, enabled: true) }
        let commanders = try #require(model.deck(one.id))
        #expect(commanders.commanderCount == 2)
        #expect(commanders.cards.count == 2)
        #expect(commanders.countWarning == "2 cards · 98 short of 100")
        #expect(commanders.duplicates.map(\.quantity) == [2])
        let marked = try #require(commanders.cards.first)
        try await model.markCommander(marked, enabled: false)
        #expect(model.deck(one.id)?.commanderCount == 1)
        let remaining = try #require(model.deck(one.id)?.cards.first)
        #expect(remaining.copy.isCommander)
        try await model.move(remaining, to: .deck(two.id))
        #expect(model.deck(one.id)?.cards.count == 1)
        #expect(model.deck(one.id)?.commanderCount == 0)
        #expect(model.deck(two.id)?.cards.first?.id == remaining.id)
        #expect(model.deck(two.id)?.commanderCount == 0)
        await #expect(throws: InventoryError.staleCopy) { try await model.move(remaining, to: .collection) }
        await #expect(throws: InventoryError.staleCopy) { try await model.markCommander(remaining, enabled: true) }
        let after = try await store.copies(of: nil, includeDeleted: true)
        #expect(after.count == original.count)
        #expect(Set(after.map(\.id)) == Set(original.map(\.id)))
        #expect(after.filter { $0.location == .deck(two.id) }.map(\.id) == [remaining.id])
        #expect(after.allSatisfy { $0.finish == .foil && $0.condition == .played && !$0.isCommander })
    }

    @Test func sizeWarningsCountCommandersAndNeverPreventChanges() async throws {
        let store = try AppDatabase()
        let model = DeckModel(repository: store)
        let deck = try await model.create("Snowfall")
        #expect(model.deck(deck.id)?.countWarning == "0 cards · 100 short of 100")
        let snow = basic("Snow Island", type: "Basic Snow Land — Island")
        _ = try await store.add(snow, finish: .nonfoil, condition: .nearMint, to: .deck(deck.id), quantity: 99)
        await model.reload()
        #expect(model.deck(deck.id)?.countWarning == "99 cards · 1 short of 100")
        let leader = try await store.add(
            .fixture(), finish: .nonfoil, condition: .damaged, to: .collection, quantity: 1
        )
        await model.reload()
        let card = try #require(model.available.first)
        try await model.move(card, to: .deck(deck.id))
        let moved = try #require(model.deck(deck.id)?.cards.first { $0.id == leader.first?.id })
        try await model.markCommander(moved, enabled: true)
        let full = try #require(model.deck(deck.id))
        #expect(full.cards.count == 100)
        #expect(full.commanderCount == 1)
        #expect(full.countWarning == nil)
        #expect(full.duplicates.isEmpty)
        _ = try await store.add(snow, finish: .nonfoil, condition: .played, to: .deck(deck.id), quantity: 1)
        await model.reload()
        #expect(model.deck(deck.id)?.countWarning == "101 cards · 1 over 100")
        let commander = try #require(model.deck(deck.id)?.cards.first)
        try await model.move(commander, to: .collection)
        #expect(model.deck(deck.id)?.countWarning == nil)
        #expect(model.deck(deck.id)?.commanderCount == 0)
        #expect(model.available.first?.id == commander.id)
        #expect(model.available.first?.copy.isCommander == false)
    }

    @Test func duplicatesSpanEditionsFinishesAndConditionsButOnlyForNonBasicNamesInOneDeck() async throws {
        let store = try AppDatabase()
        let deck = try await store.createDeck(named: "Orchard")
        let other = try await store.createDeck(named: "Forest")
        let here = InventoryLocation.deck(deck.id)
        let a = CardPrinting.fixture(name: "Raven’s Wing", setCode: "AAA")
        let b = CardPrinting.fixture(name: "RAVEN'S WING", setCode: "BBB")
        _ = try await store.add(a, finish: .foil, condition: .nearMint, to: here, quantity: 1)
        _ = try await store.add(b, finish: .nonfoil, condition: .damaged, to: here, quantity: 2)
        _ = try await store.add(a, finish: .foil, condition: .played, to: .collection, quantity: 1)
        _ = try await store.add(a, finish: .foil, condition: .played, to: .deck(other.id), quantity: 1)
        _ = try await store.add(basic("Still Lake"), finish: .nonfoil, condition: .nearMint, to: here, quantity: 3)
        let land = basic("Sea Gate", type: "Land — Island")
        _ = try await store.add(land, finish: .nonfoil, condition: .played, to: here, quantity: 2)
        let model = DeckModel(repository: store)
        await model.reload()
        let result = try #require(model.deck(deck.id))
        #expect(result.duplicates.map(\.quantity) == [3, 2])
        #expect(result.duplicates.last?.name == land.name)
        #expect(result.cards.count == 8)
        #expect(model.deck(other.id)?.duplicates.isEmpty == true)
        #expect(model.available.count == 1)
    }

    @Test func deletionReturnsEveryLiveCopyAndClearsFlagsWithoutResurrectingTombstones() async throws {
        let queue = try DatabaseQueue()
        let store = try AppDatabase(store: queue)
        let model = DeckModel(repository: store)
        let deck = try await model.create("Echo")
        let other = try await model.create("Island")
        let copies = try await store.add(
            .fixture(), finish: .foil, condition: .played, to: .deck(deck.id), quantity: 3
        )
        let preserved = try await store.add(
            .fixture(), finish: .nonfoil, condition: .nearMint, to: .deck(other.id), quantity: 1
        )
        let marked = try await store.update(copies[0].id, .commander(true))
        let deleted = try await store.update(copies[1].id, .delete)
        await model.reload()
        try await queue.write { db in
            try db.execute(sql: """
                CREATE TRIGGER haltDeletion BEFORE UPDATE OF deletedAt ON decks
                BEGIN SELECT RAISE(ABORT, 'simulated interruption'); END
                """)
        }
        await #expect(throws: DatabaseError.self) { try await model.delete(deck) }
        #expect(model.deck(deck.id)?.commanderCount == 1)
        #expect(model.available.isEmpty)
        let unchanged = try await store.copies(of: nil, includeDeleted: true)
        #expect(unchanged.contains(marked))
        try await queue.write { try $0.execute(sql: "DROP TRIGGER haltDeletion") }
        try await model.delete(deck)
        #expect(model.deck(deck.id) == nil)
        #expect(Set(model.available.map(\.id)) == [copies[0].id, copies[2].id])
        #expect(model.available.allSatisfy { !$0.copy.isCommander })
        #expect(model.deck(other.id)?.cards.map(\.copy) == preserved)
        let history = try await store.copies(of: nil, includeDeleted: true)
        #expect(history.count == 4 && history.contains(deleted))
        let allDecks = try await store.decks(includeDeleted: true)
        #expect(allDecks.first { $0.id == deck.id }?.sync.deletedAt != nil)
        await #expect(throws: InventoryError.invalidLocation) { try await model.rename(deck, to: "Gone") }
    }

    @Test func deckTotalsUseEachFinishAndCallOutStaleMissingAndUnrepresentableValues() async throws {
        let store = try AppDatabase()
        let deck = try await store.createDeck(named: "Winter")
        let card = CardPrinting.fixture()
        let now = Date.now
        let price = PriceRecord(
            printingID: card.id, finish: .foil, usdMinorUnits: 501,
            retrievedAt: now.addingTimeInterval(-90_000), source: "Example"
        )
        try await store.cachePrintings([card], alias: nil, at: now, prices: [price])
        try await store.cacheRate(ExchangeRate(audPerUSD: 1.5, effectiveAt: now, retrievedAt: now, source: "Sample"))
        let cards = CatalogStub()
        let rates = CatalogStub()
        let services = AppServices(database: store, cards: cards, rates: rates, isExpensive: { false })
        let model = DeckModel(repository: store, valuation: services.valuation)
        _ = try await store.add(card, finish: .nonfoil, condition: .damaged, to: .deck(deck.id), quantity: 1)
        await model.reload()
        #expect(model.deck(deck.id)?.total.cents == nil)
        _ = try await store.add(card, finish: .foil, condition: .played, to: .deck(deck.id), quantity: 2)
        _ = try await store.add(card, finish: .foil, condition: .played, to: .collection, quantity: 2)
        await model.reload()
        let total = try #require(model.deck(deck.id)?.total)
        #expect(total.cents == 1_504)
        #expect(total.unpriced == 1)
        #expect(total.stale)
        #expect(total.sources == ["Example"])
        #expect(total.oldestQuote == price.retrievedAt)
        #expect(total.rate?.source == "Sample")
        #expect(total.rate?.effectiveAt == now)
        let large = PriceRecord(
            printingID: card.id, finish: .foil, usdMinorUnits: Int64.max / 2, retrievedAt: now, source: "Example"
        )
        try await store.cachePrintings([card], alias: nil, at: now, prices: [large])
        await model.reloadValues()
        #expect(model.deck(deck.id)?.total.cents == nil)
        #expect(model.deck(deck.id)?.total.overflow == true)
        let requests = await cards.requests
        let conversions = await rates.requests
        #expect(requests.isEmpty && conversions.isEmpty)
    }

    @Test(arguments: [false, true])
    func renamedScanDestinationKeepsItsIdentityWhenPreferencesFail(alreadyFiled: Bool) async throws {
        let queue = try DatabaseQueue()
        let store = try AppDatabase(store: queue)
        let catalog = SessionCatalog()
        let services = AppServices(database: store, cards: CatalogStub(), rates: CatalogStub(), isExpensive: { true })
        let scan = ScanSessionModel(
            repository: store, recognizer: PrintingResolver(catalog: catalog), valuation: services.valuation,
            preferences: services.preferences
        )
        let model = DeckModel(repository: store)
        let deck = try await model.create("Dawn")
        await scan.prepare()
        scan.configure(destination: .deck(deck.id), condition: .played)
        if alreadyFiled { await scan.selectManually(catalog.river) }

        let renamed = try await model.rename(deck, to: "Dusk")
        let replacement = try await model.create("Dawn")
        try await queue.write { db in
            try db.execute(sql: "INSERT INTO settings (key, value) VALUES ('defaultCondition', 'unreadable')")
        }
        await scan.prepare()
        #expect(scan.canScan)
        #expect(scan.destinationName == renamed.name)
        #expect(scan.deckNames[replacement.id] == replacement.name)
        #expect(scan.destination == .deck(renamed.id))
        #expect(scan.condition == .played)
        await scan.selectManually(catalog.river)
        let copies = try await store.copies(of: nil, includeDeleted: false)
        #expect(copies.count == (alreadyFiled ? 2 : 1))
        #expect(copies.allSatisfy { $0.location == .deck(renamed.id) && $0.condition == .played })
    }

    @Test(arguments: [false, true])
    func failedDestinationReadPausesScanningUntilTheRenamedDeckIsVerified(alreadyFiled: Bool) async throws {
        let queue = try DatabaseQueue()
        let store = try AppDatabase(store: queue)
        let catalog = SessionCatalog()
        let services = AppServices(database: store, cards: CatalogStub(), rates: CatalogStub(), isExpensive: { true })
        let scan = ScanSessionModel(
            repository: store, recognizer: PrintingResolver(catalog: catalog), valuation: services.valuation
        )
        let model = DeckModel(repository: store)
        let deck = try await model.create("Dawn")
        await scan.prepare()
        scan.configure(destination: .deck(deck.id), condition: .played)
        if alreadyFiled { await scan.selectManually(catalog.river) }
        let original = scan.recent.first?.id
        let renamed = try await model.rename(deck, to: "Dusk")
        let replacement = try await model.create("Dawn")
        try await queue.write { try $0.execute(sql: "ALTER TABLE decks RENAME TO unavailableDecks") }
        await scan.prepare()
        #expect(!scan.canScan)
        #expect(scan.decks.isEmpty && scan.deckNames.isEmpty)
        #expect(scan.destinationName != replacement.name)
        #expect(scan.message != nil)

        // Even if the next write would succeed, don't file behind an unverified label.
        try await queue.write { try $0.execute(sql: "ALTER TABLE unavailableDecks RENAME TO decks") }
        await scan.selectManually(catalog.river)
        await scan.accept(CardEvidence(face: .front), captureID: UUID())
        #expect(!scan.needsChoice)
        #expect(scan.recent.first?.id == original)
        #expect(scan.count == (alreadyFiled ? 1 : 0))

        await scan.prepare()
        #expect(scan.message == nil && scan.canScan)
        #expect(scan.destination == .deck(renamed.id) && scan.destinationName == renamed.name)
        #expect(scan.deckNames[replacement.id] == replacement.name)
        #expect(scan.condition == .played)
        if alreadyFiled {
            #expect(scan.canUndo)
            await scan.undo(expected: original)
            #expect(scan.count == 0)
        }
        await scan.selectManually(catalog.river)
        let stored = try await store.copies(of: nil, includeDeleted: false)
        #expect(stored.count == 1)
        #expect(stored.first?.location == .deck(renamed.id) && stored.first?.condition == .played)
    }

    @Test func aPendingFinishAndNextReadingSurviveDestinationRetry() async throws {
        let queue = try DatabaseQueue()
        let store = try AppDatabase(store: queue)
        let catalog = SessionCatalog()
        let services = AppServices(database: store, cards: CatalogStub(), rates: CatalogStub(), isExpensive: { true })
        let scan = ScanSessionModel(
            repository: store, recognizer: PrintingResolver(catalog: catalog), valuation: services.valuation
        )
        let deck = try await store.createDeck(named: "Morning mist")
        await scan.prepare()
        scan.configure(destination: .deck(deck.id), condition: .damaged)
        await scan.selectManually(catalog.glade)
        let actions = scan.decisionActions
        let next = UUID()
        await scan.accept(CardEvidence(face: .front), captureID: next)
        try await queue.write { try $0.execute(sql: "ALTER TABLE decks RENAME TO unavailableDecks") }
        await scan.prepare()
        try await queue.write { try $0.execute(sql: "ALTER TABLE unavailableDecks RENAME TO decks") }
        #expect(!actions.isCurrent && scan.pendingCount == 1)
        await actions.chooseFinish(.etched)
        #expect(scan.count == 0 && scan.finishPrinting == catalog.glade)
        await scan.prepare()
        #expect(scan.finishPrinting == catalog.glade && scan.pendingCount == 1)
        await scan.decisionActions.chooseFinish(.etched)
        #expect(scan.count == 1 && scan.recent.first?.copy.location == .deck(deck.id))
        #expect(scan.recent.first?.copy.condition == .damaged)
        #expect(scan.pendingCount == 0 && scan.review != nil)
        await scan.selectManually(catalog.river)
        #expect(scan.count == 2 && scan.recent.first?.id == next)
    }

    @Test func openDeckPicksUpLateScansAndUndoAndDeletingTheDestinationStartsFresh() async throws {
        let store = try AppDatabase()
        let catalog = SessionCatalog()
        let services = AppServices(database: store, cards: CatalogStub(), rates: CatalogStub(), isExpensive: { true })
        let scan = ScanSessionModel(
            repository: store, recognizer: PrintingResolver(catalog: catalog), valuation: services.valuation
        )
        let model = DeckModel(repository: store, valuation: services.valuation)
        let deck = try await model.create("River Song")
        await scan.prepare()
        scan.configure(destination: .deck(deck.id), condition: .played)
        scan.inventoryObserver = model
        await scan.selectManually(catalog.river)
        let first = try #require(model.deck(deck.id)?.cards.first)
        #expect(first.copy.condition == .played && first.copy.location == .deck(deck.id))
        await scan.undo()
        #expect(model.deck(deck.id)?.cards.isEmpty == true)
        await scan.selectManually(catalog.river)
        let kept = try #require(model.deck(deck.id)?.cards.first)
        try await model.delete(deck, scan: scan)
        #expect(model.available.map(\.id) == [kept.id])
        #expect(scan.destination == .collection)
        #expect(scan.canConfigure && !scan.canUndo && scan.count == 0)
        #expect(scan.decks.isEmpty)
        await scan.selectManually(catalog.river)
        #expect(model.available.count == 2)
        #expect(model.available.allSatisfy { $0.copy.location == .collection })
    }

    @Test func deletingAnotherDeckDoesNotInterruptPendingReviewOrRetargetDeferredCards() async throws {
        let store = try AppDatabase()
        let catalog = SessionCatalog()
        let services = AppServices(database: store, cards: CatalogStub(), rates: CatalogStub(), isExpensive: { true })
        let scan = ScanSessionModel(
            repository: store, recognizer: PrintingResolver(catalog: catalog), valuation: services.valuation
        )
        let model = DeckModel(repository: store)
        let deck = try await model.create("Quiet")
        let other = try await model.create("Quiet")
        await scan.prepare()
        scan.configure(destination: .deck(deck.id), condition: .damaged)
        await scan.selectManually(catalog.glade)
        await #expect(throws: DeckError.pendingScan) { try await model.delete(deck, scan: scan) }
        try await model.delete(other, scan: scan)
        #expect(scan.destinationName == deck.name)
        #expect(scan.needsChoice)
        await scan.deferChoice()
        await #expect(throws: DeckError.pendingScan) { try await model.delete(deck, scan: scan) }
        #expect(scan.unresolvedCount == 1 && scan.destination == .deck(deck.id))
        await scan.end()
        scan.reviewNext()
        await scan.chooseFinish(.etched)
        await model.reload()
        #expect(model.deck(deck.id)?.cards.first?.copy.finish == .etched)
        #expect(model.available.isEmpty)
    }

    @Test func collidingRowsIncludeAnEditionAndAnIndividualCopyLabel() async throws {
        let store = try AppDatabase()
        var early = CardPrinting.fixture()
        early.releaseYear = 1999
        var late = CardPrinting.fixture()
        late.releaseYear = 2026
        let deck = try await store.createDeck(named: "Mist")
        _ = try await store.add(early, finish: .foil, condition: .played, to: .deck(deck.id), quantity: 2)
        _ = try await store.add(late, finish: .foil, condition: .played, to: .collection, quantity: 1)
        let model = DeckModel(repository: store)
        await model.reload()
        let resident = try #require(model.deck(deck.id))
        let loose = try #require(model.available.first)
        let labels = resident.cards.compactMap { model.disambiguation(for: $0) }
        #expect(Set(labels).count == 2)
        for card in resident.cards {
            let label = try #require(model.disambiguation(for: card))
            #expect(label.contains("1999") && label.contains(card.id.uuidString.prefix(8)))
        }
        #expect(model.disambiguation(for: loose)?.contains("2026") == true)
    }

    @Test func failedDeletionRollsBackTheActiveSessionAndPreservesUndo() async throws {
        let queue = try DatabaseQueue()
        let store = try AppDatabase(store: queue)
        let catalog = SessionCatalog()
        let services = AppServices(database: store, cards: CatalogStub(), rates: CatalogStub(), isExpensive: { true })
        let scan = ScanSessionModel(
            repository: store, recognizer: PrintingResolver(catalog: catalog), valuation: services.valuation
        )
        let model = DeckModel(repository: store)
        let deck = try await model.create("Open session")
        await scan.prepare()
        scan.configure(destination: .deck(deck.id), condition: .played)
        await scan.selectManually(catalog.river)
        #expect(scan.canUndo)
        try await queue.write { db in
            try db.execute(sql: """
                CREATE TRIGGER haltDeletion BEFORE UPDATE OF deletedAt ON decks
                BEGIN SELECT RAISE(ABORT, 'simulated interruption'); END
                """)
        }
        await #expect(throws: DatabaseError.self) { try await model.delete(deck, scan: scan) }
        #expect(!scan.showingSummary && scan.canUndo && scan.count == 1)
        #expect(scan.destination == .deck(deck.id))
        let open = try await queue.read { db in
            try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM scanSessions WHERE endedAt IS NULL")
        }
        #expect(open == 1)
        await scan.undo()
        #expect(scan.count == 0 && scan.failedUndos.isEmpty)
        try await queue.write { try $0.execute(sql: "DROP TRIGGER haltDeletion") }
        try await model.delete(deck, scan: scan)
        let ended = try await queue.read { db in
            try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM scanSessions WHERE endedAt IS NOT NULL")
        }
        #expect(ended == 1)
        #expect(scan.canConfigure && scan.destination == .collection)
        #expect(model.available.isEmpty)
    }

    @Test func tenThousandCopiesRemainSelectableByIndividualID() async throws {
        let store = try AppDatabase()
        let deck = try await store.createDeck(named: "Rain")
        let card = CardPrinting.fixture()
        _ = try await store.add(card, finish: .foil, condition: .played, to: .deck(deck.id), quantity: 100)
        _ = try await store.add(card, finish: .foil, condition: .played, to: .collection, quantity: 9_900)
        let model = DeckModel(repository: store)
        let start = ContinuousClock.now
        await model.reload()
        let duration = start.duration(to: .now)
        print("PERF 10,000-copy deck and available-copy snapshot \(duration)")
        let list = try #require(model.deck(deck.id))
        #expect(list.cards.count == 100 && list.duplicates.first?.quantity == 100)
        #expect(model.available.count == 9_900)
        #expect(Set((list.cards + model.available).map(\.id)).count == 10_000)
    }
}
