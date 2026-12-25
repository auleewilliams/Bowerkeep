import Foundation
import Testing
@testable import Bowerkeep

/// Scripted exchanges, fictional printings and a fixed date. No wall clock or live network.
struct ValuationTests {
    private let noon = Date(timeIntervalSince1970: 1_704_196_800) // 2024-01-02 12:00 UTC
    private let rateJSON = #"{"date":"2024-01-02","base":"USD","quote":"AUD","rate":1.5}"#

    private func provider(
        _ store: AppDatabase, _ stub: CatalogStub, after seconds: TimeInterval = 0
    ) -> FrankfurterRates {
        let date = noon.addingTimeInterval(seconds)
        return FrankfurterRates(store: store, transport: stub, now: { date })
    }

    private func engine(
        _ store: AppDatabase, cards: CatalogStub, rates: CatalogStub,
        after seconds: TimeInterval = 0, expensive: Bool = false
    ) -> ValuationEngine {
        let date = noon.addingTimeInterval(seconds)
        return ValuationEngine(
            store: store, client: ScryfallClient(transport: cards, clock: cards),
            rates: provider(store, rates, after: seconds), isExpensive: { expensive }, now: { date }
        )
    }

    private func card(_ id: UUID, foil: String = #""1.30""#) -> String {
        CatalogStub.card(id)
            .replacingOccurrences(of: #"["foil","etched"]"#, with: #"["nonfoil","foil","etched"]"#)
            .replacingOccurrences(of: #""usd":null"#, with: #""usd":"0.01""#)
            .replacingOccurrences(of: #""usd_foil":"1.30""#, with: #""usd_foil":\#(foil)"#)
    }

    private func own(_ store: AppDatabase, _ id: UUID, quantity: Int = 1) async throws {
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        let printing = try decoder.decode(ScryfallCard.self, from: Data(card(id).utf8)).printing()
        _ = try await store.add(printing, finish: .foil, condition: .played, to: .collection, quantity: quantity)
    }

    @Test func decimalConversionRoundsOnceAtTheCentAndRejectsInvalidOrOverflowingAmounts() {
        #expect(AUDConversion.minorUnits(usd: 1, rate: 1.5) == 2)
        #expect(AUDConversion.minorUnits(usd: 1, rate: 1.49999) == 1)
        #expect(AUDConversion.minorUnits(usd: 2_675, rate: 1.5) == 4_013)
        #expect(AUDConversion.minorUnits(usd: 0, rate: 1.5) == 0)
        #expect(AUDConversion.minorUnits(usd: -1, rate: 1.5) == nil)
        #expect(AUDConversion.minorUnits(usd: 1, rate: 0) == nil)
        #expect(AUDConversion.minorUnits(usd: 1, rate: .nan) == nil)
        #expect(AUDConversion.minorUnits(usd: Int64.max, rate: 2) == nil)
        #expect(AUDConversion.minorUnits(usd: Int64.max, rate: 1) == Int64.max)
    }

    @Test func ratesUseTheECBPairAndPersistUntilOneFullDayHasElapsed() async throws {
        let path = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: path) }
        let store = try AppDatabase(url: path)
        let stub = CatalogStub([CatalogStub.reply(rateJSON), CatalogStub.reply(rateJSON.replacingOccurrences(of: "1.5", with: "1.61"))])
        let first = try await provider(store, stub).usdToAUD()
        #expect(first.audPerUSD == 1.5)
        #expect(first.source == "Frankfurter (ECB)")
        #expect(first.effectiveAt == Date(timeIntervalSince1970: 1_704_153_600))
        #expect(first.retrievedAt == noon)
        let reopened = try AppDatabase(url: path)
        let hit = try await provider(reopened, stub, after: 86_399).usdToAUD()
        #expect(hit == first)
        let requests = await stub.requests
        #expect(requests.count == 1)
        #expect(requests.first?.url?.absoluteString == "https://api.frankfurter.dev/v2/providers/ecb/rate/usd/aud")
        let next = try await provider(reopened, stub, after: 86_400).usdToAUD()
        #expect(next.audPerUSD == 1.61)
        #expect(next.retrievedAt == noon.addingTimeInterval(86_400))
        let count = await stub.requests.count
        #expect(count == 2)
    }

    @Test(arguments: [
        #"{"base":"USD","quote":"AUD","date":"2024-01-01","rate":1.5}"#,
        #"{"base":"AUD","quote":"USD","date":"2024-01-02","rate":1.5}"#,
        #"{"base":"USD","quote":"EUR","date":"2024-01-02","rate":1.5}"#,
        #"{"base":"USD","quote":"AUD","date":"2024-01-02","rate":0}"#,
        #"{"base":"USD","quote":"AUD","date":"2024-01-02","rate":-1}"#,
        #"{"base":"USD","quote":"AUD","date":"2024-01-02","rate":"1.5x"}"#,
        #"{"base":"USD","quote":"AUD","date":"2024-01-02","rate":null}"#,
        #"{"base":"AUD","quote":"USD","date":"2024-01-01","rate":1.5}"#,
        #"{"base":"USD","quote":"EUR","date":"2024-01-01","rate":1.5}"#,
        #"{"base":"USD","quote":"AUD","date":"2024-02-31","rate":1.5}"#,
        #"{"base":"USD","quote":"AUD","date":"2030-01-01","rate":1.5}"#,
        #"{"base":"USD","quote":"AUD","date":"2024-01-01","rate":0}"#,
        #"{"base":"USD","quote":"AUD","date":"2024-01-01","rate":-1}"#,
        #"{"base":"USD","quote":"AUD","date":"2024-01-01","rate":"1.5x"}"#,
        #"{"base":"USD","quote":"AUD","date":"2024-01-01","rate":null}"#, "{}", ""
    ])
    func aMalformedRateNeverRenewsTheCache(_ bad: String) async throws {
        let store = try AppDatabase()
        let stub = CatalogStub([CatalogStub.reply(rateJSON), CatalogStub.reply(bad)])
        let original = try await provider(store, stub).usdToAUD()
        let expired = provider(store, stub, after: 86_400)
        await #expect(throws: MarketProblem.malformed) { try await expired.usdToAUD() }
        let stored = try await store.cachedRate()
        #expect(stored == original)
    }

    @Test func retrievingAnOldObservationDoesNotMakeItCurrentOrBypassTheDailyCache() async throws {
        let store = try AppDatabase()
        let id = UUID()
        try await own(store, id)
        let stale = rateJSON.replacingOccurrences(of: "2024-01-02", with: "2020-01-02")
        let rates = CatalogStub([CatalogStub.reply(stale), CatalogStub.reply(stale)])
        let cards = CatalogStub([CatalogStub.list([card(id)]), CatalogStub.list([card(id)])])
        for offset: TimeInterval in [0, 3_600, 86_400] {
            let result = try await engine(store, cards: cards, rates: rates, after: offset).refresh(.manual)
            let value = result.value(for: id, finish: .foil)
            #expect(value.rateState == .stale)
            #expect(value.priceState == .current)
            #expect(value.audMinorUnits == 195)
            #expect(value.isStale)
        }
        let requests = await rates.requests.count
        #expect(requests == 2)
    }

    @Test func aLongHolidayAllowsFivePreviousUTCDaysBeforeAnObservationIsStale() async throws {
        let store = try AppDatabase()
        let stub = CatalogStub([CatalogStub.reply(rateJSON)])
        let fiveDays = 5.0 * 86_400
        let rate = try await provider(store, stub, after: fiveDays).usdToAUD()
        let id = UUID()
        let before = try await store.marketSnapshot(for: [id], at: rate.retrievedAt)
        #expect(before.value(for: id, finish: .nonfoil).rateState == .current)
        let nextDay = try await store.marketSnapshot(for: [id], at: rate.retrievedAt.addingTimeInterval(43_200))
        #expect(nextDay.value(for: id, finish: .nonfoil).rateState == .stale)
    }

    @Test func aClockCorrectionRefreshesBothInputsAndReturnsWhatWasPersisted() async throws {
        let store = try AppDatabase()
        let id = UUID()
        try await own(store, id)
        let cards = CatalogStub([CatalogStub.list([card(id)]), CatalogStub.list([card(id, foil: #""2.00""#)])])
        let rates = CatalogStub([CatalogStub.reply(rateJSON), CatalogStub.reply(rateJSON.replacingOccurrences(of: "1.5", with: "1.6"))])
        _ = try await engine(store, cards: cards, rates: rates).refresh(.manual)
        let corrected = engine(store, cards: cards, rates: rates, after: -3_600)
        let refreshed = try await corrected.refresh(.manual)
        let durable = try await corrected.cached()
        let again = try await corrected.refresh(.automatic)
        for snapshot in [refreshed, durable, again] {
            let value = snapshot.value(for: id, finish: .foil)
            #expect(value.audMinorUnits == 320)
            #expect(value.price?.retrievedAt == noon.addingTimeInterval(-3_600))
            #expect(value.rate?.retrievedAt == noon.addingTimeInterval(-3_600))
            #expect(!value.isStale)
        }
        let priceCount = await cards.requests.count
        let rateCount = await rates.requests.count
        #expect(priceCount == 2)
        #expect(rateCount == 2)
    }

    @Test func catalogueAndValuationShareAllSupportedFinishesWithoutAnExtraRequest() async throws {
        let store = try AppDatabase()
        let id = UUID()
        let cards = CatalogStub([CatalogStub.reply(card(id))])
        let rates = CatalogStub([CatalogStub.reply(rateJSON)])
        let client = ScryfallClient(transport: cards, clock: cards)
        let date = noon
        let catalog = ScryfallCatalog(client: client, cache: store, now: { date })
        let result = try await catalog.exact(setCode: "TST", collectorNumber: "42a")
        let printing = try #require(result.printings.first)
        _ = try await store.add(printing, finish: .etched, condition: .nearMint, to: .collection, quantity: 2)
        let service = engine(store, cards: cards, rates: rates)
        let values = try await service.refresh(.manual)
        let plain = values.value(for: id, finish: .nonfoil)
        let foil = values.value(for: id, finish: .foil)
        let etched = values.value(for: id, finish: .etched)
        #expect(plain.price?.usdMinorUnits == 1)
        #expect(plain.audMinorUnits == 2)
        #expect(foil.price?.usdMinorUnits == 130)
        #expect(foil.audMinorUnits == 195)
        #expect(etched.price?.usdMinorUnits == 201)
        #expect(etched.audMinorUnits == 302)
        #expect(etched.price?.finish == .etched)
        #expect(etched.price?.source == "Scryfall")
        #expect(etched.price?.retrievedAt == noon)
        #expect(etched.rate?.source == "Frankfurter (ECB)")
        #expect(etched.rate?.retrievedAt == noon)
        #expect(etched.priceState == .current)
        #expect(etched.rateState == .current)
        let requests = await cards.requests
        #expect(requests.count == 1)
    }

    @Test func nullQuotesStayMissingWithoutSubstitutingAFinishOrZero() async throws {
        let id = UUID()
        let store = try AppDatabase()
        try await own(store, id)
        let cards = CatalogStub([CatalogStub.list([card(id, foil: "null")])])
        let rates = CatalogStub([CatalogStub.reply(rateJSON)])
        let service = engine(store, cards: cards, rates: rates)
        let first = try await service.refresh(.manual)
        let missing = first.value(for: id, finish: .foil)
        #expect(missing.priceState == .missing)
        #expect(missing.price?.retrievedAt == noon)
        #expect(missing.audMinorUnits == nil)
        #expect(first.value(for: id, finish: .etched).audMinorUnits == 302)
        _ = try await engine(store, cards: cards, rates: rates, after: 86_399).refresh(.manual)
        let count = await cards.requests.count
        #expect(count == 1)
    }

    @Test(arguments: [#""-1.23""#, #""1.234""#, #""1.23x""#, #""1e2""#, #""92233720368547758.08""#, "1.23", "true"])
    func malformedPricesDoNotRenewOrEraseAStalePrice(_ bad: String) async throws {
        let store = try AppDatabase()
        let id = UUID()
        try await own(store, id)
        let cards = CatalogStub([CatalogStub.list([card(id)]), CatalogStub.list([card(id, foil: bad)])])
        let rates = CatalogStub([CatalogStub.reply(rateJSON), CatalogStub.reply(rateJSON)])
        _ = try await engine(store, cards: cards, rates: rates).refresh(.manual)
        let result = try await engine(store, cards: cards, rates: rates, after: 86_400).refresh(.manual)
        let old = result.value(for: id, finish: .foil)
        #expect(old.price?.retrievedAt == noon)
        #expect(old.audMinorUnits == 195)
        #expect(old.priceState == .stale)
        #expect(old.priceProblem == .malformed)
        #expect(old.rateState == .current)
    }

    @Test func unavailableServicesPreserveBothTimestampsAndExplainStaleness() async throws {
        let store = try AppDatabase()
        let id = UUID()
        try await own(store, id)
        let cards = CatalogStub([CatalogStub.list([card(id)]), CatalogStub.reply("{}", status: 429)])
        let rates = CatalogStub([CatalogStub.reply(rateJSON)])
        _ = try await engine(store, cards: cards, rates: rates).refresh(.manual)
        let offline = engine(store, cards: cards, rates: rates, after: 86_400)
        let result = try await offline.refresh(.automatic)
        let value = result.value(for: id, finish: .foil)
        #expect(value.audMinorUnits == 195)
        #expect(value.price?.retrievedAt == noon)
        #expect(value.rate?.retrievedAt == noon)
        #expect(value.priceState == .stale)
        #expect(value.rateState == .stale)
        #expect(value.priceProblem == .throttled)
        #expect(value.rateProblem == .unavailable)
        let cached = try await offline.cached()
        #expect(cached.value(for: id, finish: .foil).audMinorUnits == 195)
        let requestCount = await cards.requests.count
        #expect(requestCount == 2)
    }

    @Test func expensiveNetworksDeferAutomaticWorkButManualRefreshIsAllowed() async throws {
        let store = try AppDatabase()
        let id = UUID()
        try await own(store, id, quantity: 10_000)
        let cards = CatalogStub([CatalogStub.list([card(id)])])
        let rates = CatalogStub([CatalogStub.reply(rateJSON)])
        let service = engine(store, cards: cards, rates: rates, expensive: true)
        let deferred = try await service.refresh(.automatic)
        #expect(deferred.value(for: id, finish: .foil).priceProblem == .expensiveNetwork)
        let first = await cards.requests
        let fx = await rates.requests
        #expect(first.isEmpty)
        #expect(fx.isEmpty)
        let updated = try await service.refresh(.manual)
        #expect(updated.value(for: id, finish: .foil).audMinorUnits == 195)
        let requests = await cards.requests
        let rateRequests = await rates.requests
        #expect(requests.count == 1)
        #expect(rateRequests.count == 1)
        #expect(requests.first?.allowsExpensiveNetworkAccess == true)
        #expect(rateRequests.first?.allowsExpensiveNetworkAccess == true)
        let identifiers = try requestedIDs(requests)
        #expect(identifiers == [id])
    }

    @Test func distinctStalePrintingsAcrossDecksArePagedAndTombstonesAreIgnored() async throws {
        let store = try AppDatabase()
        let ids = (0..<76).map { _ in UUID() }.sorted { $0.uuidString < $1.uuidString }
        for id in ids { try await own(store, id, quantity: 3) }
        let deck = try await store.createDeck(named: "Dawn")
        let all = try await store.copies(of: nil, includeDeleted: false)
        let copy = try #require(all.first)
        _ = try await store.update(copy.id, .move(.deck(deck.id)))
        let deleted = UUID()
        try await own(store, deleted)
        let discarded = try await store.copies(of: deleted, includeDeleted: false)
        let removed = try #require(discarded.first)
        _ = try await store.update(removed.id, .delete)
        let cards = CatalogStub([CatalogStub.list(ids.prefix(75).map { card($0) }), CatalogStub.list([card(ids[75])])])
        let rates = CatalogStub([CatalogStub.reply(rateJSON)])
        let service = engine(store, cards: cards, rates: rates)
        _ = try await service.refresh(.automatic)
        _ = try await service.refresh(.manual)
        let requests = await cards.requests
        let rateRequests = await rates.requests
        #expect(requests.count == 2)
        #expect(rateRequests.count == 1)
        #expect(requests.allSatisfy { !$0.allowsExpensiveNetworkAccess })
        #expect(rateRequests.first?.allowsExpensiveNetworkAccess == false)
        #expect(try requestedIDs(requests) == ids)
        let times = await cards.times
        #expect(times == [.zero, .milliseconds(150)])
    }

    @Test func emptyInventoryMakesNoRequestsAndMissingResultsAreExplicit() async throws {
        let store = try AppDatabase()
        let id = UUID()
        let cards = CatalogStub([CatalogStub.list([], missing: [id])])
        let rates = CatalogStub([CatalogStub.reply("{}", status: 503)])
        let service = engine(store, cards: cards, rates: rates)
        _ = try await service.refresh(.automatic)
        let initial = await cards.requests.count
        let initialRates = await rates.requests.count
        #expect(initial == 0)
        #expect(initialRates == 0)
        try await own(store, id)
        let result = try await service.refresh(.manual)
        let value = result.value(for: id, finish: .foil)
        #expect(value.priceState == .missing)
        #expect(value.priceProblem == .notFound)
        #expect(value.rateState == .missing)
        #expect(value.rateProblem == .unavailable)
        #expect(value.audMinorUnits == nil)
    }

    @Test(arguments: [200, 429, 503])
    func onlyAServiceWideFailureStopsLaterPricePages(_ status: Int) async throws {
        let store = try AppDatabase()
        let ids = (0..<76).map { _ in UUID() }.sorted { $0.uuidString < $1.uuidString }
        for id in ids { try await own(store, id) }
        let cards = CatalogStub([CatalogStub.reply("{}", status: status), CatalogStub.list([card(ids[75])])])
        let rates = CatalogStub([CatalogStub.reply(rateJSON)])
        let result = try await engine(store, cards: cards, rates: rates).refresh(.manual)
        let requests = await cards.requests
        let first = result.value(for: ids[0], finish: .foil)
        let last = result.value(for: ids[75], finish: .foil)
        if status == 200 {
            #expect(first.priceProblem == .malformed)
            #expect(last.priceProblem == nil)
            #expect(last.audMinorUnits == 195)
            #expect(try requestedIDs(requests) == ids)
        } else {
            let failure: MarketProblem = status == 429 ? .throttled : .unavailable
            #expect(first.priceProblem == failure)
            #expect(last.priceProblem == failure)
            #expect(last.audMinorUnits == nil)
            #expect(requests.count == 1)
        }
    }

    @Test func automaticRefreshOnlyRequestsStaleIDsAndReusesAFreshRate() async throws {
        let store = try AppDatabase()
        let stale = UUID()
        let fresh = UUID()
        try await own(store, stale, quantity: 8)
        let early = engine(store, cards: CatalogStub([CatalogStub.list([card(stale)])]),
                           rates: CatalogStub([CatalogStub.reply(rateJSON)]))
        _ = try await early.refresh(.manual)

        try await own(store, fresh)
        let add = engine(store, cards: CatalogStub([CatalogStub.list([card(fresh)])]),
                         rates: CatalogStub(), after: 43_200)
        _ = try await add.refresh(.manual)
        let rates = CatalogStub([CatalogStub.reply(rateJSON)])
        _ = try await provider(store, rates, after: 86_400).usdToAUD()
        let cards = CatalogStub([CatalogStub.list([card(stale)])])
        let result = try await engine(store, cards: cards, rates: rates, after: 86_401).refresh(.automatic)
        let requests = await cards.requests
        #expect(try requestedIDs(requests) == [stale])
        let count = await rates.requests.count
        #expect(count == 1)
        #expect(result.value(for: fresh, finish: .foil).price?.retrievedAt == noon.addingTimeInterval(43_200))
        #expect(result.value(for: stale, finish: .foil).price?.retrievedAt == noon.addingTimeInterval(86_401))
    }

    @Test func aMissingRateDoesNotDiscardUSDOrBecomeAnAUDZero() async throws {
        let store = try AppDatabase()
        let id = UUID()
        try await own(store, id)
        let cards = CatalogStub([CatalogStub.list([card(id)])])
        let rates = CatalogStub([CatalogStub.reply("{}"), CatalogStub.reply(rateJSON)])
        let service = engine(store, cards: cards, rates: rates)
        let first = try await service.refresh(.manual)
        let value = first.value(for: id, finish: .foil)
        #expect(value.rateProblem == .malformed)
        #expect(value.rateState == .missing)
        #expect(value.priceState == .current)
        #expect(value.price?.usdMinorUnits == 130)
        #expect(value.audMinorUnits == nil)
        let next = try await service.refresh(.manual)
        #expect(next.value(for: id, finish: .foil).audMinorUnits == 195)
        let requests = await cards.requests.count
        #expect(requests == 1)
    }

    @Test func scopedRefreshSupportsFinishChoicesWithoutOwningAnyCopies() async throws {
        let store = try AppDatabase()
        let id = UUID()
        let cards = CatalogStub([CatalogStub.reply(card(id))])
        let rates = CatalogStub([CatalogStub.reply(rateJSON)])
        let date = noon
        let catalog = ScryfallCatalog(client: ScryfallClient(transport: cards, clock: cards), cache: store, now: { date })
        _ = try await catalog.fuzzy(name: "Dawn & Dusk")
        let service: any ValuationService = engine(store, cards: cards, rates: rates)
        let choices = try await service.refresh(.automatic, for: [id])
        #expect(choices.value(for: id, finish: .foil).audMinorUnits == 195)
        #expect(choices.value(for: id, finish: .etched).audMinorUnits == 302)
        let none = try await service.cached(for: [])
        #expect(none.prices.isEmpty)
        let copies = try await store.copies(of: nil, includeDeleted: true)
        #expect(copies.isEmpty)
        let count = await cards.requests.count
        #expect(count == 1)
    }

    @Test func overlappingLaunchAndManualRefreshShareTheCommittedPrices() async throws {
        let store = try AppDatabase()
        let id = UUID()
        try await own(store, id)
        let cards = CatalogStub([CatalogStub.list([card(id)])])
        let rates = CatalogStub([CatalogStub.reply(rateJSON)])
        let service = engine(store, cards: cards, rates: rates)
        async let launch = service.refresh(.automatic)
        async let manual = service.refresh(.manual)
        let results = try await [launch, manual]
        for result in results {
            let value = result.value(for: id, finish: .foil)
            #expect(value.audMinorUnits == 195)
            #expect(value.priceProblem == nil)
            #expect(value.rateProblem == nil)
        }
        let prices = await cards.requests.count
        let fx = await rates.requests.count
        #expect(prices == 1)
        #expect(fx == 1)
    }

    @Test func appLaunchRefreshUsesOneLocalCollectionAndTheInjectedNetworkPolicy() async throws {
        let file = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: file) }
        let id = UUID()
        try await own(AppDatabase(url: file), id)
        let cards = CatalogStub([CatalogStub.list([card(id)])])
        let rates = CatalogStub([CatalogStub.reply(rateJSON)])
        let date = noon
        let app = try AppServices(
            database: AppDatabase(url: file), cards: cards, rates: rates, isExpensive: { false }, now: { date }
        )
        await app.refreshOnLaunch()
        let saved = try await app.valuation.cached()
        #expect(saved.value(for: id, finish: .foil).audMinorUnits == 195)
        let printings = try await app.catalog.batch(ids: [id])
        #expect(printings.printings.map(\.id) == [id])
        let attempts = await cards.requests.count
        #expect(attempts == 1)
        let reopened = try AppDatabase(url: file)
        let restored = try await reopened.marketSnapshot(for: [id], at: date)
        #expect(restored.value(for: id, finish: .foil).audMinorUnits == 195)
    }

    private func requestedIDs(_ requests: [URLRequest]) throws -> [UUID] {
        struct Batch: Decodable {
            struct Identifier: Decodable { let id: UUID }
            let identifiers: [Identifier]
        }
        return try requests.flatMap { request in
            let data = try #require(request.httpBody)
            return try JSONDecoder().decode(Batch.self, from: data).identifiers.map(\.id)
        }
    }
}
