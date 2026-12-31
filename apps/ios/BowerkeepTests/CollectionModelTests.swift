import Foundation
import Testing
@testable import Bowerkeep

@Suite(.timeLimit(.minutes(2)))
@MainActor
struct CollectionModelTests {
    @Test func searchFollowsFaceMetadataAndPhysicalCopiesAcrossSnapshotChanges() async throws {
        let store = try AppDatabase()
        let deck = try await store.createDeck(named: "Sunset")
        var card = CardPrinting.fixture(name: "Winter Sky", setCode: "WNT", number: "02a")
        card.faceNames = ["Dawn", "Héron’s Flight"]
        let copies = try await store.add(card, finish: .foil, condition: .played, to: .collection, quantity: 2)
        let collection = CollectionModel(repository: store)
        collection.filters = CollectionFilters(search: "  heron's FLIGHT ", location: .collection)
        try await collection.reload()
        #expect(collection.visibleCount == 2)
        let group = try #require(collection.rows.first)
        #expect(collection.filters.matches(group, audMinorUnits: nil, threshold: collection.threshold))
        let copy = try #require(copies.first)
        _ = try await collection.move(copy, to: .deck(deck.id))
        #expect(collection.visibleCount == 1)
        #expect(collection.rows.map(\.location) == [.collection])
        collection.filters.location = nil
        #expect(collection.rows.count == 2)

        card.faceNames = ["Dawn", "Bell’s Reach"]
        try await store.cachePrintings([card], alias: nil, at: .now, prices: [])
        try await collection.reload()
        #expect(collection.rows.isEmpty)
        #expect(collection.visibleCount == 0)
        for query in ["Bell‘s Reach", "winter sky", "wnt", "TEST EDITION", "02A", "   "] {
            collection.filters.search = query
            #expect(collection.visibleCount == 2)
        }
        collection.filters.search = "sky WNT"
        #expect(collection.rows.isEmpty, "A query must not join the name and set into a new field")
        collection.filters.search = "bell's"
        #expect(!collection.filters.matches(group, audMinorUnits: nil, threshold: collection.threshold))
        collection.filters.quick = .inDecks
        #expect(collection.visibleCount == 1)
        let restored = try await collection.undoMove()
        #expect(collection.rows.isEmpty)
        collection.filters.quick = .all
        #expect(collection.rows.map(\.quantity) == [2])
        let returned = try #require(restored)
        try await collection.delete(returned)
        #expect(collection.visibleCount == 1)
        #expect(collection.rows.map(\.quantity) == [1])
    }

    @Test func combinedFiltersKeepOnlyMatchingPhysicalCopiesAcrossEditions() async throws {
        let store = try AppDatabase()
        let deck = try await store.createDeck(named: "Morning mist")
        let first = CardPrinting.fixture(name: "Héron’s Crossing", setCode: "MST")
        let other = CardPrinting.fixture(name: first.name, setCode: "RIV", number: "11")
        let different = CardPrinting.fixture(name: "Silent Path", setCode: "MST", number: "12")
        let target = InventoryLocation.deck(deck.id)
        _ = try await store.add(first, finish: .foil, condition: .played, to: target, quantity: 3)
        _ = try await store.add(first, finish: .nonfoil, condition: .played, to: target, quantity: 1)
        _ = try await store.add(first, finish: .foil, condition: .nearMint, to: target, quantity: 2)
        _ = try await store.add(first, finish: .foil, condition: .played, to: .collection, quantity: 4)
        _ = try await store.add(other, finish: .foil, condition: .played, to: target, quantity: 5)
        _ = try await store.add(different, finish: .foil, condition: .played, to: target, quantity: 6)

        let model = CollectionModel(repository: store)
        try await model.reload()
        #expect(model.copyCount == 21)
        #expect(model.printingCount == 3)
        #expect(model.rows.count == 6)
        #expect(model.setCodes == ["MST", "RIV"])
        #expect(model.decks.map(\.id) == [deck.id])
        model.filters.search = "  heRoN  "
        #expect(model.visibleCount == 15)
        model.filters.search = "Heron's Crossing"
        #expect(model.visibleCount == 15)
        model.filters.search = "  heRoN  "
        model.filters.setCode = "mst"
        #expect(model.visibleCount == 10)
        model.filters.finish = .foil
        #expect(model.visibleCount == 9)
        model.filters.condition = .played
        #expect(model.visibleCount == 7)
        model.filters.location = target
        #expect(model.visibleCount == 3)
        #expect(model.rows.map(\.printing.id) == [first.id])
        model.filters.location = .collection
        #expect(model.visibleCount == 4)
        model.filters.quick = .inDecks
        #expect(model.rows.isEmpty)
        model.filters.location = nil
        #expect(model.visibleCount == 3)
        model.filters = CollectionFilters()
        #expect(model.visibleCount == model.copyCount)
        model.filters.quick = .foil
        #expect(model.visibleCount == 20)
        model.filters.quick = .inDecks
        #expect(model.visibleCount == 17)
        model.filters.quick = .all
        model.filters.search = "42A"
        #expect(model.visibleCount == 10)
        model.filters.search = "riv"
        #expect(model.visibleCount == 5)
        model.filters.search = "   "
        #expect(model.visibleCount == 21)
    }

    @Test func theHighValueChipComparesOneCopyInItsOwnFinishAndNeverSubstitutesZero() {
        let card = CardPrinting.fixture()
        let group = InventoryGroup(
            printing: card, finish: .foil, condition: .played, location: .collection, isCommander: false, quantity: 7
        )
        var filters = CollectionFilters()
        filters.quick = .highValue
        #expect(!filters.matches(group, audMinorUnits: 1_999, threshold: 2_000))
        #expect(filters.matches(group, audMinorUnits: 2_000, threshold: 2_000))
        #expect(!filters.matches(group, audMinorUnits: nil, threshold: 0))
        filters.finish = .nonfoil
        #expect(!filters.matches(group, audMinorUnits: 2_001, threshold: 2_000))
    }

