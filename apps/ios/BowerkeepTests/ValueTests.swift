import Foundation
import GRDB
import Testing
@testable import Bowerkeep

@Suite(.timeLimit(.minutes(2)))
@MainActor
struct ValueTests {
    private let now = Date(timeIntervalSince1970: 1_704_196_800)

    private func market(_ prices: [PriceRecord], rate: Decimal = 1) -> MarketSnapshot {
        MarketSnapshot(
            prices: Dictionary(uniqueKeysWithValues: prices.map { ($0.key, $0) }),
            rate: ExchangeRate(audPerUSD: rate, effectiveAt: now, retrievedAt: now, source: "Fixture rate"),
            asOf: now
        )
    }

    private func quote(_ card: CardPrinting, _ finish: CardFinish, _ cents: Int64?, stale: Bool = false) -> PriceRecord {
        PriceRecord(printingID: card.id, finish: finish, usdMinorUnits: cents,
                    retrievedAt: now.addingTimeInterval(stale ? -86_400 : 0), source: "Fixture market")
    }

    private func group(
        _ card: CardPrinting, _ finish: CardFinish, _ quantity: Int = 1, condition: CardCondition = .nearMint,
        location: InventoryLocation = .collection, commander: Bool = false
    ) -> InventoryGroup {
        InventoryGroup(printing: card, finish: finish, condition: condition, location: location,
                       isCommander: commander, quantity: quantity)
    }

    @Test func thresholdUsesOneActualFinishAndGroupsOnlyIdenticalCopiesAcrossLocations() throws {
        let card = CardPrinting.fixture(finishes: [.nonfoil, .foil, .etched])
        let other = CardPrinting.fixture()
        let quotes = market([
            quote(card, .nonfoil, 1_999), quote(card, .foil, 2_000), quote(card, .etched, 2_001),
            quote(other, .foil, 2_000)
        ])
        let list = ValueList(groups: [
            group(card, .nonfoil, 10), group(card, .foil, 2),
            group(card, .foil, location: .deck(UUID()), commander: true),
            group(card, .etched), group(card, .foil, 2, condition: .played),
            group(card, .foil, condition: .damaged), group(other, .foil)
        ], market: quotes, threshold: 2_000)
        #expect(list.nearMint.count == 3)
        #expect(list.nearMint.first?.finish == .etched)
        let line = try #require(list.nearMint.first { $0.printing.id == card.id && $0.finish == .foil })
        #expect(line.quantity == 3)
        #expect(line.value.audMinorUnits == 2_000)
        #expect(line.total == 6_000)
        #expect(line.value.price?.source == "Fixture market")
        #expect(line.value.rate?.source == "Fixture rate")
        #expect(line.value.price?.retrievedAt == now)
        #expect(line.variant?.contains(card.id.uuidString.prefix(8)) == true)
        #expect(Set(list.nearMint.map(\.id)).count == 3)
        #expect(list.nearMint.allSatisfy { $0.condition == .nearMint && $0.finish != .nonfoil })
        #expect(Set(list.otherConditions.map(\.condition)) == [.played, .damaged])
        #expect(list.otherConditions.compactMap(\.total).sorted() == [2_000, 4_000])
        #expect(list.unconfirmed.isEmpty)
    }

    @Test func staleValuesStayMarkedAndUnknownInputsNeverTurnIntoZeroOrABuylistCandidate() throws {
        let card = CardPrinting.fixture(finishes: [.nonfoil, .foil, .etched])
        let quotes = market([
            quote(card, .nonfoil, 1_999, stale: true), quote(card, .foil, nil),
            quote(card, .etched, 3_100, stale: true)
        ])
        let owned = CardFinish.allCases.map { group(card, $0) }
        let list = ValueList(groups: owned, market: quotes, threshold: 2_000)
        #expect(list.nearMint.map(\.finish) == [.etched])
        #expect(list.nearMint.first?.value.isStale == true)
        #expect(list.nearMint.first?.total == 3_100)
        #expect(list.unconfirmed.count == 2)
        let stale = try #require(list.unconfirmed.first { $0.finish == .nonfoil })
        #expect(stale.value.isStale && stale.total == 1_999)
        let missing = try #require(list.unconfirmed.first { $0.finish == .foil })
        #expect(missing.total == nil && missing.value.priceState == .missing)
        let noRate = MarketSnapshot(prices: quotes.prices, rate: nil, asOf: now)
        let unknown = ValueList(groups: owned, market: noRate, threshold: 0)
        #expect(unknown.nearMint.isEmpty && unknown.otherConditions.isEmpty)
        #expect(unknown.unconfirmed.count == 3)
        #expect(unknown.unconfirmed.allSatisfy { $0.total == nil })
        #expect(unknown.unconfirmed.first { $0.finish == .etched }?.value.price?.usdMinorUnits == 3_100)
    }

