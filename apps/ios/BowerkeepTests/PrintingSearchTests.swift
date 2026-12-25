import Foundation
import GRDB
import Testing
@testable import Bowerkeep

struct PrintingSearchTests {
    private let oracle = UUID()

    private func card(_ id: UUID, number: String = "42a", withOracle: Bool = true) -> String {
        let json = CatalogStub.card(id, number: number)
        if !withOracle { return json }
        return json.replacingOccurrences(of: "\"object\":\"card\"", with: """
            "object":"card","oracle_id":"\(oracle.uuidString)"
            """)
    }

    private func list(_ cards: [String], total: Int, more: Bool = false) -> HTTPResponse {
        CatalogStub.reply("""
            {"object":"list","has_more":\(more),"total_cards":\(total),"data":[\(cards.joined(separator: ","))]}
            """)
    }

    private func catalog(_ store: AppDatabase, _ stub: CatalogStub, at seconds: TimeInterval = 0) -> ScryfallCatalog {
        ScryfallCatalog(
            client: ScryfallClient(transport: stub, clock: stub), cache: store,
            now: { Date(timeIntervalSinceReferenceDate: seconds) }
        )
    }

    private func evidence(_ title: String = "Dawn & Dusk") -> CardEvidence {
        CardTextParser.parse([
            OCRLine(.title, title, confidence: 1), OCRLine(.footer, "R 0042a", confidence: 1),
            OCRLine(.footer, "TST • EN", confidence: 1)
        ])
    }

    @Test func aRealCatalogueWithScriptedTransportStopsAtExactAndOtherwiseFallsBackToFuzzy() async throws {
        let id = UUID()
        let reply = CatalogStub.reply(card(id))
        let exact = CatalogStub([reply])
        let resolver = PrintingResolver(catalog: catalog(try AppDatabase(), exact))
        let decision = try await resolver.recognize(evidence())
        guard case let .chooseFinish(printing, choices) = decision else {
            Issue.record("Both supported finishes should be offered before filing")
            return
        }
        #expect(printing.id == id)
        #expect(choices == [.foil, .etched])
        let exactPaths = await exact.requests.compactMap { $0.url?.path }
        #expect(exactPaths == ["/cards/tst/42a/en"])

        let fallback = CatalogStub([CatalogStub.reply("{}", status: 404), reply, list([card(id)], total: 1)])
        let other = PrintingResolver(catalog: catalog(try AppDatabase(), fallback))
        let result = try await other.recognize(evidence("Dawn & Dsk"))
        let review = try #require(result.reviewDetails)
        #expect(review.candidates.map(\.id) == [id])
        let paths = await fallback.requests.compactMap { $0.url?.path }
        #expect(Array(paths.prefix(2)) == ["/cards/tst/42a/en", "/cards/named"])
    }