    @Test func browsingUsesCachedUnitPricesAndRetainsSourcesAndStalenessOffline() async throws {
        let store = try AppDatabase()
        let card = CardPrinting.fixture(finishes: [.nonfoil, .foil, .etched])
        let retrieved = Date(timeIntervalSince1970: 1_704_153_600)
        let now = retrieved.addingTimeInterval(90_000)
        let stub = CatalogStub()
        let services = AppServices(database: store, cards: stub, rates: stub, isExpensive: { false }, now: { now })
        try await store.cachePrintings([card], alias: nil, at: retrieved, prices: [
            PriceRecord(printingID: card.id, finish: .nonfoil, usdMinorUnits: 750,
                        retrievedAt: retrieved, source: "Fixture market"),
            PriceRecord(printingID: card.id, finish: .foil, usdMinorUnits: 1_333,
                        retrievedAt: retrieved, source: "Fixture market")
        ])
        try await store.cacheRate(ExchangeRate(
            audPerUSD: 1.5, effectiveAt: retrieved, retrievedAt: retrieved, source: "Fixture rate"
        ))
        for finish in CardFinish.allCases {
            _ = try await store.add(card, finish: finish, condition: .played, to: .collection, quantity: 4)
        }
        let model = CollectionModel(repository: store, valuation: services.valuation)
        try await model.reload()
        #expect(model.copyCount == 12)
        model.filters.quick = .highValue
        #expect(model.visibleCount == 4)
        let row = try #require(model.rows.first)
        #expect(row.finish == .foil)
        let quote = try #require(model.value(for: row))
        #expect(quote.audMinorUnits == 2_000)
        #expect(quote.price?.source == "Fixture market")
        #expect(quote.price?.retrievedAt == retrieved)
        #expect(quote.rate?.source == "Fixture rate")
        #expect(quote.rate?.retrievedAt == retrieved)
        #expect(quote.isStale)
        model.threshold = 2_001
        #expect(model.rows.isEmpty)
        model.threshold = 0
        #expect(model.visibleCount == 8)
        let requests = await stub.requests
        #expect(requests.isEmpty)
    }

    @Test func priceOnlyRefreshReappliesTheActiveSearchAndHighValueChip() async throws {
        let store = try AppDatabase()
        let date = Date(timeIntervalSince1970: 1_704_153_600)
        let stub = CatalogStub()
        let services = AppServices(database: store, cards: stub, rates: stub, isExpensive: { false }, now: { date })
        let card = CardPrinting.fixture(name: "Héron’s Crossing")
        let other = CardPrinting.fixture(name: "Silent Shore", number: "12")
        for printing in [card, other] {
            _ = try await store.add(printing, finish: .foil, condition: .played, to: .collection, quantity: 2)
        }
        try await store.cacheRate(ExchangeRate(
            audPerUSD: 1.5, effectiveAt: date, retrievedAt: date, source: "Fixture rate"
        ))
        let model = CollectionModel(repository: store, valuation: services.valuation)
        model.filters = CollectionFilters(quick: .highValue, search: "heron's")
        try await model.reload()
        #expect(model.rows.isEmpty)
        for cents: Int64 in [1_334, 1_332, 1_333] {
            try await store.cachePrintings([card, other], alias: nil, at: date, prices: [
                PriceRecord(printingID: card.id, finish: .foil, usdMinorUnits: cents,
                            retrievedAt: date, source: "Fixture market"),
                PriceRecord(printingID: other.id, finish: .foil, usdMinorUnits: 2_000,
                            retrievedAt: date, source: "Fixture market")
            ])
            await model.reloadValues()
            let included = cents >= 1_333
            #expect(model.rows.map(\.printing.id) == (included ? [card.id] : []))
            #expect(model.visibleCount == (included ? 2 : 0))
            #expect(model.copyCount == 4)
        }
        let requests = await stub.requests
        #expect(requests.isEmpty)
    }

    @Test func manualAddEditMoveUndoAndDeleteAlwaysTargetOneStableIdentity() async throws {
        let store = try AppDatabase()
        let deck = try await store.createDeck(named: "River lights")
        let card = CardPrinting.fixture(finishes: [.nonfoil, .foil, .etched])
        let model = CollectionModel(repository: store)
        try await model.reload()
        let added = try await model.add(card, finish: .nonfoil, condition: .nearMint, to: .collection, quantity: 3)
        let selected = try #require(added.first)
        let ids = Set(added.map(\.id))
        #expect(ids.count == 3)
        #expect(model.rows.map(\.quantity) == [3])
        let changed = try await model.edit(selected, finish: .etched, condition: .damaged)
        #expect(changed.id == selected.id)
        #expect(changed.finish == .etched)
        #expect(changed.condition == .damaged)
        #expect(model.rows.map(\.quantity).sorted() == [1, 2])
        let moved = try await model.move(changed, to: .deck(deck.id))
        #expect(moved.id == selected.id)
        #expect(moved.location == .deck(deck.id))
        #expect(model.copyCount == 3)
        model.filters.quick = .inDecks
        #expect(model.rows.map(\.quantity) == [1])
        let detail = try await model.copies(of: card.id)
        #expect(Set(detail.map(\.id)) == ids)
        #expect(detail.contains(moved))
        #expect(model.canUndoMove)
        try await model.undoMove()
        #expect(!model.canUndoMove)
        #expect(model.rows.isEmpty)
        let afterUndo = try await model.copies(of: card.id)
        let matching = afterUndo.first { $0.id == selected.id }
        let returned = try #require(matching)
        #expect(returned.location == .collection)
        #expect(returned.finish == .etched)
        #expect(returned.sync.revision == selected.sync.revision + 3)
        try await model.delete(returned)
        model.filters.quick = .all
        #expect(model.rows.map(\.quantity) == [2])
        let retained = try await model.copies(of: card.id)
        #expect(Set(retained.map(\.id)) == ids.subtracting([selected.id]))
        let history = try await store.copies(of: card.id, includeDeleted: true)
        #expect(Set(history.map(\.id)) == ids)
        #expect(history.filter { $0.sync.deletedAt != nil }.map(\.id) == [selected.id])
    }

    @Test func undoRestoresACommanderAndCannotOverwriteALaterMove() async throws {
        let store = try AppDatabase()
        let original = try await store.createDeck(named: "Shallows")
        let other = try await store.createDeck(named: "Shore")
        let card = CardPrinting.fixture()
        let model = CollectionModel(repository: store)
        let added = try await model.add(card, finish: .foil, condition: .played, to: .deck(original.id), quantity: 1)
        let copy = try #require(added.first)
        let commander = try await store.update(copy.id, .commander(true))
        let moved = try await model.move(commander, to: .collection)
        #expect(!moved.isCommander)
        try await model.undoMove()
        let copies = try await model.copies(of: card.id)
        let restored = try #require(copies.first)
        #expect(restored.id == commander.id)
        #expect(restored.location == .deck(original.id))
        #expect(restored.isCommander)
        #expect(restored.sync.revision == moved.sync.revision + 1)
        _ = try await model.move(restored, to: .collection)
        let newer = try await store.update(copy.id, .move(.deck(other.id)))
        do {
            try await model.undoMove()
            Issue.record("Stale undo unexpectedly succeeded")
        } catch InventoryError.staleCopy {}
        #expect(!model.canUndoMove)
        let saved = try await model.copies(of: card.id)
        #expect(saved == [newer])
        model.filters.quick = .inDecks
        #expect(model.rows.map(\.location) == [.deck(other.id)])
        #expect(model.visibleCount == 1)
        #expect(model.copyCount == 1)
        #expect(!model.needsRefresh)
    }