    @Test func aMissingPriceDoesNotSupplyTheLatestQuoteTime() throws {
        let card = CardPrinting.fixture()
        let list = ValueList(groups: [group(card, .foil)], market: market([quote(card, .foil, nil)]), threshold: 0)
        #expect(list.latestPrice == nil)
        #expect(list.unconfirmed.first?.value.price?.retrievedAt == now)
    }

    @Test func aClockCorrectionSchedulesTheNextActualChangeForOwnedPrices() {
        let card = CardPrinting.fixture()
        let future = now.addingTimeInterval(10)
        let price = PriceRecord(printingID: card.id, finish: .foil, usdMinorUnits: 1_500,
                                retrievedAt: future, source: "Fixture")
        let rate = ExchangeRate(audPerUSD: 1, effectiveAt: now, retrievedAt: future, source: "Sample")
        func list(at date: Date) -> ValueList {
            let quotes = MarketSnapshot(prices: [price.key: price], rate: rate, asOf: date)
            return ValueList(groups: [group(card, .foil)], market: quotes, threshold: 2_000)
        }
        let expiry = future.addingTimeInterval(86_400)
        #expect(list(at: now).nextChange == future)
        #expect(list(at: now).unconfirmed.first?.value.isStale == true)
        #expect(list(at: future).unconfirmed.isEmpty)
        #expect(list(at: future).nextChange == expiry)
        #expect(list(at: expiry).unconfirmed.first?.value.isStale == true)
        #expect(list(at: expiry).nextChange == nil)
    }

    @Test func stalePricesAndRatesAppearWithoutAnExplicitRefreshOrASecondNetworkCall() async throws {
        let store = try AppDatabase()
        let card = CardPrinting.fixture()
        let date = now
        let price = PriceRecord(printingID: card.id, finish: .foil, usdMinorUnits: 1_900,
                                retrievedAt: date.addingTimeInterval(-86_398), source: "Fixture")
        try await store.cachePrintings([card], alias: nil, at: date, prices: [price])
        try await store.cacheRate(ExchangeRate(
            audPerUSD: 1, effectiveAt: date.addingTimeInterval(-6 * 86_400 + 3), retrievedAt: date, source: "Sample"
        ))
        _ = try await store.add(card, finish: .foil, condition: .played, to: .collection, quantity: 1)
        let cards = CatalogStub()
        let rates = CatalogStub()
        let services = AppServices(database: store, cards: cards, rates: rates, now: { date })
        let model = ValueModel(repository: store, valuation: services.valuation, settings: SettingsModel(preferences: store))
        await model.reload()
        #expect(model.list?.unconfirmed.isEmpty == true)
        #expect(model.list?.nextChange == date.addingTimeInterval(2))
        model.updateAge(at: date.addingTimeInterval(2))
        let first = try #require(model.list?.unconfirmed.first)
        #expect(first.value.priceState == .stale && first.value.rateState == .current)
        #expect(first.total == 1_900)
        #expect(model.list?.nextChange == date.addingTimeInterval(3))
        model.updateAge(at: date.addingTimeInterval(3))
        #expect(model.list?.unconfirmed.first?.value.rateState == .stale)
        #expect(model.list?.nextChange == nil)
        let priceRequests = await cards.requests
        let rateRequests = await rates.requests
        #expect(priceRequests.isEmpty && rateRequests.isEmpty)
    }

    @Test func failedReadsStillApplyTheSavedThresholdToTheLastKnownInventory() async throws {
        let queue = try DatabaseQueue()
        let store = try AppDatabase(store: queue)
        let card = CardPrinting.fixture()
        let date = now
        try await store.cachePrintings([card], alias: nil, at: now, prices: [quote(card, .foil, 2_500)])
        try await store.cacheRate(ExchangeRate(audPerUSD: 1, effectiveAt: date, retrievedAt: date, source: "Fixture"))
        _ = try await store.add(card, finish: .foil, condition: .nearMint, to: .collection, quantity: 1)
        let services = AppServices(database: store, cards: CatalogStub(), rates: CatalogStub(), now: { date })
        let settings = SettingsModel(preferences: store)
        let model = ValueModel(repository: store, valuation: services.valuation, settings: settings)
        await model.reload()
        #expect(model.list?.nearMint.first?.total == 2_500)
        try await queue.write { try $0.execute(sql: "ALTER TABLE copies RENAME TO missing") }
        try await settings.saveThreshold("30")
        await model.reload()
        #expect(model.needsReload && model.list?.nearMint.isEmpty == true)
        try await settings.saveThreshold("25")
        await model.reload()
        #expect(model.needsReload && model.list?.nearMint.first?.total == 2_500)
    }

    @Test func amountsAreRoundedPerPhysicalCopyAndATotalCannotWrapOrDiscardTheUnitPrice() throws {
        let card = CardPrinting.fixture()
        let copies = [group(card, .foil, 3)]
        let quotes = market([quote(card, .foil, 1_333)], rate: 1.5)
        let rounded = ValueList(groups: copies, market: quotes, threshold: 2_000)
        #expect(rounded.nearMint.first?.total == 6_000)
        let maximum = market([quote(card, .foil, .max)])
        let huge = ValueList(groups: copies, market: maximum, threshold: .max)
        let line = try #require(huge.nearMint.first)
        #expect(line.value.audMinorUnits == Int64.max)
        #expect(line.total == nil)
    }

