import Foundation
import GRDB
import Testing
@testable import Bowerkeep

@Suite(.timeLimit(.minutes(2)))
@MainActor
struct CopyDetailModelTests {
    @Test func openingAFilteredGroupSelectsOneOfItsCopiesWhileShowingAllCopiesOfThatPrinting() async throws {
        let store = try AppDatabase()
        let deck = try await store.createDeck(named: "Morning mist")
        let card = CardPrinting.fixture()
        let elsewhere = try await store.add(card, finish: .nonfoil, condition: .played, to: .collection, quantity: 3)
        let target = try await store.add(card, finish: .foil, condition: .nearMint, to: .deck(deck.id), quantity: 2)
        _ = try await store.add(.fixture(), finish: .nonfoil, condition: .played, to: .collection, quantity: 1)
        let collection = CollectionModel(repository: store)
        try await collection.reload()
        collection.filters.quick = .inDecks
        let group = try #require(collection.rows.first)
        let detail = CopyDetailModel(collection: collection, group: group)
        await detail.load()
        #expect(detail.copies.count == 5)
        let initial = try #require(detail.selected)
        #expect(target.contains(initial))
        let other = target.filter { $0.id != initial.id }
        let selected = try #require(other.first)
        detail.select(selected.id)
        await detail.edit(finish: .nonfoil, condition: .damaged)
        #expect(detail.selected?.id == selected.id)
        #expect(detail.selected?.condition == .damaged)
        #expect(detail.selected?.finish == .nonfoil)
        await detail.move(to: .collection)
        #expect(detail.selected?.location == .collection)
        #expect(detail.canUndoMove)
        #expect(collection.count(at: .collection) == 5)
        #expect(collection.count(at: .deck(deck.id)) == 1)
        await detail.undoMove()
        #expect(!detail.canUndoMove)
        #expect(detail.selected?.id == selected.id)
        #expect(detail.selected?.location == .deck(deck.id))
        #expect(collection.count(at: .deck(deck.id)) == 2)
        #expect(collection.count(at: .collection) == 4)
        await detail.delete()
        #expect(detail.copies.count == 4)
        #expect(detail.selected?.id == initial.id)
        #expect(Set(elsewhere).isSubset(of: Set(detail.copies)))
        let all = try await store.copies(of: card.id, includeDeleted: true)
        #expect(all.count == 5)
        #expect(all.filter { $0.sync.deletedAt != nil }.map(\.id) == [selected.id])
    }

    @Test func aVanishedGroupCannotSelectOrDeleteACopyFromADifferentGroup() async throws {
        let store = try AppDatabase()
        let deck = try await store.createDeck(named: "Morning mist")
        let card = CardPrinting.fixture()
        let original = try await store.add(card, finish: .nonfoil, condition: .played, to: .collection, quantity: 1)
        let target = try await store.add(card, finish: .foil, condition: .nearMint, to: .deck(deck.id), quantity: 1)
        let collection = CollectionModel(repository: store)
        try await collection.reload()
        collection.filters.location = .deck(deck.id)
        let group = try #require(collection.rows.first)
        let detail = CopyDetailModel(collection: collection, group: group)
        let gone = try #require(target.first)
        _ = try await store.update(gone.id, .delete)
        await detail.load()
        #expect(detail.notice == .changed)
        #expect(detail.copies == original)
        #expect(detail.selected == nil)
        #expect(collection.rows.isEmpty)
        #expect(collection.copyCount == 1)
        await detail.delete()
        let retained = try await store.copies(of: card.id, includeDeleted: false)
        #expect(retained == original)
        let copy = try #require(original.first)
        detail.select(copy.id)
        #expect(detail.selected == copy)
        #expect(detail.notice == nil)
    }