    @Test(arguments: ["v1-inventory", "v2-indexes", "v3-catalogue"])
    func completeSearchIsPagedAndReusableAfterUpgradeAndReopen(_ version: String) async throws {
        let queue = try DatabaseQueue()
        try AppDatabase.migrations.migrate(queue, upTo: version)
        let existing = CardPrinting.fixture(number: "001")
        try await queue.write { db in try InventoryRows.insertPrinting(existing, in: db) }
        let store = try AppDatabase(store: queue)
        let a = UUID()
        let b = UUID()
        let stub = CatalogStub([
            CatalogStub.reply(card(a)),
            list([card(a)], total: 2, more: true),
            list([card(b, number: "59")], total: 2)
        ])
        let service = catalog(store, stub)
        let named = try await service.fuzzy(name: "Dawn & Dusk")
        let seed = try #require(named.printings.first)
        let resolver = PrintingResolver(catalog: service)
        let decision = try await resolver.viewAllPrintings(of: seed, for: evidence())
        let review = try #require(decision.reviewDetails)
        #expect(review.reason == .manual)
        #expect(review.candidates.map(\.id) == [a, b])
        #expect(!review.isStale)
        #expect(review.warning == nil)
        let requests = await stub.requests
        try #require(requests.count == 3)
        let times = await stub.times
        #expect(times == [.zero, .milliseconds(150), .milliseconds(300)])
        for index in 1...2 {
            let url = try #require(requests[index].url)
            #expect(url.host == "api.scryfall.com")
            #expect(url.path == "/cards/search")
            let items = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []
            #expect(items.contains(URLQueryItem(name: "unique", value: "prints")))
            #expect(items.contains(URLQueryItem(name: "include_variations", value: "true")))
            #expect(items.contains(URLQueryItem(name: "page", value: String(index))))
            let query = try #require(items.first(where: { $0.name == "q" })?.value)
            #expect(query.lowercased().contains("oracleid:" + oracle.uuidString.lowercased()))
            #expect(query.contains("game:paper"))
            #expect(query.contains("lang:en"))
        }
        let reopened = try AppDatabase(store: queue)
        let offline = CatalogStub()
        let recent = catalog(reopened, offline, at: 86_399)
        let again = try await recent.allPrintings(of: seed)
        #expect(Set(again.printings.map(\.id)) == [a, b])
        #expect(!again.isStale)
        #expect(again.warning == nil)
        let alsoExact = try await recent.exact(setCode: "TST", collectorNumber: "59")
        #expect(alsoExact.printings.map(\.id) == [b])
        let count = await offline.requests.count
        #expect(count == 0)
        let market = try await reopened.marketSnapshot(for: [b], at: Date(timeIntervalSinceReferenceDate: 1))
        #expect(market.value(for: b, finish: .etched).price?.usdMinorUnits == 201)
        let stale = try await catalog(reopened, offline, at: 86_400).allPrintings(of: seed)
        #expect(stale.isStale)
        #expect(stale.warning == .unavailable)
        #expect(Set(stale.printings.map(\.id)) == [a, b])
        let afterExpiry = await offline.requests.count
        #expect(afterExpiry == 1)
        let original = try await queue.read { db in try InventoryRows.printing(id: existing.id, in: db) }
        #expect(original == existing)
        let inventory = try await reopened.copies(of: nil, includeDeleted: true)
        #expect(inventory.isEmpty)
    }

    @Test func theFullListCanRescueAColdFuzzyResultUsingCollectorClues() async throws {
        let first = UUID()
        let matched = UUID()
        let stub = CatalogStub([
            CatalogStub.reply(card(first, number: "17")),
            list([card(first, number: "17"), card(matched)], total: 2)
        ])
        let resolver = PrintingResolver(catalog: catalog(try AppDatabase(), stub))
        let old = CardTextParser.parse([
            OCRLine(.title, "Dawn & Dusk", confidence: 0.96),
            OCRLine(.footer, "042a/210 © 2002", confidence: 0.94)
        ])
        let decision = try await resolver.recognize(old)
        let review = try #require(decision.reviewDetails)
        #expect(review.candidates.map(\.id) == [matched, first])
        let paths = await stub.requests.compactMap { $0.url?.path }
        #expect(paths == ["/cards/named", "/cards/search"])
    }

    @Test func twoIndividuallyCachedEditionsDoNotHideTheMatchingOldPrinting() async throws {
        let store = try AppDatabase()
        let a = UUID()
        let b = UUID()
        let old = UUID()
        let known = [card(a, number: "14"), card(b, number: "59")]
        let stub = CatalogStub([CatalogStub.list(known), list(known + [card(old)], total: 3)])
        let service = catalog(store, stub)
        _ = try await service.batch(ids: [a, b])
        let input = CardTextParser.parse([
            OCRLine(.title, "Dawn & Dusk", confidence: 0.96),
            OCRLine(.footer, "042a/210 © 2002", confidence: 0.94)
        ])
        let decision = try await PrintingResolver(catalog: service).recognize(input)
        let review = try #require(decision.reviewDetails)
        #expect(review.candidates.map(\.id) == [old, a, b])
        let paths = await stub.requests.compactMap { $0.url?.path }
        #expect(paths == ["/cards/collection", "/cards/search"])
    }

    @Test func missingOracleIdentityUsesAnExactQuotedNameAndValidatesTheResponse() async throws {
        let a = UUID()
        let b = UUID()
        let source = card(a, withOracle: false)
        let stub = CatalogStub([
            CatalogStub.reply(source),
            list([source, card(b, number: "60", withOracle: false)], total: 2)
        ])
        let service = catalog(try AppDatabase(), stub)
        let named = try await service.fuzzy(name: "Dawn & Dusk")
        let seed = try #require(named.printings.first)
        let result = try await service.allPrintings(of: seed)
        #expect(Set(result.printings.map(\.id)) == [a, b])
        let requests = await stub.requests
        let url = try #require(requests.last?.url)
        let query = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems
        #expect(query?.first(where: { $0.name == "q" })?.value?.contains("!\"Dawn & Dusk\"") == true)
    }