    @Test func thresholdPersistsExactMinorUnitsAndRetainsThePreviousAmountOnFailure() async throws {
        let url = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: url) }
        let queue = try DatabaseQueue(path: url.path)
        let store = try AppDatabase(store: queue)
        let settings = SettingsModel(preferences: store)
        try await settings.loadThreshold()
        #expect(settings.threshold == 2_000)
        try await settings.saveThreshold(" 25.05 ")
        #expect(settings.threshold == 2_505)
        let reopened = try AppDatabase(url: url)
        let retained = try await reopened.valueThreshold()
        #expect(retained == 2_505)
        await #expect(throws: InventoryError.invalidRecord) { try await store.setValueThreshold(-1) }
        try await queue.write { db in
            try db.execute(sql: """
                CREATE TRIGGER refuseThreshold BEFORE UPDATE ON settings
                BEGIN SELECT RAISE(ABORT, 'fixture interruption'); END
                """)
        }
        await #expect(throws: DatabaseError.self) { try await settings.saveThreshold("9.50") }
        let saved = try await store.valueThreshold()
        #expect(settings.threshold == 2_505 && saved == 2_505)
    }

    @Test func supportedAmountsIncludeZeroAndLocalDecimalSeparators() {
        #expect(ValueThreshold.parse("0") == 0)
        #expect(ValueThreshold.parse("0.01") == 1)
        #expect(ValueThreshold.parse("7,5") == 750)
        #expect(ValueThreshold.parse("20.00") == 2_000)
        #expect(ValueThreshold.parse("92233720368547758.07") == Int64.max)
    }

    @Test(arguments: ["", " ", "-10", "+1", "1,000", "1.2.3", "2.005", "1e4", "A$10", "NaN", "92233720368547758.08"])
    func malformedAmountsCannotChangeTheSetting(text: String) async throws {
        let store = try AppDatabase()
        let settings = SettingsModel(preferences: store)
        try await settings.saveThreshold("10.12")
        await #expect(throws: ValueThreshold.Error.invalidAmount) { try await settings.saveThreshold(text) }
        let retained = try await store.valueThreshold()
        #expect(settings.threshold == 1_012 && retained == 1_012)
    }

    @Test func invalidStoredThresholdIsReportedAndCanBeRepairedIndependentlyOfCondition() async throws {
        let queue = try DatabaseQueue()
        let store = try AppDatabase(store: queue)
        try await store.setDefaultCondition(.damaged)
        try await queue.write { db in
            try db.execute(sql: "INSERT INTO settings (key, value) VALUES ('valueThreshold', '-99')")
        }
        let settings = SettingsModel(preferences: store)
        await #expect(throws: InventoryError.invalidRecord) { try await settings.loadThreshold() }
        #expect(settings.thresholdUnavailable)
        try await settings.load()
        #expect(settings.defaultCondition == .damaged)
        try await settings.saveThreshold("24.90")
        #expect(!settings.thresholdUnavailable && settings.threshold == 2_490)
    }

    @Test func manualRefreshUsesTheSharedMarketCacheOnceEvenOnAnExpensiveConnection() async throws {
        let store = try AppDatabase()
        let id = UUID()
        let json = CatalogStub.card(id).replacingOccurrences(of: #""usd_foil":"1.30""#, with: #""usd_foil":"13.33""#)
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        let card = try decoder.decode(ScryfallCard.self, from: Data(json.utf8)).printing()
        let copies = try await store.add(card, finish: .foil, condition: .nearMint, to: .collection, quantity: 4)
        let removed = try #require(copies.last)
        _ = try await store.update(removed.id, .delete)
        let cards = CatalogStub([CatalogStub.list([json])])
        let rates = CatalogStub([.init(status: 200, body: Data(
            #"{"date":"2024-01-02","base":"USD","quote":"AUD","rate":1.5}"#.utf8
        ), retryAfter: nil)])
        let date = now
        let services = AppServices(database: store, cards: cards, rates: rates, isExpensive: { true }, now: { date })
        let settings = SettingsModel(preferences: store)
        let retained = ScanPrices(valuation: services.valuation)
        await retained.load(id) {}
        await retained.pending[id]?.value
        #expect(retained.value(for: id, finish: .foil)?.audMinorUnits == nil)
        let model = ValueModel(repository: store, valuation: services.valuation, settings: settings) { market in
            await retained.reloadCached(after: market)
        }
        await model.reload()
        #expect(model.list?.unconfirmed.first?.quantity == 3)
        let before = await cards.requests
        #expect(before.isEmpty)
        await model.refresh()
        #expect(model.list?.nearMint.first?.total == 6_000)
        #expect(retained.value(for: id, finish: .foil)?.audMinorUnits == 2_000)
        #expect(model.list?.nearMint.first?.value.rate?.source == "Frankfurter (ECB)")
        #expect(model.list?.nearMint.first?.value.price?.source == "Scryfall")
        #expect(model.list?.unconfirmed.isEmpty == true)
        #expect(!model.refreshFailed && !model.refreshing)
        try await settings.saveThreshold("20.01")
        await model.reload()
        #expect(model.list?.nearMint.isEmpty == true)
        await model.refresh()
        let requests = await cards.requests
        let conversions = await rates.requests
        #expect(requests.count == 1 && conversions.count == 1)
        #expect(requests.first?.allowsExpensiveNetworkAccess == true)
        #expect(ValueModel.buylistURL?.absoluteString == "https://www.mtgmate.com.au/buylist/")
    }

    @Test func failedManualRefreshKeepsCachedValuesAndMarksTheRateAsStale() async throws {
        let store = try AppDatabase()
        let card = CardPrinting.fixture()
        let old = now.addingTimeInterval(-90_000)
        try await store.cachePrintings([card], alias: nil, at: now, prices: [quote(card, .foil, 2_000)])
        try await store.cacheRate(ExchangeRate(audPerUSD: 1.5, effectiveAt: old, retrievedAt: old, source: "Old rate"))
        _ = try await store.add(card, finish: .foil, condition: .played, to: .collection, quantity: 2)
        let rates = CatalogStub()
        let date = now
        let services = AppServices(database: store, cards: CatalogStub(), rates: rates, isExpensive: { true }, now: { date })
        let model = ValueModel(repository: store, valuation: services.valuation, settings: SettingsModel(preferences: store))
        await model.refresh()
        let row = try #require(model.list?.otherConditions.first)
        #expect(row.total == 6_000 && row.value.rateState == .stale)
        #expect(row.value.priceState == .current && row.value.rate?.retrievedAt == old)
        #expect(model.refreshFailed && !model.refreshing)
        let requests = await rates.requests
        #expect(requests.count == 1)
    }

    @Test func aFailedReadDoesNotPresentAnEmptyListOrEraseEarlierResults() async throws {
        let queue = try DatabaseQueue()
        let store = try AppDatabase(store: queue)
        let services = AppServices(database: store, cards: CatalogStub(), rates: CatalogStub())
        let settings = SettingsModel(preferences: store)
        let model = ValueModel(repository: store, valuation: services.valuation, settings: settings)
        let card = CardPrinting.fixture()
        _ = try await store.add(card, finish: .nonfoil, condition: .damaged, to: .collection, quantity: 2)
        await model.reload()
        #expect(model.list?.unconfirmed.first?.quantity == 2)
        try await queue.write { try $0.execute(sql: "ALTER TABLE copies RENAME TO missing") }
        await model.reload()
        #expect(model.needsReload && model.list?.unconfirmed.first?.quantity == 2)
        let empty = ValueModel(repository: store, valuation: services.valuation, settings: settings)
        await empty.reload()
        #expect(empty.needsReload && empty.list == nil)
    }

    @Test func tenThousandPhysicalCopiesStayGroupedAfterMovingAndUndoingOne() async throws {
        let store = try AppDatabase()
        let card = CardPrinting.fixture()
        let deck = try await store.createDeck(named: "Winter")
        let date = now
        try await store.cachePrintings([card], alias: nil, at: now, prices: [quote(card, .foil, 2_001)])
        try await store.cacheRate(ExchangeRate(audPerUSD: 1, effectiveAt: now, retrievedAt: now, source: "Example"))
        let copies = try await store.add(card, finish: .foil, condition: .nearMint, to: .collection, quantity: 10_000)
        let first = try #require(copies.first)
        let services = AppServices(database: store, cards: CatalogStub(), rates: CatalogStub(), now: { date })
        let model = ValueModel(repository: store, valuation: services.valuation, settings: SettingsModel(preferences: store))
        let moved = try await store.update(first.id, .move(.deck(deck.id)))
        let start = ContinuousClock.now
        await model.reload()
        print("PERF 10,000-copy Value list \(start.duration(to: .now))")
        #expect(model.list?.nearMint.count == 1)
        #expect(model.list?.nearMint.first?.quantity == 10_000)
        #expect(model.list?.nearMint.first?.total == 20_010_000)
        _ = try await store.update(
            first.id, .undoMove(to: .collection, commander: false), matchingRevision: moved.sync.revision
        )
        await model.refreshAfterWrite(to: card.id)
        #expect(model.list?.nearMint.first?.quantity == 10_000)
        _ = try await store.update(first.id, .delete)
        await model.refreshAfterWrite(to: card.id)
        #expect(model.list?.nearMint.first?.quantity == 9_999)
    }
}