    @Test func deletingTheLastCopyOfAGroupLeavesOtherGroupsUnselected() async throws {
        let store = try AppDatabase()
        let card = CardPrinting.fixture()
        let remaining = try await store.add(card, finish: .nonfoil, condition: .played, to: .collection, quantity: 1)
        _ = try await store.add(card, finish: .foil, condition: .nearMint, to: .collection, quantity: 1)
        let model = CollectionModel(repository: store)
        try await model.reload()
        model.filters.finish = .foil
        let group = try #require(model.rows.first)
        let detail = CopyDetailModel(collection: model, group: group)
        await detail.load()
        await detail.delete()
        #expect(detail.notice == nil)
        #expect(detail.selected == nil)
        #expect(detail.copies == remaining)
        await detail.delete()
        let saved = try await model.copies(of: card.id)
        #expect(saved == remaining)
        #expect(model.copyCount == 1)
        #expect(model.rows.isEmpty)
    }

    @Test(arguments: [false, true])
    func losingAnExplicitSelectionCannotRearmTheGroupUsedToOpenDetail(removedElsewhere: Bool) async throws {
        let store = try AppDatabase()
        let deck = try await store.createDeck(named: "Morning mist")
        let card = CardPrinting.fixture()
        let inDeck = try await store.add(card, finish: .foil, condition: .nearMint, to: .deck(deck.id), quantity: 1)
        let loose = try await store.add(card, finish: .nonfoil, condition: .played, to: .collection, quantity: 1)
        let chosen = try #require(loose.first)
        let model = CollectionModel(repository: store)
        try await model.reload()
        model.filters.location = .deck(deck.id)
        let group = try #require(model.rows.first)
        let detail = CopyDetailModel(collection: model, group: group)
        await detail.load()
        #expect(detail.selected == inDeck.first)
        detail.select(chosen.id)
        #expect(detail.selected == chosen)
        if removedElsewhere {
            _ = try await store.update(chosen.id, .delete)
            await detail.edit(finish: .foil, condition: .damaged)
            #expect(detail.notice == .changed)
        } else {
            await detail.delete()
            #expect(detail.notice == nil)
        }
        #expect(detail.selected == nil)
        #expect(detail.copies == inDeck)
        await detail.delete()
        let saved = try await model.copies(of: card.id)
        #expect(saved == inDeck)
        #expect(model.copyCount == 1)
        let retained = try #require(inDeck.first)
        detail.select(retained.id)
        #expect(detail.selected == retained)
        #expect(detail.notice == nil)
    }

    @Test func aPartialMoveBeforeOpeningDetailUpdatesBothLocationTotalsAndTheRemainingGroup() async throws {
        let store = try AppDatabase()
        let card = CardPrinting.fixture()
        let added = try await store.add(card, finish: .foil, condition: .nearMint, to: .collection, quantity: 2)
        let first = try #require(added.first)
        let second = try #require(added.last)
        let model = CollectionModel(repository: store)
        try await model.reload()
        let group = try #require(model.rows.first)
        #expect(group.quantity == 2)
        let deck = try await store.createDeck(named: "Morning mist")
        let moved = try await store.update(second.id, .move(.deck(deck.id)))
        let detail = CopyDetailModel(collection: model, group: group)
        await detail.load()
        #expect(detail.selected == first)
        #expect(Set(detail.copies) == [first, moved])
        #expect(detail.notice == nil)
        #expect(model.count(at: .collection) == 1)
        #expect(model.count(at: .deck(deck.id)) == 1)
        #expect(model.name(of: moved.location) == deck.name)
        #expect(model.rows.map(\.quantity) == [1, 1])
        #expect(Set(model.rows.map(\.location)) == [.collection, .deck(deck.id)])
        #expect(model.copyCount == detail.copies.count)
    }

    @Test func anInterruptedUndoCanStillReturnTheSameCommanderToItsDeck() async throws {
        let queue = try DatabaseQueue()
        let store = try AppDatabase(store: queue)
        let deck = try await store.createDeck(named: "Morning mist")
        let card = CardPrinting.fixture()
        let added = try await store.add(card, finish: .foil, condition: .nearMint, to: .deck(deck.id), quantity: 1)
        let first = try #require(added.first)
        let commander = try await store.update(first.id, .commander(true))
        let collection = CollectionModel(repository: store)
        try await collection.reload()
        let group = try #require(collection.rows.first)
        let detail = CopyDetailModel(collection: collection, group: group)
        await detail.load()
        await detail.move(to: .collection)
        #expect(detail.canUndoMove)
        try await queue.write { db in
            try db.execute(sql: """
                CREATE TRIGGER interruptUndo BEFORE UPDATE OF deckID ON copies
                BEGIN SELECT RAISE(ABORT, 'simulated interruption'); END
                """)
        }
        await detail.undoMove()
        #expect(detail.notice == .failed)
        #expect(detail.selected?.location == .collection)
        #expect(detail.canUndoMove)
        try await queue.write { db in try db.execute(sql: "DROP TRIGGER interruptUndo") }
        await detail.undoMove()
        #expect(!detail.canUndoMove)
        #expect(detail.notice == nil)
        #expect(detail.selected?.id == commander.id)
        #expect(detail.selected?.location == .deck(deck.id))
        #expect(detail.selected?.isCommander == true)
        #expect(detail.selected?.sync.revision == commander.sync.revision + 2)
        #expect(collection.copyCount == 1)
    }