    @Test func staleDetailActionsAndInvalidChoicesCannotChangeAnotherCopy() async throws {
        let store = try AppDatabase()
        let card = CardPrinting.fixture(finishes: [.nonfoil])
        let model = CollectionModel(repository: store)
        let added = try await model.add(card, finish: .nonfoil, condition: .played, to: .collection, quantity: 2)
        let first = try #require(added.first)
        do {
            _ = try await model.edit(first, finish: .foil, condition: .nearMint)
            Issue.record("Unsupported finish was accepted")
        } catch InventoryError.unsupportedFinish {}
        do {
            _ = try await model.move(first, to: .deck(UUID()))
            Issue.record("Unknown deck was accepted")
        } catch InventoryError.invalidLocation {}
        #expect(!model.canUndoMove)
        let newer = try await store.update(first.id, .edit(finish: .nonfoil, condition: .damaged))
        do {
            try await model.delete(first)
            Issue.record("A stale detail screen deleted a changed copy")
        } catch InventoryError.staleCopy {}
        let remaining = try await model.copies(of: card.id)
        #expect(remaining.count == 2)
        #expect(remaining.contains(newer))
        #expect(Set(remaining.map(\.id)) == Set(added.map(\.id)))
        model.filters.condition = .damaged
        #expect(model.visibleCount == 1)
        #expect(model.rows.map(\.condition) == [.damaged])
        #expect(!model.needsRefresh)
    }

    @Test func aRejectedEditOrMoveRefreshesRemovedCopiesAndDecks() async throws {
        let store = try AppDatabase()
        let deck = try await store.createDeck(named: "Morning mist")
        let model = CollectionModel(repository: store)
        let added = try await model.add(.fixture(), finish: .foil, condition: .played, to: .collection, quantity: 2)
        let copy = try #require(added.first)
        let other = try #require(added.last)
        #expect(model.decks.map(\.id) == [deck.id])
        try await store.deleteDeck(deck.id)
        do {
            _ = try await model.move(copy, to: .deck(deck.id))
            Issue.record("A move targeted a deleted deck")
        } catch InventoryError.invalidLocation {}
        #expect(model.decks.isEmpty)
        #expect(model.copyCount == 2)
        #expect(!model.canUndoMove)
        _ = try await store.update(copy.id, .delete)
        do {
            _ = try await model.edit(copy, finish: .nonfoil, condition: .nearMint)
            Issue.record("A deleted copy was edited")
        } catch InventoryError.missingCopy {}
        #expect(model.copyCount == 1)
        #expect(model.rows.map(\.quantity) == [1])
        #expect(!model.needsRefresh)
        let saved = try await model.copies(of: other.printingID)
        #expect(saved == [other])
    }

    @Test func reopeningOfflineRetainsSearchDetailsAndDefaultCondition() async throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let file = folder.appending(path: "sample.sqlite")
        let card = CardPrinting.fixture(name: "Chalk Stream")
        let copyID: UUID
        do {
            let store = try AppDatabase(url: file)
            let settings = SettingsModel(preferences: store)
            try await settings.load()
            #expect(settings.defaultCondition == .nearMint)
            #expect(settings.confidenceGate == 0.85)
            try await settings.setDefaultCondition(.played)
            let model = CollectionModel(repository: store)
            let copies = try await model.add(
                card, finish: .foil, condition: settings.defaultCondition, to: .collection, quantity: 1
            )
            copyID = try #require(copies.first?.id)
        }

