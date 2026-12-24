import Foundation
import GRDB
import Testing
@testable import Bowerkeep

struct CatalogCacheTests {
    private func catalog(_ store: AppDatabase, _ stub: CatalogStub, at seconds: TimeInterval = 0) -> any CardCatalog {
        ScryfallCatalog(
            client: ScryfallClient(transport: stub, clock: stub),
            cache: store, now: { Date(timeIntervalSinceReferenceDate: seconds) }
        )
    }

    @Test(arguments: ["v1-inventory", "v2-indexes"])
    func upgradeRetainsPrintingsAndAddsPersistentFuzzyLookups(_ version: String) async throws {
        let queue = try DatabaseQueue()
        try AppDatabase.migrations.migrate(queue, upTo: version)
        let held = CardPrinting.fixture(number: "96")
        try await queue.write { db in try InventoryRows.insertPrinting(held, in: db) }
        let database = try AppDatabase(store: queue)
        let id = UUID()
        let stub = CatalogStub([CatalogStub.reply(CatalogStub.card(id))])
        let response = try await catalog(database, stub).fuzzy(name: "  Dwn & Dusk ")
        let printing = try #require(response.printings.first)
        #expect(printing.id == id)
        #expect(printing.setCode == "TST")
        #expect(printing.setName == "Test Edition")
        #expect(printing.collectorNumber == "42a")
        #expect(printing.name == "Dawn & Dusk")
        #expect(printing.finishes == [.foil, .etched])
        #expect(printing.language == "en")
        #expect(printing.releaseYear == 2002)
        #expect(printing.frame == "1997")
        #expect(printing.imageURL?.host == "cards.scryfall.io")
        #expect(!response.isStale)
        #expect(response.warning == nil)

        let reopened = try AppDatabase(store: queue)
        let fresh = catalog(reopened, stub, at: 86_399)
        let fuzzy = try await fresh.fuzzy(name: "dwn & dusk")
        let exact = try await fresh.exact(setCode: "tst", collectorNumber: "42a")
        let batch = try await fresh.batch(ids: [id, id])
        #expect(fuzzy == response)
        #expect(exact == response)
        #expect(batch == response)
        let attempts = await stub.requests.count
        #expect(attempts == 1)
        let preserved = try await queue.read { db in try InventoryRows.printing(id: held.id, in: db) }
        #expect(preserved == held)
    }

    @Test func expiredEntryRefreshesAtOneDayAndKeepsCopyIdentity() async throws {
        let database = try AppDatabase()
        let id = UUID()
        let initial = CatalogStub.card(id)
        let revision = initial.replacingOccurrences(of: "Test Edition", with: "Updated Edition")
        let stub = CatalogStub([CatalogStub.reply(initial), CatalogStub.reply(revision)])
        let result = try await catalog(database, stub).exact(setCode: "tst", collectorNumber: "42a")
        let card = try #require(result.printings.first)
        let owned = try await database.add(card, finish: .etched, condition: .played, to: .collection, quantity: 1)
        let refreshed = try await catalog(database, stub, at: 86_400).exact(setCode: "TST", collectorNumber: "42a")
        #expect(refreshed.printings.first?.setName == "Updated Edition")
        #expect(!refreshed.isStale)
        let offline = try await catalog(database, stub, at: 86_401).batch(ids: [id])
        #expect(offline == refreshed)
        let copies = try await database.copies(of: id, includeDeleted: true)
        #expect(copies == owned)
        let attempts = await stub.requests.count
        #expect(attempts == 2)
    }

    @Test func staleLookupRetainsItsFailureReasonAndOriginalExpiry() async throws {
        let database = try AppDatabase()
        let card = CatalogStub.card(UUID())
        let initial = try await catalog(database, CatalogStub([CatalogStub.reply(card)]))
            .exact(setCode: "tst", collectorNumber: "42a")
        let cases: [([HTTPResponse], CatalogError)] = [
            ([CatalogStub.reply("{")], .malformed),
            ([CatalogStub.reply("{}", status: 404)], .notFound),
            ([CatalogStub.reply("{}", status: 429)], .throttled),
            ([], .unavailable)
        ]
        for (responses, reason) in cases {
            let stub = CatalogStub(responses)
            let fallback = try await catalog(database, stub, at: 100_000)
                .exact(setCode: "tst", collectorNumber: "42a")
            #expect(fallback.printings == initial.printings)
            #expect(fallback.isStale)
            #expect(fallback.warning == reason)
            let attempts = await stub.requests.count
            #expect(attempts == 1)
        }
    }