    @Test func staleActionsRefreshCopiesWithoutApplyingTheEditToSomeoneElse() async throws {
        let store = try AppDatabase()
        let card = CardPrinting.fixture()
        _ = try await store.add(card, finish: .foil, condition: .nearMint, to: .collection, quantity: 2)
        let collection = CollectionModel(repository: store)
        try await collection.reload()
        let group = try #require(collection.rows.first)
        let detail = CopyDetailModel(collection: collection, group: group)
        await detail.load()
        let original = try #require(detail.selected)
        _ = try await store.update(original.id, .delete)
        await detail.edit(finish: .nonfoil, condition: .damaged)
        #expect(detail.notice == .changed)
        #expect(detail.copies.count == 1)
        let retained = try #require(detail.selected)
        #expect(retained.id != original.id)
        #expect(retained.condition == .nearMint)
        #expect(retained.finish == .foil)
        #expect(collection.copyCount == 1)
        await detail.delete()
        #expect(detail.copies.isEmpty)
        #expect(detail.selected == nil)
        #expect(collection.copyCount == 0)
    }

    @Test func menuDestinationsIncludeEmptyDecksAndDisambiguateRepeatedNames() async throws {
        let store = try AppDatabase()
        let first = try await store.createDeck(named: "Frost")
        let second = try await store.createDeck(named: "Frost")
        let third = try await store.createDeck(named: "Collection")
        let unique = try await store.createDeck(named: "Morning mist")
        let model = CollectionModel(repository: store)
        try await model.reload()
        let destinations = model.destinations
        #expect(destinations.count == 5)
        #expect(destinations.first == .collection)
        #expect(Set(destinations.map { model.name(of: $0) }).count == 5)
        #expect(model.name(of: .deck(first.id)).contains(first.name))
        #expect(model.name(of: .deck(second.id)).contains(second.name))
        #expect(model.name(of: .deck(third.id)) != "Collection")
        #expect(model.name(of: .deck(unique.id)) == unique.name)
        #expect(destinations.allSatisfy { model.count(at: $0) == 0 })
    }

    @Test func aSingleDeckCannotShadowTheAllLocationsFilter() async throws {
        let store = try AppDatabase()
        let deck = try await store.createDeck(named: "ALL LOCATIONS")
        let existing = try await store.createDeck(named: "All locations (deck 1)")
        let model = CollectionModel(repository: store)
        try await model.reload()
        let label = model.name(of: .deck(deck.id))
        #expect(label.lowercased() != "all locations")
        #expect(label.lowercased() != existing.name.lowercased())
        #expect(model.name(of: .deck(existing.id)) == existing.name)
        #expect(label.contains(deck.name))
    }

    @Test func deckNamesCannotCollideWithFilterOptionsOrGeneratedLabels() async throws {
        let store = try AppDatabase()
        for name in ["All locations", "ALL LOCATIONS", "All locations (deck 1)", "Collection (deck 1)", "collection"] {
            _ = try await store.createDeck(named: name)
        }
        let model = CollectionModel(repository: store)
        try await model.reload()
        let names = model.destinations.map { model.name(of: $0).lowercased() }
        #expect(names.count == 6)
        #expect(Set(names).count == 6)
        #expect(!names.contains("all locations"))
        #expect(names.contains("all locations (deck 1)"))
        #expect(names.contains("collection (deck 1)"))
    }

