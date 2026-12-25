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

    @Test func aKnownEnglishTitleFindsEveryCachedPrintingWithoutAnotherRequest() async throws {
        let database = try AppDatabase()
        let first = UUID()
        let second = UUID()
        let stub = CatalogStub([CatalogStub.list([
            CatalogStub.card(first, number: "1"), CatalogStub.card(second, number: "2")
        ])])
        let initial = catalog(database, stub)
        _ = try await initial.batch(ids: [second, first])
        let fresh = try await initial.fuzzy(name: "  DAWN & DUSK ")
        #expect(fresh.printings.map(\.id) == [first, second])
        #expect(!fresh.isStale)
        let attempts = await stub.requests.count
        #expect(attempts == 1)

        let offline = try await catalog(database, stub, at: 86_400).fuzzy(name: "Dawn & Dusk")
        #expect(offline.printings == fresh.printings)
        #expect(offline.isStale)
        #expect(offline.warning == .unavailable)
    }

    @Test func refreshingByIDDoesNotRenewAnOldFuzzyAlias() async throws {
        let database = try AppDatabase()
        let id = UUID()
        let card = CatalogStub.card(id)
        let stub = CatalogStub([CatalogStub.reply(card), CatalogStub.list([card])])
        let initial = try await catalog(database, stub).fuzzy(name: "Dwn & Dsk")
        let later = catalog(database, stub, at: 86_400)
        let batch = try await later.batch(ids: [id])
        #expect(!batch.isStale)
        let fuzzy = try await later.fuzzy(name: "dwn & dsk")
        #expect(fuzzy.printings == initial.printings)
        #expect(fuzzy.isStale)
        #expect(fuzzy.warning == .unavailable)
    }

    @Test func batchKeepsCompletedPagesWhenTheNextPageIsThrottled() async throws {
        let database = try AppDatabase()
        let ids = (0..<76).map { _ in UUID() }
        let first = Array(ids.prefix(75))
        let stub = CatalogStub([
            CatalogStub.list(first.enumerated().map { CatalogStub.card($0.element, number: String($0.offset)) }),
            CatalogStub.reply("{}", status: 429)
        ])
        let response = try await catalog(database, stub).batch(ids: ids + first)
        #expect(response.printings.map(\.id) == first)
        #expect(response.warning == .throttled)
        let stored = try await catalog(database, stub).batch(ids: first)
        #expect(stored.printings == response.printings)
        #expect(stored.warning == nil)
        let attempts = await stub.requests.count
        #expect(attempts == 2)
    }

    @Test func aRefreshNormalizesCaseWithoutChangingTheOwnedPrinting() async throws {
        let database = try AppDatabase()
        let id = UUID()
        let original = CardPrinting(
            id: id, oracleID: nil, name: "Dawn & Dusk", setCode: "tst", setName: "Test Edition",
            collectorNumber: "42A", language: "en", typeLine: "Artifact", finishes: [.foil, .etched], imageURL: nil
        )
        let owned = try await database.add(original, finish: .foil, condition: .played, to: .collection, quantity: 1)
        let stub = CatalogStub([CatalogStub.reply(CatalogStub.card(id))])
        let service = catalog(database, stub)
        let result = try await service.exact(setCode: "TST", collectorNumber: "42A")
        #expect(!result.isStale)
        #expect(result.warning == nil)
        let normalized = try #require(result.printings.first)
        #expect(normalized.id == id)
        #expect(normalized.setCode == "TST")
        #expect(normalized.collectorNumber == "42a")
        let cached = try await service.batch(ids: [id])
        #expect(cached == result)
        let attempts = await stub.requests.count
        #expect(attempts == 1)
        let stored = try await database.copies(of: id, includeDeleted: true)
        #expect(stored == owned)
        _ = try await database.add(normalized, finish: .foil, condition: .played, to: .collection, quantity: 1)
        _ = try await database.add(original, finish: .foil, condition: .played, to: .collection, quantity: 1)
        let groups = try await database.groups(matching: .init())
        #expect(groups.map(\.printing) == [normalized])
        #expect(groups.map(\.quantity) == [3])
    }

    @Test(arguments: ["Test Edition", "Artifact", "1997", "2002-04-05"])
    func blankMetadataDoesNotReplaceUsableCachedFields(_ field: String) async throws {
        let body = CatalogStub.card(UUID())
        let invalid = body.replacingOccurrences(of: field, with: "   ")
        try await verifyRejectedRefresh(body, invalid: invalid)
    }

    @Test(arguments: ["bad-date", "1999-bad", "2001-02-29", "2002-04-05extra", "2002-2-03"])
    func invalidReleaseDatesKeepTheCachedYearAndExpiry(_ date: String) async throws {
        let body = CatalogStub.card(UUID())
        try await verifyRejectedRefresh(body, invalid: body.replacingOccurrences(of: "2002-04-05", with: date))
    }

    @Test(arguments: ["not-a-url", "http://cards.scryfall.io/a.jpg", "https://example.invalid/a.jpg"])
    func invalidImageReferencesKeepTheCachedArtworkAndExpiry(_ url: String) async throws {
        let id = UUID()
        let body = CatalogStub.card(id)
        let original = "https://cards.scryfall.io/normal/front/a/b/\(id.uuidString).jpg"
        try await verifyRejectedRefresh(body, invalid: body.replacingOccurrences(of: original, with: url))
    }

    @Test func absentOptionalMetadataIsValidAndLeapDayHasAReleaseYear() async throws {
        let first = CatalogStub.card(UUID()).replacingOccurrences(of: "2002-04-05", with: "2000-02-29")
        let second = """
            {"object":"card","id":"\(UUID())","name":"Quiet Beginning","lang":"en",
             "set":"tst","set_name":"Test Edition","collector_number":"15",
             "type_line":"Artifact","finishes":["nonfoil"],"games":["paper"]}
            """
        let service = catalog(try AppDatabase(), CatalogStub([CatalogStub.reply(first), CatalogStub.reply(second)]))
        let leap = try await service.exact(setCode: "TST", collectorNumber: "42a")
        #expect(leap.printings.first?.releaseYear == 2000)
        let minimal = try await service.exact(setCode: "TST", collectorNumber: "15")
        let card = try #require(minimal.printings.first)
        #expect(card.releaseYear == nil)
        #expect(card.imageURL == nil)
        #expect(card.frame == nil)
    }

    private func verifyRejectedRefresh(_ body: String, invalid: String) async throws {
        try #require(body != invalid)
        let database = try AppDatabase()
        let stub = CatalogStub([CatalogStub.reply(body), CatalogStub.reply(invalid)])
        let original = try await catalog(database, stub).exact(setCode: "TST", collectorNumber: "42a")
        let later = catalog(database, stub, at: 86_400)
        let failed = try await later.exact(setCode: "TST", collectorNumber: "42a")
        #expect(failed.printings == original.printings)
        #expect(failed.isStale)
        #expect(failed.warning == .malformed)
        let offline = try await later.exact(setCode: "TST", collectorNumber: "42a")
        #expect(offline.printings == original.printings)
        #expect(offline.isStale)
        #expect(offline.warning == .unavailable)
        let attempts = await stub.requests.count
        #expect(attempts == 3)
    }

    @Test func joiningEmptyFaceTypesDoesNotMakeAValidTypeLine() async throws {
        let database = try AppDatabase()
        let body = """
            {"object":"card","id":"\(UUID())","lang":"en","name":"Day // Night",
             "set":"tst","set_name":"Test Edition","collector_number":"9",
             "finishes":["nonfoil"],"games":["paper"],"card_faces":[
                {"name":"Day","type_line":""},{"name":"Night","type_line":"  "}
             ]}
            """
        let service = catalog(database, CatalogStub([CatalogStub.reply(body)]))
        await #expect(throws: CatalogError.malformed) { try await service.fuzzy(name: "Day") }
    }

    @Test func canonicalTitlesUseUnicodeCaseMatchingOffline() async throws {
        let database = try AppDatabase()
        let id = UUID()
        let body = CatalogStub.card(id, name: "Élan of the North")
        let stub = CatalogStub([CatalogStub.reply(body)])
        let service = catalog(database, stub)
        let exact = try await service.exact(setCode: "tst", collectorNumber: "42a")
        for title in ["Élan of the North", "éLAN OF THE NORTH", "E\u{301}lan of the North"] {
            let offline = try await service.fuzzy(name: title)
            #expect(offline == exact)
        }
        let calls = await stub.requests.count
        #expect(calls == 1)
    }

    @Test func mixedAgeCandidatesDoNotRefetchTheSameNameOrRenewStaleData() async throws {
        let database = try AppDatabase()
        let first = UUID()
        let second = UUID()
        let a = CatalogStub.card(first, number: "1")
        let b = CatalogStub.card(second, number: "2")
        let stub = CatalogStub([CatalogStub.list([a, b]), CatalogStub.list([b])])
        _ = try await catalog(database, stub).batch(ids: [first, second])
        let later = catalog(database, stub, at: 86_400)
        _ = try await later.batch(ids: [second])
        for _ in 0..<2 {
            let named = try await later.fuzzy(name: "Dawn & Dusk")
            #expect(named.printings.map(\.id) == [first, second])
            #expect(named.isStale)
            #expect(named.warning == nil)
        }
        let calls = await stub.requests.count
        #expect(calls == 2)
        let old = try await later.exact(setCode: "TST", collectorNumber: "1")
        #expect(old.isStale)
        #expect(old.warning == .unavailable)
    }

    @Test func successfulNameRefreshKeepsOtherPrintingsInStableOrder() async throws {
        let database = try AppDatabase()
        let first = UUID()
        let second = UUID()
        let a = CatalogStub.card(first, number: "1")
        let b = CatalogStub.card(second, number: "2")
        let stub = CatalogStub([CatalogStub.list([a, b]), CatalogStub.reply(b)])
        _ = try await catalog(database, stub).batch(ids: [second, first])
        let later = catalog(database, stub, at: 86_400)
        let refreshed = try await later.fuzzy(name: "Dawn & Dusk")
        let again = try await later.fuzzy(name: "Dawn & Dusk")
        #expect(refreshed.printings.map(\.id) == [first, second])
        #expect(refreshed.isStale)
        #expect(refreshed.warning == nil)
        #expect(again == refreshed)
        let calls = await stub.requests.count
        #expect(calls == 2)
    }
}