        let reopened = try AppDatabase(url: file)
        let settings = SettingsModel(preferences: reopened)
        try await settings.load()
        #expect(settings.defaultCondition == .played)
        #expect(settings.confidenceGate == 0.85)
        let model = CollectionModel(repository: reopened)
        try await model.reload()
        model.filters.search = "stream"
        #expect(model.rows.map(\.printing) == [card])
        let details = try await model.copies(of: card.id)
        #expect(details.map(\.id) == [copyID])
        #expect(details.map(\.condition) == [.played])
    }

    @Test func tenThousandCopiesReconcileWithTheirFilteredGroupsAfterAMove() async throws {
        let store = try AppDatabase()
        let deck = try await store.createDeck(named: "Trial")
        let model = CollectionModel(repository: store)
        let card = CardPrinting.fixture()
        let added = try await model.add(card, finish: .foil, condition: .played, to: .collection, quantity: 10_000)
        let copy = try #require(added.first)
        _ = try await model.move(copy, to: .deck(deck.id))
        #expect(model.copyCount == 10_000)
        #expect(model.printingCount == 1)
        #expect(model.rows.map(\.quantity).sorted() == [1, 9_999])
        model.filters.location = .collection
        #expect(model.visibleCount == 9_999)
        model.filters.location = .deck(deck.id)
        #expect(model.visibleCount == 1)
        let current = try await store.copies(of: card.id, includeDeleted: false)
        #expect(Set(current.map(\.id)) == Set(added.map(\.id)))
    }

    @Test func aSameLocationMoveChecksTheCurrentRevisionWithoutWritingAnUnchangedCopy() async throws {
        let store = try AppDatabase()
        let deck = try await store.createDeck(named: "Clear pool")
        let model = CollectionModel(repository: store)
        let added = try await model.add(.fixture(), finish: .foil, condition: .played, to: .collection, quantity: 1)
        let copy = try #require(added.first)
        let unchanged = try await model.move(copy, to: .collection)
        #expect(unchanged == copy)
        #expect(!model.canUndoMove)
        let original = try await model.copies(of: copy.printingID)
        #expect(original == [copy])

        let moved = try await store.update(copy.id, .move(.deck(deck.id)))
        do {
            _ = try await model.move(copy, to: .collection)
            Issue.record("An out-of-date location appeared to succeed")
        } catch InventoryError.staleCopy {}
        #expect(model.rows.map(\.location) == [.deck(deck.id)])
        #expect(!model.canUndoMove)
        _ = try await store.update(copy.id, .delete)
        do {
            _ = try await model.move(moved, to: moved.location)
            Issue.record("A deleted copy appeared to move")
        } catch InventoryError.missingCopy {}
        #expect(model.rows.isEmpty)
        #expect(model.copyCount == 0)
        #expect(!model.canUndoMove)
    }

    @Test func loadingGroupsAndDecksUsesOneInventorySnapshot() async throws {
        let store = try AppDatabase()
        let deck = try await store.createDeck(named: "Morning mist")
        _ = try await store.add(.fixture(), finish: .foil, condition: .played, to: .deck(deck.id), quantity: 1)
        let repository = SplitReadRepository(store: store, deckID: deck.id)
        let model = CollectionModel(repository: repository)
        try await model.reload()
        let splitReads = await repository.splitReads
        #expect(splitReads == 0)
        #expect(model.copyCount == 1)
        #expect(model.rows.map(\.location) == [.deck(deck.id)])
        #expect(model.decks.map(\.id) == [deck.id])
    }

    @Test func detailReadingUsesOneAtomicInventorySnapshot() async throws {
        let store = try AppDatabase()
        let deck = try await store.createDeck(named: "Morning mist")
        let card = CardPrinting.fixture()
        let added = try await store.add(card, finish: .foil, condition: .played, to: .deck(deck.id), quantity: 1)
        let repository = SplitReadRepository(store: store, deckID: deck.id)
        let model = CollectionModel(repository: repository)
        try await model.reload()
        let group = try #require(model.rows.first)
        let detail = CopyDetailModel(collection: model, group: group)
        await detail.load()
        let splitReads = await repository.splitReads
        #expect(splitReads == 0)
        #expect(detail.notice == nil)
        #expect(detail.selected == added.first)
        #expect(detail.copies == added)
        #expect(model.count(at: .deck(deck.id)) == detail.copies.count)
        #expect(model.rows.map(\.quantity) == [1])
        #expect(model.decks.map(\.id) == [deck.id])
    }

    @Test(arguments: ["move", "edit", "undo"])
    func aMissedDetailRefreshCannotRearmTheGroupFromBeforeTheWrite(change: String) async throws {
        let store = try AppDatabase()
        let deck = try await store.createDeck(named: "Fog bank")
        let card = CardPrinting.fixture()
        let added = try await store.add(card, finish: .nonfoil, condition: .played, to: .collection, quantity: 1)
        let original = try #require(added.first)
        let other = try await store.add(
            card, finish: .nonfoil, condition: .played,
            to: change == "undo" ? .deck(deck.id) : .collection, quantity: 1
        )
        let repository = SplitReadRepository(store: store, deckID: deck.id)
        let model = CollectionModel(repository: repository)
        try await model.reload()
        let group = try #require(model.rows.first { $0.location == .collection })
        let detail = CopyDetailModel(collection: model, group: group)
        await detail.load()
        detail.select(original.id)
        if change == "undo" {
            await detail.move(to: .deck(deck.id))
            #expect(detail.canUndoMove)
        }

        await repository.failNextDetailRead()
        switch change {
        case "move": await detail.move(to: .deck(deck.id))
        case "edit": await detail.edit(finish: .foil, condition: .damaged)
        default: await detail.undoMove()
        }
        #expect(detail.notice == .reload)
        #expect(detail.actionTarget == nil)
        let committed = try await store.copies(of: card.id, includeDeleted: false)
        let updated = try #require(committed.first { $0.id == original.id })
        #expect(updated.sync.revision == original.sync.revision + (change == "undo" ? 2 : 1))
        let expectedLocation: InventoryLocation = change == "move" ? .deck(deck.id) : .collection
        let expectedFinish: CardFinish = change == "edit" ? .foil : .nonfoil
        #expect(updated.location == expectedLocation)
        #expect(updated.finish == expectedFinish)
        _ = try await store.update(original.id, .delete)

        await detail.load()
        #expect(detail.copies == other)
        #expect(detail.actionTarget == nil)
        #expect(!detail.canUndoMove)
        await detail.delete()
        let retained = try await store.copies(of: card.id, includeDeleted: false)
        #expect(retained == other)
        #expect(model.copyCount == 1)
        let remaining = try #require(other.first)
        detail.select(remaining.id)
        #expect(detail.actionTarget == remaining)
    }

    @Test(arguments: [false, true])
    func finishingAnEditOnThePreviousScreenCannotInvalidateANewerDetail(beforeWrite: Bool) async throws {
        let store = try AppDatabase()
        let card = CardPrinting.fixture()
        let next = CardPrinting.fixture(name: "Paper Brook", number: "28")
        _ = try await store.add(card, finish: .nonfoil, condition: .played, to: .collection, quantity: 1)
        let copies = try await store.add(next, finish: .foil, condition: .nearMint, to: .collection, quantity: 1)
        let repository = SplitReadRepository(store: store, deckID: UUID())
        let model = CollectionModel(repository: repository)
        try await model.reload()
        let row = try #require(model.rows.first { $0.printing == card })
        let other = try #require(model.rows.first { $0.printing == next })
        let earlier = CopyDetailModel(collection: model, group: row)
        let visible = CopyDetailModel(collection: model, group: other)
        await earlier.load()

        // Navigate away either before the write or while the list refresh is still in flight.
        let pause: HeldSnapshot
        if beforeWrite {
            pause = await repository.holdNextUpdate()
        } else {
            pause = await repository.holdNextRead(of: nil)
        }
        let detail = await repository.holdNextRead(of: next.id)
        let edit = Task { await earlier.edit(finish: .foil, condition: .damaged) }
        await pause.waitUntilStarted()
        let open = Task { await visible.load() }
        await detail.waitUntilStarted()
        pause.resume()
        await edit.value
        detail.resume()
        await open.value

        #expect(visible.notice == nil)
        #expect(visible.copies == copies)
        #expect(visible.actionTarget == copies.first)
        #expect(!model.needsRefresh)
        #expect(model.copyCount == 2)
        let edited = try #require(model.rows.first { $0.printing.id == card.id })
        #expect(edited.finish == .foil)
        #expect(edited.condition == .damaged)
    }

    @Test(arguments: [false, true])
    func leavingDetailBeforeAnEditOrDeletionCommitsUpdatesTheValueTab(delete: Bool) async throws {
        let store = try AppDatabase()
        let card = CardPrinting.fixture()
        let date = Date(timeIntervalSince1970: 1_704_196_800)
        let price = PriceRecord(printingID: card.id, finish: .foil, usdMinorUnits: 2_000,
                                retrievedAt: date, source: "Fixture")
        try await store.cachePrintings([card], alias: nil, at: date, prices: [price])
        try await store.cacheRate(ExchangeRate(audPerUSD: 1, effectiveAt: date, retrievedAt: date, source: "Fixture"))
        let copies = try await store.add(card, finish: .foil, condition: .nearMint, to: .collection, quantity: 1)
        let copy = try #require(copies.first)
        let repository = SplitReadRepository(store: store, deckID: UUID())
        let collection = CollectionModel(repository: repository)
        let services = AppServices(database: store, cards: CatalogStub(), rates: CatalogStub(), now: { date })
        let value = ValueModel(repository: store, valuation: services.valuation, settings: SettingsModel(preferences: store))
        let pending = await repository.holdNextUpdate()
        let action = Task {
            if delete { try await collection.delete(copy) }
            else { _ = try await collection.edit(copy, finish: .foil, condition: .played) }
        }
        await pending.waitUntilStarted()
        collection.inventoryObserver = value
        await value.reload()
        #expect(value.list?.nearMint.first?.total == 2_000)
        pending.resume()
        try await action.value
        #expect(value.list?.nearMint.isEmpty == true)
        #expect(value.list?.otherConditions.count == (delete ? 0 : 1))
    }

    @Test func aDelayedDetailSnapshotCannotReinstateTheRevisionFromBeforeAnEdit() async throws {
        let store = try AppDatabase()
        let card = CardPrinting.fixture()
        let first = try await store.add(card, finish: .nonfoil, condition: .played, to: .collection, quantity: 1)
        let next = try await store.add(card, finish: .foil, condition: .nearMint, to: .collection, quantity: 1)
        let repository = SplitReadRepository(store: store, deckID: UUID())
        let model = CollectionModel(repository: repository)
        try await model.reload()
        let row = try #require(model.rows.first { $0.condition == .played })
        let other = try #require(model.rows.first { $0.condition == .nearMint })
        let earlier = CopyDetailModel(collection: model, group: row)
        let visible = CopyDetailModel(collection: model, group: other)
        await earlier.load()

        let write = await repository.holdNextUpdate()
        let stale = await repository.holdNextResult(of: card.id)
        let edit = Task { await earlier.edit(finish: .foil, condition: .damaged) }
        await write.waitUntilStarted()
        let open = Task { await visible.load() }
        await stale.waitUntilStarted()
        write.resume()
        await edit.value
        stale.resume()
        await open.value

        let latest = try await store.copies(of: card.id, includeDeleted: false)
        let edited = try #require(latest.first { $0.id == first.first?.id })
        #expect(edited.condition == .damaged)
        #expect(visible.notice == nil)
        #expect(visible.actionTarget == next.first)
        #expect(visible.copies.count == 2)
        #expect(visible.copies.contains(edited))
        #expect(model.rows.contains { $0.condition == .damaged && $0.finish == .foil })
        #expect(!model.rows.contains { $0.condition == .played })
        #expect(model.copyCount == 2)
    }

    @Test func anOlderConflictCannotDismissUndoForTheCopyOnTheCurrentScreen() async throws {
        let store = try AppDatabase()
        let card = CardPrinting.fixture()
        let next = CardPrinting.fixture(name: "Paper Brook", number: "28")
        let deck = try await store.createDeck(named: "Morning mist")
        let originals = try await store.add(card, finish: .nonfoil, condition: .played, to: .collection, quantity: 1)
        let moved = try await store.add(next, finish: .foil, condition: .nearMint, to: .collection, quantity: 1)
        let original = try #require(originals.first)
        let repository = SplitReadRepository(store: store, deckID: deck.id)
        let model = CollectionModel(repository: repository)
        try await model.reload()
        let row = try #require(model.rows.first { $0.printing.id == card.id })
        let other = try #require(model.rows.first { $0.printing.id == next.id })
        let earlier = CopyDetailModel(collection: model, group: row)
        let visible = CopyDetailModel(collection: model, group: other)
        await earlier.load()
        let changed = try await store.update(original.id, .edit(finish: .nonfoil, condition: .damaged))
        let list = await repository.holdNextRead(of: nil)
        let stale = Task { await earlier.edit(finish: .foil, condition: .played) }
        await list.waitUntilStarted()
        await visible.load()
        await visible.move(to: .deck(deck.id))
        #expect(visible.canUndoMove)
        list.resume()
        await stale.value
        #expect(visible.canUndoMove)
        await visible.undoMove()
        #expect(visible.actionTarget?.id == moved.first?.id)
        #expect(visible.actionTarget?.location == .collection)
        let saved = try await store.copies(of: nil, includeDeleted: false)
        #expect(saved.count == 2)
        #expect(saved.contains(changed))
        #expect(saved.allSatisfy { $0.location == .collection })
    }

    @Test(arguments: ["add", "edit", "move", "delete"])
    func anEarlierSuccessfulWriteCannotClearOrReplaceANewerMove(change: String) async throws {
        let store = try AppDatabase()
        let deck = try await store.createDeck(named: "Morning mist")
        let card = CardPrinting.fixture()
        let next = CardPrinting.fixture(name: "Paper Brook", number: "28")
        let first = try await store.add(card, finish: .nonfoil, condition: .played, to: .collection, quantity: 1)
        let second = try await store.add(next, finish: .foil, condition: .nearMint, to: .collection, quantity: 1)
        let repository = SplitReadRepository(store: store, deckID: deck.id)
        let model = CollectionModel(repository: repository)
        try await model.reload()
        let row = try #require(model.rows.first { $0.printing.id == card.id })
        let other = try #require(model.rows.first { $0.printing.id == next.id })
        let earlier = CopyDetailModel(collection: model, group: row)
        let visible = CopyDetailModel(collection: model, group: other)
        await earlier.load()
        let pause = await repository.holdNextUpdate()
        let write = Task {
            switch change {
            case "edit": await earlier.edit(finish: .foil, condition: .damaged)
            case "move": await earlier.move(to: .deck(deck.id))
            case "delete": await earlier.delete()
            default:
                _ = try await model.add(card, finish: .foil, condition: .played, to: .collection, quantity: 1)
            }
        }
        await pause.waitUntilStarted()
        await visible.load()
        await visible.move(to: .deck(deck.id))
        #expect(visible.canUndoMove)
        pause.resume()
        try await write.value

        #expect(!earlier.canUndoMove)
        #expect(visible.canUndoMove)
        await visible.undoMove()
        #expect(!model.canUndoMove)
        let saved = try await store.copies(of: nil, includeDeleted: true)
        let original = try #require(saved.first { $0.id == first.first?.id })
        let moved = try #require(second.first)
        let returned = try #require(saved.first { $0.id == moved.id })
        #expect(returned.location == .collection)
        #expect(returned.sync.revision == moved.sync.revision + 2)
        #expect(saved.count == (change == "add" ? 3 : 2))
        #expect(model.copyCount == saved.filter { $0.sync.deletedAt == nil }.count)
        #expect(original.location == (change == "move" ? .deck(deck.id) : .collection))
        #expect(original.condition == (change == "edit" ? .damaged : .played))
        #expect((original.sync.deletedAt != nil) == (change == "delete"))
    }

    @Test(arguments: ["add", "edit", "move", "delete"])
    func aCompletedDetailLoadTracksLateChangesToItsPrinting(change: String) async throws {
        let store = try AppDatabase()
        let deck = try await store.createDeck(named: "Morning mist")
        let card = CardPrinting.fixture()
        let first = try await store.add(card, finish: .nonfoil, condition: .played, to: .collection, quantity: 1)
        let second = try await store.add(card, finish: .foil, condition: .nearMint, to: .collection, quantity: 1)
        let repository = SplitReadRepository(store: store, deckID: deck.id)
        let model = CollectionModel(repository: repository)
        try await model.reload()
        let row = try #require(model.rows.first { $0.condition == .played })
        let other = try #require(model.rows.first { $0.condition == .nearMint })
        let earlier = CopyDetailModel(collection: model, group: row)
        let visible = CopyDetailModel(collection: model, group: other)
        await earlier.load()
        let pause = await repository.holdNextUpdate()
        let write = Task {
            switch change {
            case "edit": await earlier.edit(finish: .foil, condition: .damaged)
            case "move": await earlier.move(to: .deck(deck.id))
            case "delete": await earlier.delete()
            default:
                _ = try await model.add(card, finish: .foil, condition: .played, to: .collection, quantity: 1)
            }
        }
        await pause.waitUntilStarted()
        await visible.load()
        #expect(visible.copies.count == 2)
        #expect(visible.actionTarget == second.first)
        pause.resume()
        try await write.value

        let current = try await store.copies(of: card.id, includeDeleted: false)
        #expect(visible.copies == current)
        #expect(visible.copies.count == model.copyCount)
        #expect(visible.actionTarget == second.first)
        #expect(visible.notice == nil)
        let original = try #require(first.first)
        visible.select(original.id)
        if change == "delete" {
            #expect(visible.actionTarget == second.first)
        } else {
            #expect(visible.actionTarget == current.first { $0.id == original.id })
        }
    }

    @Test func delayedInitialSettingsLoadCannotOverwriteANewerPreference() async throws {
        let preferences = DelayedPreferences()
        let model = SettingsModel(preferences: preferences)
        let load = Task { try await model.load() }
        await preferences.waitForRead()
        try await model.setDefaultCondition(.played)
        await preferences.finishRead()
        try await load.value
        let saved = await preferences.saved
        #expect(saved == .played)
        #expect(model.defaultCondition == .played)
    }
}