    @Test func indicativeAmountsKeepCentsAndShowUnknownPricesExplicitly() {
        #expect(CollectionText.aud(nil) == "—")
        #expect(CollectionText.aud(0) == "A$0.00")
        #expect(CollectionText.aud(9) == "A$0.09")
        #expect(CollectionText.aud(1_999) == "A$19.99")
        #expect(CollectionText.aud(2_000) == "A$20.00")
        #expect(CollectionText.aud(12_345_678) == "A$123,456.78")
        #expect(CollectionText.aud(.max) == "A$92,233,720,368,547,758.07")
    }
}

extension CopyDetailModelTests {
    @Test(arguments: ["move", "edit", "external"])
    func losingTheLastCopyOfItsUpdatedGroupCannotArmAnotherGroup(change: String) async throws {
        let store = try AppDatabase()
        let deck = try await store.createDeck(named: "Fog bank")
        let card = CardPrinting.fixture()
        let a = try await store.add(card, finish: .nonfoil, condition: .played, to: .collection, quantity: 2)
        let collection = CollectionModel(repository: store)
        try await collection.reload()
        let row = try #require(collection.rows.first)
        let detail = CopyDetailModel(collection: collection, group: row)
        await detail.load()
        let current = try #require(detail.selected)
        let retained = try #require(a.first { $0.id != current.id })
        if change == "move" {
            await detail.move(to: .deck(deck.id))
        } else if change == "edit" {
            await detail.edit(finish: .foil, condition: .damaged)
        } else {
            _ = try await store.update(current.id, .move(.deck(deck.id)))
            await detail.edit(finish: .foil, condition: .damaged)
            #expect(detail.notice == .changed)
        }
        let changed = try #require(detail.selected)
        #expect(changed.id == current.id)
        #expect(changed.sync.revision == current.sync.revision + 1)
        await detail.delete()
        #expect(detail.copies == [retained])
        #expect(detail.actionTarget == nil)
        #expect(!detail.canUndoMove)
        // No implicit choice in a different group, including after a second read.
        await detail.edit(finish: .foil, condition: .nearMint)
        await detail.load()
        #expect(detail.actionTarget == nil)
        await detail.move(to: .deck(deck.id))
        await detail.delete()
        let remaining = try await store.copies(of: card.id, includeDeleted: false)
        #expect(remaining == [retained])
        #expect(collection.copyCount == 1)
        #expect(collection.count(at: .collection) == 1)
        detail.select(retained.id)
        #expect(detail.actionTarget == retained)
        await detail.edit(finish: .foil, condition: .nearMint)
        #expect(detail.selected?.id == retained.id)
        #expect(detail.selected?.finish == .foil)
        #expect(detail.selected?.sync.revision == retained.sync.revision + 1)
    }

    @Test func theLatestPrintingAndItsCopiesUseTheSameSnapshotEvenWhenFiltersHideTheRow() async throws {
        let store = try AppDatabase()
        let old = CardPrinting.fixture(finishes: [.nonfoil])
        let saved = try await store.add(old, finish: .nonfoil, condition: .played, to: .collection, quantity: 1)
        let collection = CollectionModel(repository: store)
        try await collection.reload()
        let group = try #require(collection.rows.first)
        let detail = CopyDetailModel(collection: collection, group: group)
        collection.filters.finish = .foil
        let updated = CardPrinting(
            id: old.id, oracleID: old.oracleID, name: old.name, setCode: old.setCode, setName: "New edition label",
            collectorNumber: old.collectorNumber, language: old.language, typeLine: "Artifact — Map",
            finishes: [.nonfoil, .foil], imageURL: URL(string: "https://cards.scryfall.io/example.jpg?2")
        )
        try await store.cachePrintings([updated], alias: nil, at: .now)
        await detail.load()
        #expect(collection.rows.isEmpty)
        #expect(detail.printing == updated)
        #expect(detail.copies == saved)
        #expect(detail.selected == saved.first)
        await detail.edit(finish: .foil, condition: .played)
        #expect(collection.rows.map(\.printing) == [updated])
        #expect(detail.selected?.id == saved.first?.id)
        #expect(detail.selected?.finish == .foil)
    }
}