/// An in-memory market that can release an old snapshot after a later one.
private actor PausedScanMarket: ValuationService {
    enum Pause: Equatable, Sendable { case read, refresh, beforeCommit }

    private var current: MarketSnapshot?
    private var pause: Pause?
    private var replacement: (market: MarketSnapshot, failRecheck: Bool)?
    private var readsUnavailable = false
    private let readCaptured = AsyncStream<Void>.makeStream()
    private let started = AsyncStream<Void>.makeStream()
    private let release = AsyncStream<Void>.makeStream()
    private(set) var reads: [Set<UUID>?] = []
    private(set) var refreshCount = 0

    func set(_ snapshot: MarketSnapshot) { current = snapshot }
    func failReads(_ fail: Bool) { readsUnavailable = fail }
    func hold(_ operation: Pause) { pause = operation }
    func commitDuringRead(_ snapshot: MarketSnapshot, failRecheck: Bool) {
        replacement = (snapshot, failRecheck)
    }
    func waitForSnapshot() async { for await _ in started.stream {} }
    func resume() { release.continuation.finish() }

    func unblock() {
        started.continuation.finish()
        readCaptured.continuation.finish()
        resume()
    }

    func cached(for ids: Set<UUID>?) async throws -> MarketSnapshot {
        reads.append(ids)
        guard !readsUnavailable else { throw MarketProblem.unavailable }
        return try await snapshot(.read)
    }

    func refresh(_ trigger: PriceRefresh, for ids: Set<UUID>?) async throws -> MarketSnapshot {
        refreshCount += 1
        if pause == .beforeCommit {
            pause = nil
            started.continuation.finish()
            for await _ in release.stream {}
        }
        if let replacement {
            // Suspend the refresh until an overlapping read captures the old
            // quote, then commit and return before that read is released.
            pause = .read
            started.continuation.finish()
            for await _ in readCaptured.stream {}
            current = replacement.market
            readsUnavailable = replacement.failRecheck
            self.replacement = nil
            return replacement.market
        }
        return try await snapshot(.refresh)
    }

    private func snapshot(_ operation: Pause) async throws -> MarketSnapshot {
        guard let current else { throw MarketProblem.unavailable }
        if pause == operation {
            pause = nil
            if operation == .read { readCaptured.continuation.finish() }
            started.continuation.finish()
            for await _ in release.stream {}
        }
        return current
    }
}