private actor DelayedPreferences: SettingsRepository {
    private var threshold = ValueThreshold.defaultCents
    func valueThreshold() -> Int64 { threshold }
    func setValueThreshold(_ cents: Int64) { threshold = cents }

    private let started = AsyncStream<Void>.makeStream()
    private var pending: CheckedContinuation<CardCondition, Never>?
    private(set) var saved: CardCondition = .nearMint

    func defaultCondition() async -> CardCondition {
        await withCheckedContinuation { continuation in
            pending = continuation
            started.continuation.finish()
        }
    }

    func waitForRead() async {
        for await _ in started.stream {}
    }

    func finishRead() {
        pending?.resume(returning: .nearMint)
        pending = nil
    }

    func setDefaultCondition(_ condition: CardCondition) {
        saved = condition
    }
}

/// Suspend a chosen repository read without relying on timing.
private struct HeldSnapshot: Sendable {
    private let started = AsyncStream<Void>.makeStream()
    private let released = AsyncStream<Void>.makeStream()

    func waitUntilStarted() async { for await _ in started.stream {} }
    func hold() async {
        started.continuation.finish()
        for await _ in released.stream {}
    }
    func resume() { released.continuation.finish() }
}

/// A deletion between separate repository calls must never produce an orphaned location on screen.
private actor SplitReadRepository: CollectionRepository {
    private var pendingReads: [UUID?: HeldSnapshot] = [:]
    private var pendingUpdate: HeldSnapshot?
    private var pendingResults: [UUID: HeldSnapshot] = [:]

    func holdNextResult(of printingID: UUID) -> HeldSnapshot {
        let pause = HeldSnapshot()
        pendingResults[printingID] = pause
        return pause
    }

    func holdNextUpdate() -> HeldSnapshot {
        let pause = HeldSnapshot()
        pendingUpdate = pause
        return pause
    }

    func holdNextRead(of printingID: UUID?) -> HeldSnapshot {
        let pause = HeldSnapshot()
        pendingReads[printingID] = pause
        return pause
    }

    private let store: AppDatabase
    private let deckID: UUID
    private(set) var splitReads = 0
    private var failDetail = false

    func failNextDetailRead() { failDetail = true }

    init(store: AppDatabase, deckID: UUID) {
        self.store = store
        self.deckID = deckID
    }

    func inventorySnapshot(
        includingCopiesOf printingID: UUID?
    ) async throws -> (groups: [InventoryGroup], decks: [Deck], copies: [OwnedCardCopy]) {
        if let pause = pendingReads.removeValue(forKey: printingID) { await pause.hold() }
        if printingID != nil, failDetail {
            failDetail = false
            throw InventoryError.invalidRecord
        }
        let snapshot = try await store.inventorySnapshot(includingCopiesOf: printingID)
        if let printingID, let pause = pendingResults.removeValue(forKey: printingID) { await pause.hold() }
        return snapshot
    }

    func groups(matching query: InventoryQuery) async throws -> [InventoryGroup] {
        splitReads += 1
        let groups = try await store.groups(matching: query)
        try await store.deleteDeck(deckID)
        return groups
    }

    func decks(includeDeleted: Bool) async throws -> [Deck] {
        splitReads += 1
        return try await store.decks(includeDeleted: includeDeleted)
    }

    func add(
        _ printing: CardPrinting, finish: CardFinish, condition: CardCondition,
        to location: InventoryLocation, quantity: Int
    ) async throws -> [OwnedCardCopy] {
        guard let pause = pendingUpdate else { throw InventoryError.invalidRecord }
        pendingUpdate = nil
        await pause.hold()
        return try await store.add(printing, finish: finish, condition: condition, to: location, quantity: quantity)
    }

    func update(_ id: UUID, _ change: CopyChange) throws -> OwnedCardCopy { throw InventoryError.invalidRecord }
    func update(_ id: UUID, _ change: CopyChange, matchingRevision: Int64?) async throws -> OwnedCardCopy {
        guard let matchingRevision else { throw InventoryError.staleCopy }
        if let pause = pendingUpdate {
            pendingUpdate = nil
            await pause.hold()
        }
        return try await store.update(id, change, matchingRevision: matchingRevision)
    }

    func copies(of printingID: UUID?, includeDeleted: Bool) throws -> [OwnedCardCopy] {
        splitReads += 1
        throw InventoryError.invalidRecord
    }
    func createDeck(named name: String) throws -> Deck { throw InventoryError.invalidRecord }
    func deleteDeck(_ id: UUID) throws { throw InventoryError.invalidRecord }
}

