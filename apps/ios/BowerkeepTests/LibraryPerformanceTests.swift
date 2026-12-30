import Foundation
import Testing
@testable import Bowerkeep

/// Exercise the same SQLite writer and observable models as the app. No network
/// clients, private records or recorded camera inputs take part in this fixture.
struct LibraryPerformanceTests {
    private struct Samples {
        var groups: [Duration] = []
        var search: [Duration] = []
        var availableSearch: [Duration] = []
        var update: [Duration] = []
        var move: [Duration] = []
        var counts: [Duration] = []

        func verify() throws {
            try check("database grouping", groups, below: .milliseconds(700))
            try check("Collection search and result count", search, below: .milliseconds(100))
            try check("Decks available-copy search", availableSearch, below: .milliseconds(100))
            try check("revision-checked database move", update, below: .milliseconds(100))
            try check("Collection move and list reload", move, below: .seconds(1))
            try check("Decks reload and counts", counts, below: .seconds(1))
        }

        private func check(_ label: String, _ times: [Duration], below budget: Duration) throws {
            try #require(times.count == 3)
            let median = times.sorted()[1]
            print("PERF 10,000 copies \(label) median \(median), samples \(times), budget \(budget)")
            #expect(median < budget, "\(label) exceeded the median budget")
        }
    }

    @Test @MainActor
    func tenThousandCopiesAcrossPrintingsAndDecksStayResponsiveAndReconcile() async throws {
        let directory = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = try AppDatabase(url: directory.appending(path: "generated.sqlite"))
        let (deck, original) = try await Self.populate(store)
        let collection = CollectionModel(repository: store)
        let decks = DeckModel(repository: store)
        try await collection.reload()
        await decks.reload()
        try #require(collection.copyCount == 10_000)
        try #require(collection.printingCount == 2_500)
        try #require(decks.available.count == 9_000)
        try #require(decks.decks.count == 10)
        #expect(decks.decks.allSatisfy { $0.cards.count == 100 && $0.commanderCount == 1 })

        var current = original
        var times = Samples()
        for index in 0..<3 {
            let groupStart = ContinuousClock.now
            let groups = try await store.groups(matching: .init())
            times.groups.append(groupStart.duration(to: .now))
            #expect(groups.count == 3_500)
            #expect(groups.reduce(0) { $0 + $1.quantity } == 10_000)

            // A real text edit changes the query. The list and its count must
            // reflect the same match, including straight vs curly apostrophes.
            let number = 2_499 - index
            let query = "  HERON'S Lantern \(number)  "
            let searchStart = ContinuousClock.now
            collection.filters.search = query
            let count = collection.visibleCount
            let matches = collection.rows
            times.search.append(searchStart.duration(to: .now))
            #expect(count == 4)
            #expect(matches.map(\.printing.name) == ["Héron’s Lantern \(number)"])
            collection.filters = CollectionFilters()

            let writeStart = ContinuousClock.now
            let allocated = try await store.update(
                current.id, .move(.deck(deck.id)), matchingRevision: current.sync.revision
            )
            times.update.append(writeStart.duration(to: .now))
            #expect(allocated.location == .deck(deck.id))
            #expect(allocated.id == original.id)
            current = try await store.update(
                allocated.id, .move(.collection), matchingRevision: allocated.sync.revision
            )

            let moveStart = ContinuousClock.now
            let moved = try await collection.move(current, to: .deck(deck.id))
            times.move.append(moveStart.duration(to: .now))
            #expect(moved.id == original.id)
            #expect(collection.count(at: .collection) == 8_999)
            #expect(collection.count(at: .deck(deck.id)) == 101)
            #expect(collection.copyCount == 10_000)
            #expect(!collection.needsRefresh)

            let deckStart = ContinuousClock.now
            await decks.reload()
            let counts = decks.decks.map(\.cards.count)
            times.counts.append(deckStart.duration(to: .now))
            #expect(!decks.needsReload)
            #expect(counts.sorted() == Array(repeating: 100, count: 9) + [101])
            let changed = try #require(decks.deck(deck.id))
            #expect(changed.commanderCount == 1)
            #expect(changed.cards.filter { $0.id == original.id }.count == 1)
            #expect(decks.available.count == 8_999)
            #expect(!decks.available.contains { $0.id == original.id })

            let availableStart = ContinuousClock.now
            let candidates = decks.available(matching: query)
            times.availableSearch.append(availableStart.duration(to: .now))
            #expect(candidates.count == (index == 0 ? 3 : 4))
            #expect(candidates.allSatisfy { $0.printing.name == "Héron’s Lantern \(number)" })
            #expect(!candidates.contains { $0.id == original.id })

            let undone = try await collection.undoMove()
            current = try #require(undone)
            #expect(current.id == original.id)
            #expect(current.location == .collection)
            #expect(collection.count(at: .collection) == 9_000)
            #expect(collection.count(at: .deck(deck.id)) == 100)
        }
        let copies = try await store.copies(of: nil, includeDeleted: true)
        #expect(copies.count == 10_000)
        #expect(Set(copies.map(\.id)).count == 10_000)
        #expect(copies.filter { $0.id == original.id } == [current])
        try times.verify()
    }

    private static func populate(_ store: AppDatabase) async throws -> (Deck, OwnedCardCopy) {
        var decks: [Deck] = []
        for index in 0..<10 {
            let deck = try await store.createDeck(named: "Example deck \(index)")
            decks.append(deck)
        }
        var target: OwnedCardCopy?
        for number in 0..<2_500 {
            let card = CardPrinting.fixture(
                name: "Héron’s Lantern \(number)", setCode: "S0\(number / 250)", number: "\(number % 250 + 1)",
                finishes: [.nonfoil, .foil, .etched]
            )
            let finish = CardFinish.allCases[number % CardFinish.allCases.count]
            let condition = CardCondition.allCases[(number / 3) % CardCondition.allCases.count]
            let loose = try await store.add(
                card, finish: finish, condition: condition, to: .collection, quantity: number < 1_000 ? 3 : 4
            )
            if number == 2_499 { target = loose.first }
            if number < 1_000 {
                let filed = try await store.add(
                    card, finish: finish, condition: condition, to: .deck(decks[number / 100].id), quantity: 1
                )
                if number.isMultiple(of: 100), let commander = filed.first {
                    _ = try await store.update(commander.id, .commander(true))
                }
            }
        }
        let selected = try #require(target)
        return (decks[0], selected)
    }
}
