import Foundation
import Testing
@testable import Bowerkeep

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