extension CollectionModelTests {
    @Test(arguments: ["edit", "move", "delete"], [false, true])
    func confirmingAnOutdatedSheetMustExplainTheConflictWithoutTouchingAnotherCopy(
        action: String, deleted: Bool
    ) async throws {
        let store = try AppDatabase()
        let deck = try await store.createDeck(named: "Morning mist")
        let card = CardPrinting.fixture()
        _ = try await store.add(card, finish: .foil, condition: .nearMint, to: .collection, quantity: 2)
        let model = CollectionModel(repository: store)
        try await model.reload()
        let group = try #require(model.rows.first)
        let detail = CopyDetailModel(collection: model, group: group)
        await detail.load()
        let presented = try #require(detail.actionTarget)

        // The previous screen finishes changing the sheet's original copy.
        if deleted {
            try await model.delete(presented)
        } else {
            _ = try await model.edit(presented, finish: .foil, condition: .damaged)
        }
        let replacement = try #require(detail.actionTarget)
        #expect((replacement.id != presented.id) == deleted)
        #expect(replacement != presented)
        let before = try await store.copies(of: card.id, includeDeleted: true)
        switch action {
        case "edit": await detail.edit(finish: .nonfoil, condition: .played, matching: presented)
        case "move": await detail.move(to: .deck(deck.id), matching: presented)
        default: await detail.delete(matching: presented)
        }

        #expect(detail.notice == .changed)
        #expect(detail.actionTarget == replacement)
        #expect(model.copyCount == (deleted ? 1 : 2))
        let after = try await store.copies(of: card.id, includeDeleted: true)
        #expect(before == after)
    }