extension ValueTests {
    @Test func aCompletedReadBeforeCommitCannotHideTheRefreshedAmountWhenTheRecheckFails() async {
        let card = CardPrinting.fixture()
        let source = PausedScanMarket()
        let scan = ScanPrices(valuation: source)
        await source.set(market([quote(card, .foil, 700)]))
        await source.hold(.beforeCommit)
        let watchdog = Task {
            try await Task.sleep(for: .seconds(15))
            Issue.record("The automatic refresh did not start")
            await source.unblock()
        }
        defer { watchdog.cancel() }
        await scan.load(card.id) {}
        await source.waitForSnapshot()
        let pending = scan.pending[card.id]
        await scan.reloadCached()
        #expect(scan.value(for: card.id, finish: .foil)?.audMinorUnits == 700)
        // The local read finished before this commit. Retrieval timestamps tie.
        await source.set(market([quote(card, .foil, 1_500)], rate: 2))
        await source.failReads(true)
        await source.resume()
        await pending?.value
        #expect(scan.value(for: card.id, finish: .foil)?.audMinorUnits == 3_000)
        #expect(scan.value(for: card.id, finish: .foil)?.rate?.audPerUSD == 2)
    }

    @Test func aSuccessfulManualQuoteSurvivesFailedLocalReadsInBothValueAndScan() async throws {
        let store = try AppDatabase()
        let card = CardPrinting.fixture()
        _ = try await store.add(card, finish: .foil, condition: .nearMint, to: .collection, quantity: 2)
        let source = PausedScanMarket()
        let scan = ScanPrices(valuation: source)
        let value = ValueModel(repository: store, valuation: source, settings: SettingsModel(preferences: store)) { market in
            await scan.reloadCached(after: market)
        }
        await source.set(market([quote(card, .foil, 700)]))
        await scan.load(card.id) {}
        await scan.pending[card.id]?.value
        await value.reload()
        #expect(value.list?.nearMint.isEmpty == true)
        #expect(scan.value(for: card.id, finish: .foil)?.audMinorUnits == 700)
        await source.set(market([quote(card, .foil, 1_500)], rate: 2))
        await source.failReads(true)
        await value.refresh()
        #expect(!value.refreshFailed && value.checked)
        #expect(value.list?.nearMint.first?.total == 6_000)
        #expect(scan.value(for: card.id, finish: .foil)?.audMinorUnits == 3_000)
        #expect(scan.value(for: card.id, finish: .foil)?.rate?.audPerUSD == 2)
    }