    @Test func partialRepeatedAndUnrelatedPagesCannotPoisonTheCache() async throws {
        let seedID = UUID()
        let b = UUID()
        let seedCard = card(seedID)
        let second = card(b, number: "21")
        let unrelated = second.replacingOccurrences(of: oracle.uuidString, with: UUID().uuidString)
        let firstPage = list([second], total: 2, more: true)
        for replies in [
            [firstPage, list([second], total: 2)],
            [firstPage, list([seedCard], total: 3)],
            [firstPage, list([], total: 2, more: true)],
            [list([seedCard, unrelated], total: 2)],
            [list([second], total: 2)],
            [firstPage, CatalogStub.reply("{}", status: 404)]
        ] {
            let store = try AppDatabase()
            let stub = CatalogStub([CatalogStub.reply(seedCard)] + replies)
            let service = catalog(store, stub)
            let named = try await service.fuzzy(name: "Dawn & Dusk")
            let seed = try #require(named.printings.first)
            let fallback = try await service.allPrintings(of: seed)
            #expect(fallback.warning == .malformed)
            #expect(fallback.printings == [seed])
            let cached = try await store.cachedPrintings(for: .ids([b]))
            #expect(cached.isEmpty)
            let clean = CatalogStub([list([seedCard, second], total: 2)])
            let restored = try await catalog(store, clean).allPrintings(of: seed)
            #expect(restored.warning == nil)
            #expect(Set(restored.printings.map(\.id)) == [seedID, b])
            let attempts = await clean.requests.count
            #expect(attempts == 1)
        }
    }