    @Test func aSheetCanSubmitTheUnchangedCopyWhileAnotherCopyIsRefreshing() async throws {
        let store = try AppDatabase()
        let deck = try await store.createDeck(named: "Morning mist")
        let card = CardPrinting.fixture()
        _ = try await store.add(card, finish: .foil, condition: .nearMint, to: .collection, quantity: 2)
        let repository = SplitReadRepository(store: store, deckID: deck.id)
        let model = CollectionModel(repository: repository)
        try await model.reload()
        let group = try #require(model.rows.first)
        let detail = CopyDetailModel(collection: model, group: group)
        await detail.load()
        let presented = try #require(detail.actionTarget)
        let other = try #require(detail.copies.first { $0.id != presented.id })

        let refresh = await repository.holdNextRead(of: card.id)
        let previous = Task { try await model.edit(other, finish: .nonfoil, condition: .damaged) }
        await refresh.waitUntilStarted()
        #expect(detail.busy)
        let submission = AsyncStream<Void>.makeStream()
        let move = Task {
            submission.continuation.finish()
            await detail.move(to: .deck(deck.id), matching: presented)
        }
        for await _ in submission.stream {}
        refresh.resume()
        let edited = try await previous.value
        await move.value

        let moved = try #require(detail.actionTarget)
        #expect(detail.notice == nil)
        #expect(detail.canUndoMove)
        #expect(moved.id == presented.id)
        #expect(moved.sync.revision == presented.sync.revision + 1)
        #expect(moved.location == .deck(deck.id))
        let current = try await store.copies(of: card.id, includeDeleted: false)
        #expect(current.count == 2)
        #expect(Set(current) == [edited, moved])
        #expect(detail.copies == current)
        #expect(model.count(at: .collection) == 1)
        #expect(model.count(at: .deck(deck.id)) == 1)
    }

    @Test func aSuccessfulExternalRefreshClearsAnObsoleteReadWarning() async throws {
        let store = try AppDatabase()
        let deck = try await store.createDeck(named: "Morning mist")
        let card = CardPrinting.fixture()
        _ = try await store.add(card, finish: .foil, condition: .nearMint, to: .collection, quantity: 1)
        let repository = SplitReadRepository(store: store, deckID: deck.id)
        let model = CollectionModel(repository: repository)
        try await model.reload()
        let group = try #require(model.rows.first)
        let detail = CopyDetailModel(collection: model, group: group)
        await detail.load()
        let copy = try #require(detail.actionTarget)
        let pause = await repository.holdNextUpdate()
        let edit = Task { try await model.edit(copy, finish: .foil, condition: .played) }
        await pause.waitUntilStarted()

        await repository.failNextDetailRead()
        await detail.load()
        #expect(detail.actionTarget == nil)
        #expect(detail.notice == .reload)
        #expect(model.needsRefresh)
        pause.resume()
        let edited = try await edit.value

        #expect(detail.actionTarget == edited)
        #expect(detail.copies == [edited])
        #expect(detail.notice == nil)
        #expect(!model.needsRefresh)
        #expect(model.copyCount == 1)
    }