    @Test func anUnavailablePriceCacheStillUsesTheCurrentCopiesAndConditions() async throws {
        let store = try AppDatabase()
        let card = CardPrinting.fixture(finishes: [.nonfoil, .foil])
        let copies = try await store.add(card, finish: .foil, condition: .nearMint, to: .collection, quantity: 3)
        try #require(copies.count == 3)
        let source = PausedScanMarket()
        await source.set(market([quote(card, .foil, 3_000)]))
        let value = ValueModel(repository: store, valuation: source, settings: SettingsModel(preferences: store))
        await value.reload()
        #expect(value.list?.nearMint.first?.total == 9_000)
        _ = try await store.update(copies[0].id, .edit(finish: .foil, condition: .played))
        _ = try await store.update(copies[1].id, .delete)
        _ = try await store.update(copies[2].id, .edit(finish: .nonfoil, condition: .nearMint))
        await source.failReads(true)
        await value.reload()
        #expect(value.needsReload)
        let revised = try #require(value.list)
        #expect(revised.nearMint.isEmpty)
        #expect(revised.otherConditions.map(\.condition) == [.played])
        #expect(revised.otherConditions.first?.quantity == 1)
        #expect(revised.otherConditions.first?.total == 3_000)
        #expect(revised.unconfirmed.map(\.finish) == [.nonfoil])
        #expect(revised.unconfirmed.first?.quantity == 1)
        #expect(revised.unconfirmed.first?.value.price == nil)
        #expect(revised.unconfirmed.first?.total == nil)
        _ = try await store.update(copies[0].id, .delete)
        _ = try await store.update(copies[2].id, .delete)
        await value.reload()
        let empty = try #require(value.list)
        #expect(empty.nearMint.isEmpty && empty.otherConditions.isEmpty && empty.unconfirmed.isEmpty)
        #expect(empty.latestPrice == nil)
        let checks = await source.refreshCount
        #expect(checks == 0)
    }

    @Test func anInitialQuoteFailureShowsTheKnownInventoryWithoutInventingPrices() async throws {
        let store = try AppDatabase()
        let card = CardPrinting.fixture()
        _ = try await store.add(card, finish: .foil, condition: .nearMint, to: .collection, quantity: 2)
        let source = PausedScanMarket()
        // The real quote predates the temporary display of an unavailable price.
        await source.set(market([quote(card, .foil, 2_000)]))
        await source.failReads(true)
        let settings = SettingsModel(preferences: store)
        let value = ValueModel(repository: store, valuation: source, settings: settings)
        await value.reload()
        #expect(value.needsReload)
        let list = try #require(value.list)
        #expect(list.nearMint.isEmpty && list.otherConditions.isEmpty)
        #expect(list.unconfirmed.count == 1)
        #expect(list.unconfirmed.first?.quantity == 2)
        #expect(list.unconfirmed.first?.total == nil)
        #expect(list.latestPrice == nil && list.rate == nil)
        try await settings.saveThreshold("19.95")
        value.updateAge(at: now)
        #expect(value.list?.threshold == 1_995)
        await source.failReads(false)
        await value.reload()
        #expect(!value.needsReload)
        #expect(value.list?.nearMint.first?.total == 4_000)
        #expect(value.list?.unconfirmed.isEmpty == true)
        let checks = await source.refreshCount
        #expect(checks == 0)
    }

    @Test func aFailedInventoryReadKeepsKnownQuantitiesWithNewManualPrices() async throws {
        let queue = try DatabaseQueue()
        let store = try AppDatabase(store: queue)
        let card = CardPrinting.fixture()
        _ = try await store.add(card, finish: .foil, condition: .nearMint, to: .collection, quantity: 2)
        let source = PausedScanMarket()
        let value = ValueModel(repository: store, valuation: source, settings: SettingsModel(preferences: store))
        await source.set(market([quote(card, .foil, 700)]))
        await value.reload()
        #expect(value.list?.nearMint.isEmpty == true)
        try await queue.write { try $0.execute(sql: "ALTER TABLE copies RENAME TO missing") }
        await source.set(market([quote(card, .foil, 1_500)], rate: 2))
        await value.refresh()
        #expect(value.needsReload && !value.refreshFailed)
        #expect(value.list?.nearMint.first?.total == 6_000)
        #expect(value.list?.nearMint.first?.quantity == 2)
    }

    @Test func aDelayedManualResultCannotReplaceNewerValuesDuringAReadOutage() async throws {
        let store = try AppDatabase()
        let card = CardPrinting.fixture()
        _ = try await store.add(card, finish: .foil, condition: .nearMint, to: .collection, quantity: 2)
        let source = PausedScanMarket()
        let value = ValueModel(repository: store, valuation: source, settings: SettingsModel(preferences: store))
        await source.set(market([quote(card, .foil, 700)]))
        await value.reload()
        await source.hold(.refresh)
        let watchdog = Task {
            try await Task.sleep(for: .seconds(15))
            Issue.record("The manual refresh did not start")
            await source.unblock()
        }
        defer { watchdog.cancel() }
        let earlier = Task { await value.refresh() }
        await source.waitForSnapshot()
        await source.set(market([quote(card, .foil, 1_500)], rate: 2))
        await value.reload()
        #expect(value.list?.nearMint.first?.total == 6_000)
        await source.failReads(true)
        await source.resume()
        await earlier.value
        #expect(value.needsReload && value.checked)
        #expect(value.list?.nearMint.first?.total == 6_000)
    }