    @Test func contradictoryCatalogueFacesNeverBypassReviewEvenWithAnExactPrintedTitle() async throws {
        let names = ["Dawn", "Dusk"]
        for faces in [["Another Dawn", "Dusk"], ["Dusk", "Dawn"], ["Dawn"], ["Dawn", "Dusk", "A third"]] {
            let payload = faces.map { #"{"name":"\#($0)"}"# }.joined(separator: ",")
            let json = card(UUID())
                .replacingOccurrences(of: "Dawn & Dusk", with: "Dawn // Dusk")
                .replacingOccurrences(of: "\"object\":\"card\"", with: """
                    "object":"card","card_faces":[\(payload)]
                    """)
            let stub = CatalogStub([CatalogStub.reply(json)])
            let resolver = PrintingResolver(catalog: catalog(try AppDatabase(), stub))
            for (title, face) in [
                ("Dawn // Dusk", OCRLine.Face.front), (names[0], .front), ("Another Dawn", .front),
                (names[1], .back), (names[0], .back)
            ] {
                let input = CardTextParser.parse([
                    OCRLine(.title, title, confidence: 1, face: face),
                    OCRLine(.footer, "R 0042a", confidence: 1, face: face),
                    OCRLine(.footer, "TST • EN", confidence: 1, face: face)
                ], face: face)
                let decision = try await resolver.recognize(input)
                #expect(decision.reviewDetails != nil, "\(title) must not confirm inconsistent face data")
            }
        }
    }

    @Test func contradictoryFacesCannotReplaceAnEarlierPrintingOrRenewItsSearch() async throws {
        let store = try AppDatabase()
        let id = UUID()
        let source = card(id).replacingOccurrences(of: "Dawn & Dusk", with: "Dawn // Dusk")
        func withFaces(_ first: String, _ second: String) -> String {
            source.replacingOccurrences(of: "\"object\":\"card\"", with: """
                "object":"card","card_faces":[{"name":"\(first)"},{"name":"\(second)"}]
                """)
        }
        let valid = withFaces("Dawn", "Dusk")
        let broken = withFaces("Dusk", "Dawn")
        let first = CatalogStub([CatalogStub.reply(valid), list([valid], total: 1)])
        let service = catalog(store, first)
        let initial = try await service.exact(setCode: "TST", collectorNumber: "42a")
        let seed = try #require(initial.printings.first)
        let complete = try await service.allPrintings(of: seed)
        #expect(complete.warning == nil)
        #expect(complete.printings == [seed])
        let stub = CatalogStub([
            list([broken], total: 1), CatalogStub.reply(broken),
            CatalogStub.list([broken]), CatalogStub.reply(broken)
        ])
        let later = catalog(store, stub, at: 86_400)
        let editions = try await later.allPrintings(of: seed)
        let exact = try await later.exact(setCode: "TST", collectorNumber: "42a")
        let batch = try await later.batch(ids: [id])
        let named = try await later.fuzzy(name: seed.name)
        for response in [editions, exact, batch, named] {
            #expect(response.warning == .malformed)
            #expect(response.isStale)
            #expect(response.printings == [seed])
        }
        let cached = try await store.cachedPrintings(for: .editions(seed))
        #expect(cached.map(\.printing) == [seed])
        #expect(cached.first?.cachedAt == Date(timeIntervalSinceReferenceDate: 0))
        let byID = try await store.cachedPrintings(for: .ids([id]))
        #expect(byID.first?.cachedAt == Date(timeIntervalSinceReferenceDate: 0))
        let calls = await stub.requests.count
        #expect(calls == 4)
    }

    @Test func viewAllRetainsIndividualCacheHitsOfflineAndStillFetchesTheFullSearchOnReconnect() async throws {
        let store = try AppDatabase()
        let a = UUID()
        let b = UUID()
        let c = UUID()
        let different = UUID()
        let sibling = card(b, number: "59")
        let unrelated = card(different, number: "61").replacingOccurrences(
            of: oracle.uuidString, with: UUID().uuidString
        )
        let initial = CatalogStub([CatalogStub.list([card(a), sibling, unrelated])])
        let known = try await catalog(store, initial).batch(ids: [a, b, different])
        let seed = try #require(known.printings.first(where: { $0.id == a }))
        let offline = CatalogStub()
        let resolver = PrintingResolver(catalog: catalog(store, offline))
        let decision = try await resolver.viewAllPrintings(of: seed, for: evidence())
        let review = try #require(decision.reviewDetails)
        #expect(review.warning == .unavailable)
        #expect(review.isStale)
        #expect(review.candidates.map(\.id) == [a, b])
        let incomplete = try await store.cachedPrintings(for: .editions(seed))
        #expect(incomplete.isEmpty)

        let online = CatalogStub([list([card(a), sibling, card(c, number: "75")], total: 3)])
        let complete = try await catalog(store, online).allPrintings(of: seed)
        #expect(complete.warning == nil)
        #expect(!complete.isStale)
        #expect(Set(complete.printings.map(\.id)) == [a, b, c])
        let lookups = await online.requests.count
        #expect(lookups == 1)
    }

    @Test(arguments: [true, false])
    func viewAllCannotHideANewlyCachedEditionBehindAFreshSearch(_ withOracle: Bool) async throws {
        let store = try AppDatabase()
        let a = UUID()
        let b = UUID()
        let c = UUID()
        let first = card(a, withOracle: withOracle)
        let initial = [first, card(b, number: "59", withOracle: withOracle)]
        let extra = card(c, number: "60", withOracle: withOracle)
        let source = CatalogStub([CatalogStub.reply(first), list(initial, total: 2)])
        let service = catalog(store, source)
        let named = try await service.fuzzy(name: "Dawn & Dusk")
        let seed = try #require(named.printings.first)
        let complete = try await service.allPrintings(of: seed)
        #expect(Set(complete.printings.map(\.id)) == [a, b])
        let update = CatalogStub([CatalogStub.list([extra])])
        let learned = try await catalog(store, update, at: 100).batch(ids: [c])
        #expect(learned.printings.map(\.id) == [c])

        let offline = CatalogStub()
        let oldPage = CatalogStub([list(initial, total: 2)])
        for (stub, warning) in [(offline, CatalogError.unavailable), (oldPage, CatalogError.malformed)] {
            let result = try await catalog(store, stub, at: 200).allPrintings(of: seed)
            #expect(Set(result.printings.map(\.id)) == [a, b, c])
            #expect(result.warning == warning)
            #expect(result.isStale)
            let calls = await stub.requests.count
            #expect(calls == 1)
            let saved = try await store.cachedPrintings(for: .editions(seed))
            #expect(saved.allSatisfy { $0.cachedAt == Date(timeIntervalSinceReferenceDate: 0) })
            #expect(Set(saved.map(\.printing.id)) == [a, b])
        }

        let reconnect = CatalogStub([list(initial + [extra], total: 3)])
        let current = try await catalog(store, reconnect, at: 300).allPrintings(of: seed)
        #expect(Set(current.printings.map(\.id)) == [a, b, c])
        #expect(current.warning == nil)
        #expect(!current.isStale)
        let recent = CatalogStub()
        let reused = try await catalog(store, recent, at: 400).allPrintings(of: seed)
        #expect(reused.printings == current.printings)
        #expect(reused.warning == nil)
        let traffic = await recent.requests.count
        #expect(traffic == 0)
    }

    /// Install the second result at the HTTP suspension point without timers or a live request.
    private struct InterleavedLookup: HTTPTransport {
        let store: AppDatabase
        let simultaneous: CardPrinting
        let reply: HTTPResponse

        func send(_ request: URLRequest) async throws -> HTTPResponse {
            guard request.url?.path == "/cards/tst/42a/en" else { throw CatalogError.invalidQuery }
            try await store.cachePrintings([simultaneous], alias: nil, at: Date(timeIntervalSinceReferenceDate: 0))
            return reply
        }
    }

    @Test func anInterleavedCacheWriteCannotMakeTwoExactMatchesLookUnique() async throws {
        let store = try AppDatabase()
        let a = UUID()
        let competing = CardPrinting.fixture(name: "Dawn & Dusk", finishes: [.nonfoil])
        let body = card(a).replacingOccurrences(of: #"["foil","etched"]"#, with: #"["foil"]"#)
        let transport = InterleavedLookup(store: store, simultaneous: competing, reply: CatalogStub.reply(body))
        let service = ScryfallCatalog(
            client: ScryfallClient(transport: transport, clock: CatalogStub()),
            cache: store, now: { Date(timeIntervalSinceReferenceDate: 0) }
        )
        let result = try await PrintingResolver(catalog: service).recognize(evidence())
        let review = try #require(result.reviewDetails)
        #expect(review.reason == .ambiguous)
        #expect(Set(review.candidates.map(\.id)) == [a, competing.id])
        let copies = try await store.copies(of: nil, includeDeleted: true)
        #expect(copies.isEmpty)
    }
}

extension PrintingSearchTests {
    @MainActor
    @Test func anEmptyReviewCanExpandAColdNameResultWithoutPreselectingTheFirstEdition() async throws {
        let id = UUID()
        let otherID = UUID()
        let store = try AppDatabase()
        let stub = CatalogStub([
            CatalogStub.reply(card(id)),
            list([card(id), card(otherID, number: "59")], total: 2)
        ])
        let service = catalog(store, stub)
        let access = AppServices(database: store, cards: CatalogStub(), rates: CatalogStub(), isExpensive: { true })
        let session = ScanSessionModel(
            repository: store, recognizer: PrintingResolver(catalog: service), valuation: access.valuation
        )
        await session.prepare()
        let event = UUID()
        await session.accept(CardEvidence(face: .front), captureID: event)
        try #require(session.review?.candidates.isEmpty == true)
        let search = ManualSearchModel(catalog: service)
        search.query = "Dawn & Dusk"
        await search.search()
        #expect(search.matches.map(\.id) == [id])
        let first = try #require(search.matches.first)
        await search.viewAllPrintings(of: first)
        #expect(Set(search.matches.map(\.id)) == [id, otherID])
        #expect(!search.stale)
        #expect(search.message == nil)
        #expect(session.count == 0)
        #expect(session.review?.candidates.isEmpty == true)
        let selected = try #require(search.matches.first { $0.id == otherID })
        await session.selectManually(selected)
        #expect(session.finishPrinting?.id == otherID)
        #expect(session.count == 0)
        await session.chooseFinish(.etched)
        let copies = try await store.copies(of: nil, includeDeleted: false)
        #expect(copies.map(\.id) == [event])
        #expect(copies.map(\.printingID) == [otherID])
        #expect(copies.map(\.finish) == [.etched])
        let paths = await stub.requests.map(\.url?.path)
        #expect(paths == ["/cards/named", "/cards/search"])
    }
}