    @Test func aRetiredAdditionCannotStartAQuoteRequestInTheRestoredCollection() async throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let store = try AppDatabase(url: folder.appending(path: "library.sqlite"), exportDirectory: folder)
        let id = UUID()
        let json = CatalogStub.card(id)
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        let card = try decoder.decode(ScryfallCard.self, from: Data(json.utf8)).printing()
        let now = Date(timeIntervalSince1970: 1_704_196_800)
        let earlier = now.addingTimeInterval(-90_000)
        try await store.cachePrintings([card], alias: nil, at: earlier)
        let original = try await store.createBackup()
        let cards = CatalogStub([CatalogStub.list([json])])
        let rates = CatalogStub([CatalogStub.reply(#"{"date":"2024-01-02","base":"USD","quote":"AUD","rate":1.5}"#)])
        let services = AppServices(
            database: store, cards: cards, rates: rates, isExpensive: { false }, now: { now }
        )
        let scan = ScanSessionModel(
            repository: store, recognizer: PrintingResolver(catalog: SessionCatalog()), valuation: services.valuation
        )
        let repository = SplitReadRepository(store: store, deckID: UUID())
        let model = CollectionModel(repository: repository, valuation: services.valuation, edits: scan.edits)
        let backup = BackupModel(service: store)
        await backup.inspect(original)
        let report = try #require(backup.inspection)

        // Stop after the write commits, while the old list is still reloading.
        let update = await repository.holdNextUpdate()
        let read = await repository.holdNextRead(of: nil)
        let addition = Task {
            try await model.add(card, finish: .foil, condition: .nearMint, to: .collection, quantity: 1)
        }
        await update.waitUntilStarted()
        update.resume()
        await read.waitUntilStarted()
        let restored = await scan.replacingCollection { await backup.confirm(report) }
        read.resume()
        let added = try await addition.value
        await model.latestPriceUpdate?.value
        #expect(restored && added.count == 1)

        let requests = await cards.requests
        let conversions = await rates.requests
        #expect(requests.isEmpty && conversions.isEmpty)
        let cache = try await store.cachedPrintings(for: .ids([id]))
        #expect(cache.first?.cachedAt == earlier)
        let market = try await store.marketSnapshot(for: [id], at: now)
        #expect(market.prices.isEmpty && market.rate == nil)
        let copies = try await store.copies(of: nil, includeDeleted: true)
        #expect(copies.isEmpty)
    }

    @Test func replacementWaitsForEveryOutstandingCardMove() async throws {
        let store = try AppDatabase()
        let services = AppServices(database: store, cards: CatalogStub(), rates: CatalogStub())
        let scan = ScanSessionModel(
            repository: store, recognizer: PrintingResolver(catalog: SessionCatalog()), valuation: services.valuation
        )
        let deck = try await store.createDeck(named: "Evening")
        let copies = try await store.add(.fixture(), finish: .foil, condition: .played, to: .collection, quantity: 2)
        try #require(copies.count == 2)
        let repository = SplitReadRepository(store: store, deckID: deck.id)
        let model = CollectionModel(repository: repository, edits: scan.edits)
        let first = await repository.holdNextUpdate()
        let earlier = Task { try await model.move(copies[0], to: .deck(deck.id)) }
        await first.waitUntilStarted()
        let second = await repository.holdNextUpdate()
        let later = Task { try await model.move(copies[1], to: .deck(deck.id)) }
        await second.waitUntilStarted()

        #expect(!scan.canReplaceCollection)
        first.resume()
        _ = try await earlier.value
        #expect(!scan.canReplaceCollection)
        let replaced = await scan.replacingCollection {
            Issue.record("Restore began while a card move was waiting to commit")
            return false
        }
        #expect(!replaced)
        second.resume()
        _ = try await later.value
        #expect(scan.canReplaceCollection)
        let saved = try await store.copies(of: nil, includeDeleted: false)
        #expect(saved.count == 2)
        #expect(Set(saved.map(\.id)) == Set(copies.map(\.id)))
        #expect(saved.allSatisfy { $0.location == .deck(deck.id) })
    }

    @Test func openingDecksDuringAMoveReceivesTheFinalAllocation() async throws {
        let store = try AppDatabase()
        let deck = try await store.createDeck(named: "Evening")
        let copies = try await store.add(.fixture(), finish: .foil, condition: .played, to: .collection, quantity: 1)
        let copy = try #require(copies.first)
        let repository = SplitReadRepository(store: store, deckID: deck.id)
        let collection = CollectionModel(repository: repository)
        let decks = DeckModel(repository: store)
        let pause = await repository.holdNextUpdate()
        let move = Task { try await collection.move(copy, to: .deck(deck.id)) }
        await pause.waitUntilStarted()
        collection.inventoryObserver = decks
        await decks.reload()
        #expect(decks.available.map(\.id) == [copy.id])
        pause.resume()
        let moved = try await move.value
        #expect(decks.available.isEmpty)
        #expect(decks.deck(deck.id)?.cards.map(\.copy) == [moved])
    }

    @Test func openingDecksDuringUndoRestoresTheCommanderAndRemovesTheLooseCopy() async throws {
        let store = try AppDatabase()
        let deck = try await store.createDeck(named: "Evening")
        let copies = try await store.add(.fixture(), finish: .foil, condition: .played, to: .deck(deck.id), quantity: 1)
        let original = try #require(copies.first)
        let commander = try await store.update(original.id, .commander(true))
        let repository = SplitReadRepository(store: store, deckID: deck.id)
        let collection = CollectionModel(repository: repository)
        let decks = DeckModel(repository: store)
        let loose = try await collection.move(commander, to: .collection)
        let pause = await repository.holdNextUpdate()
        let undo = Task { try await collection.undoMove() }
        await pause.waitUntilStarted()
        collection.inventoryObserver = decks
        await decks.reload()
        #expect(decks.available.map(\.copy) == [loose])
        pause.resume()
        let restored = try await undo.value
        #expect(restored?.isCommander == true)
        #expect(decks.available.isEmpty)
        #expect(decks.deck(deck.id)?.cards.first?.copy == restored)
        #expect(decks.deck(deck.id)?.commanderCount == 1)
    }

    @Test func aRejectedDestinationCannotConsumeUndoForThePreviousMove() async throws {
        let store = try AppDatabase()
        let available = try await store.createDeck(named: "Morning mist")
        let removed = try await store.createDeck(named: "Dusk")
        let card = CardPrinting.fixture()
        _ = try await store.add(card, finish: .foil, condition: .nearMint, to: .collection, quantity: 1)
        let model = CollectionModel(repository: store)
        try await model.reload()
        let group = try #require(model.rows.first)
        let detail = CopyDetailModel(collection: model, group: group)
        await detail.load()
        await detail.move(to: .deck(available.id))
        let moved = try #require(detail.actionTarget)
        #expect(detail.canUndoMove)
        try await store.deleteDeck(removed.id)
        await detail.move(to: .deck(removed.id))
        #expect(detail.notice == .changed)
        #expect(detail.actionTarget == moved)
        #expect(detail.canUndoMove)
        #expect(!model.destinations.contains(.deck(removed.id)))
        await detail.undoMove()

        #expect(detail.notice == nil)
        #expect(!detail.canUndoMove)
        let current = try await store.copies(of: card.id, includeDeleted: false)
        #expect(current.map(\.id) == [moved.id])
        #expect(current.first?.location == .collection)
        #expect(current.first?.sync.revision == moved.sync.revision + 1)
    }
}