    @Test func aManualRefreshCanPriceAScanEvenIfBothOriginalLookupsFailed() async throws {
        let store = try AppDatabase()
        let catalog = SessionCatalog()
        let card = catalog.river
        let source = PausedScanMarket()
        let scan = ScanSessionModel(
            repository: store, recognizer: PrintingResolver(catalog: catalog), valuation: source
        )
        await scan.prepare()
        await scan.selectManually(card)
        await scan.prices.pending[card.id]?.value
        #expect(scan.count == 1 && scan.highValue.isEmpty)
        #expect(scan.value(for: card, finish: .nonfoil) == nil)
        await source.set(market([quote(card, .nonfoil, 2_000)]))
        let value = ValueModel(repository: store, valuation: source, settings: SettingsModel(preferences: store)) { market in
            await scan.prices.reloadCached(after: market)
        }
        await value.refresh()
        #expect(value.list?.nearMint.first?.total == 2_000)
        #expect(scan.highValue.count == 1)
        #expect(scan.value(for: card, finish: .nonfoil)?.audMinorUnits == 2_000)
        await scan.end()
        scan.scanAgain()
        let calls = await source.reads
        await scan.prices.reloadCached()
        let afterReset = await source.reads
        #expect(afterReset == calls)
        #expect(scan.value(for: card, finish: .nonfoil) == nil)
    }

    @Test(arguments: ["initial", "reload", "automatic"], [false, true])
    func anOlderSnapshotCannotReplaceANewerScanQuote(operation: String, failRecheck: Bool) async throws {
        let card = CardPrinting.fixture()
        let source = PausedScanMarket()
        let scan = ScanPrices(valuation: source)
        // Identical timestamps force publication order to be independent of wall time.
        await source.set(market([quote(card, .foil, 700)]))
        if operation == "reload" {
            await scan.load(card.id) {}
            await scan.pending[card.id]?.value
        }
        await source.hold(operation == "automatic" ? .refresh : .read)
        let watchdog = Task {
            try await Task.sleep(for: .seconds(15))
            Issue.record("No held quote request")
            await source.unblock()
        }
        defer { watchdog.cancel() }
        let older = Task {
            if operation == "reload" { await scan.reloadCached() }
            else { await scan.load(card.id) {} }
        }
        await source.waitForSnapshot()
        await source.set(market([quote(card, .foil, 1_500)], rate: 2))
        await scan.reloadCached()
        #expect(scan.value(for: card.id, finish: .foil)?.audMinorUnits == 3_000)
        await source.failReads(failRecheck)
        await source.resume()
        await older.value
        await scan.pending[card.id]?.value
        #expect(scan.value(for: card.id, finish: .foil)?.audMinorUnits == 3_000)
        #expect(scan.value(for: card.id, finish: .foil)?.rate?.audPerUSD == 2)
    }
}

extension ValueTests {
    @Test func returningToScanChecksTheAgeOfRetainedQuotesWithoutRefreshingTheNetwork() async throws {
        let store = try AppDatabase()
        let catalog = SessionCatalog()
        let card = catalog.river
        let source = PausedScanMarket()
        let scan = ScanSessionModel(
            repository: store, recognizer: PrintingResolver(catalog: catalog), valuation: source
        )
        let fresh = market([quote(card, .nonfoil, 2_000)])
        await source.set(fresh)
        await scan.prepare()
        await scan.selectManually(card)
        await scan.prices.pending[card.id]?.value
        #expect(scan.value(for: card, finish: .nonfoil)?.isStale == false)
        let later = MarketSnapshot(
            prices: fresh.prices, rate: fresh.rate, asOf: now.addingTimeInterval(MarketState.quoteLifetime)
        )
        await source.set(later)
        let refreshes = await source.refreshCount
        await scan.prepare()
        #expect(scan.value(for: card, finish: .nonfoil)?.isStale == true)
        #expect(scan.count == 1 && scan.highValue.count == 1)
        let afterReturn = await source.refreshCount
        #expect(afterReturn == refreshes)
    }