    @Test func batchOnlyRequestsMissingIDsAndPreservesOrderOnPartialFailure() async throws {
        let database = try AppDatabase()
        let first = UUID()
        let second = UUID()
        let missing = UUID()
        let stub = CatalogStub([
            CatalogStub.reply(CatalogStub.card(first)),
            CatalogStub.list([CatalogStub.card(second, number: "8")], missing: [missing])
        ])
        let service = catalog(database, stub)
        _ = try await service.exact(setCode: "TST", collectorNumber: "42a")
        let mixed = try await service.batch(ids: [second, missing, first, second])
        #expect(mixed.printings.map(\.id) == [second, first])
        #expect(mixed.warning == .notFound)
        let requests = await stub.requests
        try #require(requests.count == 2)
        let body = try #require(requests.last?.httpBody)
        let json = try JSONDecoder().decode([String: [[String: UUID]]].self, from: body)
        #expect(json["identifiers"] == [["id": second], ["id": missing]])
        let fallback = try await catalog(database, stub, at: 90_000).batch(ids: [first, second, first])
        #expect(fallback.printings.map(\.id) == [first, second])
        #expect(fallback.warning == .unavailable)
        #expect(fallback.isStale)
    }

    @Test func doubleFacedCardsUseFrontArtAndBothNames() async throws {
        let database = try AppDatabase()
        let id = UUID()
        let oracle = UUID()
        let body = """
            {"object":"card","id":"\(id)","oracle_id":"\(oracle)","lang":"en",
             "name":"Day // Night","set":"tst","set_name":"Test Edition","collector_number":"9",
             "finishes":["nonfoil"],"games":["paper"],"card_faces":[
                {"name":"Day","type_line":"Land","image_uris":{"normal":"https://cards.scryfall.io/front.jpg"}},
                {"name":"Night","type_line":"Creature","image_uris":{"normal":"https://cards.scryfall.io/back.jpg"}}
             ]}
            """
        let stub = CatalogStub([CatalogStub.reply(body)])
        let result = try await catalog(database, stub).fuzzy(name: "Day")
        let card = try #require(result.printings.first)
        #expect(card.oracleID == oracle)
        #expect(card.faceNames == ["Day", "Night"])
        #expect(card.typeLine == "Land // Creature")
        #expect(card.imageURL?.lastPathComponent == "front.jpg")
        let again = try await catalog(database, stub).batch(ids: [id])
        #expect(result == again)
    }

    @Test func noCacheDistinguishesEmptyResultsFromAnOutage() async throws {
        let database = try AppDatabase()
        let stub = CatalogStub([CatalogStub.reply("{}", status: 404)])
        let service = catalog(database, stub)
        let result = try await service.fuzzy(name: "Missing Archive")
        #expect(result.printings.isEmpty)
        #expect(!result.isStale)
        #expect(result.warning == .notFound)
        await #expect(throws: CatalogError.unavailable) { try await service.fuzzy(name: "Another") }
    }

    @Test func mismatchedRefreshCannotChangeAnOwnedPrintingOrItsTimestamp() async throws {
        let database = try AppDatabase()
        let id = UUID()
        let initial = CatalogStub.card(id)
        let stub = CatalogStub([
            CatalogStub.reply(initial),
            CatalogStub.list([CatalogStub.card(id, number: "9")])
        ])
        let result = try await catalog(database, stub).exact(setCode: "tst", collectorNumber: "42a")
        let card = try #require(result.printings.first)
        let owned = try await database.add(card, finish: .foil, condition: .nearMint, to: .collection, quantity: 2)
        let fallback = try await catalog(database, stub, at: 90_000).batch(ids: [id])
        #expect(fallback.printings == [card])
        #expect(fallback.warning == .malformed)
        #expect(fallback.isStale)
        let again = try await catalog(database, stub, at: 90_001).batch(ids: [id])
        #expect(again.isStale)
        #expect(again.warning == .unavailable)
        let inventory = try await database.groups(matching: .init())
        #expect(inventory.map(\.printing) == [card])
        let stored = try await database.copies(of: id, includeDeleted: true)
        #expect(Set(stored) == Set(owned))
    }

    @Test func malformedFinishesCannotBecomeAConfidentPrinting() async throws {
        let database = try AppDatabase()
        let card = CatalogStub.card(UUID()).replacingOccurrences(of: #""etched""#, with: #""unknown""#)
        let stub = CatalogStub([CatalogStub.reply(card)])
        let service = catalog(database, stub)
        await #expect(throws: CatalogError.malformed) {
            try await service.exact(setCode: "TST", collectorNumber: "42a")
        }
        await #expect(throws: CatalogError.unavailable) {
            try await service.exact(setCode: "TST", collectorNumber: "42a")
        }
    }
}