    @Test(arguments: ["return", "foreground", "summary"])
    func retainedQuotesAgeEvenIfTheLocalReadFails(event: String) async throws {
        let store = try AppDatabase()
        let catalog = SessionCatalog()
        let card = catalog.river
        let source = PausedScanMarket()
        let scan = ScanSessionModel(
            repository: store, recognizer: PrintingResolver(catalog: catalog), valuation: source
        )
        // The earlier snapshot was fresh when the session was last active.
        let then = Date.now.addingTimeInterval(-2 * MarketState.quoteLifetime)
        let price = PriceRecord(
            printingID: card.id, finish: .nonfoil, usdMinorUnits: 2_000, retrievedAt: then, source: "Fixture"
        )
        let rate = ExchangeRate(audPerUSD: 1, effectiveAt: then, retrievedAt: then, source: "Fixture")
        await source.set(MarketSnapshot(prices: [price.key: price], rate: rate, asOf: then))
        await scan.prepare()
        await scan.selectManually(card)
        await scan.prices.pending[card.id]?.value
        #expect(scan.value(for: card, finish: .nonfoil)?.isStale == false)
        let refreshes = await source.refreshCount
        await source.failReads(true)
        switch event {
        case "return": await scan.prepare()
        case "foreground": await scan.prices.reloadCached()
        default: await scan.end()
        }
        let value = try #require(scan.value(for: card, finish: .nonfoil))
        #expect(value.priceState == .stale)
        #expect(value.rateState == .stale)
        #expect(value.price == price && value.rate == rate)
        #expect(value.audMinorUnits == 2_000 && scan.highValue.count == 1)
        let after = await source.refreshCount
        #expect(after == refreshes)
    }

    @Test func anUnrelatedReadAndFailedRecheckCannotDiscardASuccessfulAutomaticQuote() async {
        let first = CardPrinting.fixture()
        let second = CardPrinting.fixture()
        let source = PausedScanMarket()
        let scan = ScanPrices(valuation: source)
        await source.set(market([quote(first, .foil, 700)]))
        await source.failReads(true)
        await source.hold(.refresh)
        let watchdog = Task {
            try await Task.sleep(for: .seconds(15))
            Issue.record("No held automatic quote")
            await source.unblock()
        }
        defer { watchdog.cancel() }
        await scan.load(first.id) {}
        await source.waitForSnapshot()
        let older = scan.pending[first.id]
        await source.failReads(false)
        await source.set(market([quote(second, .nonfoil, 1_500)], rate: 2))
        await scan.load(second.id) {}
        await scan.pending[second.id]?.value
        await source.failReads(true)
        await source.resume()
        await older?.value
        #expect(scan.value(for: first.id, finish: .foil)?.audMinorUnits == 1_400)
        #expect(scan.value(for: second.id, finish: .nonfoil)?.audMinorUnits == 3_000)
    }

    @Test(arguments: [false, true])
    func aReadCapturedBeforeAnAutomaticCommitCannotReplaceItsNewerPrices(failRecheck: Bool) async {
        let card = CardPrinting.fixture()
        let source = PausedScanMarket()
        let scan = ScanPrices(valuation: source)
        await source.set(market([quote(card, .foil, 700)]))
        await source.commitDuringRead(market([quote(card, .foil, 1_500)], rate: 2), failRecheck: failRecheck)
        let watchdog = Task {
            try await Task.sleep(for: .seconds(15))
            Issue.record("The automatic refresh did not complete during the held read")
            await source.unblock()
        }
        defer { watchdog.cancel() }
        await scan.load(card.id) {}
        await source.waitForSnapshot()
        let automatic = scan.pending[card.id]
        let overlapping = Task { await scan.reloadCached() }
        await automatic?.value
        #expect(scan.value(for: card.id, finish: .foil)?.audMinorUnits == 3_000)
        await source.resume()
        await overlapping.value
        #expect(scan.value(for: card.id, finish: .foil)?.audMinorUnits == 3_000)
        #expect(scan.value(for: card.id, finish: .foil)?.rate?.audPerUSD == 2)
        // A new read after recovery must still be able to replace this quote.
        await source.failReads(false)
        await source.set(market([quote(card, .foil, 1_600)], rate: 2))
        await scan.reloadCached()
        #expect(scan.value(for: card.id, finish: .foil)?.audMinorUnits == 3_200)
    }

    @Test(arguments: [false, true])
    func aDelayedRefreshNeverRevertsAnotherPrintingsRateOrRevivesAClearedScan(reset: Bool) async {
        let first = CardPrinting.fixture()
        let second = CardPrinting.fixture()
        let source = PausedScanMarket()
        let scan = ScanPrices(valuation: source)
        let price = quote(first, .foil, 700)
        await source.set(market([price]))
        await source.hold(.refresh)
        let watchdog = Task {
            try await Task.sleep(for: .seconds(15))
            Issue.record("No held exchange rate")
            await source.unblock()
        }
        defer { watchdog.cancel() }
        await scan.load(first.id) {}
        await source.waitForSnapshot()
        let older = scan.pending[first.id]
        if reset { scan.reset() }
        await source.set(market([price, quote(second, .nonfoil, 1_500)], rate: 2))
        await scan.load(second.id) {}
        await scan.pending[second.id]?.value
        #expect(scan.value(for: second.id, finish: .nonfoil)?.audMinorUnits == 3_000)
        await source.resume()
        await older?.value
        #expect(scan.value(for: second.id, finish: .nonfoil)?.audMinorUnits == 3_000)
        #expect(scan.value(for: first.id, finish: .foil)?.audMinorUnits == (reset ? nil : 1_400))
    }
}
