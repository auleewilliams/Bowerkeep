import Foundation
import Testing
@testable import Bowerkeep

/// A response that can be held until the local read or write has finished.
private actor HeldRate: HTTPTransport {
    private let requested = AsyncStream<Void>.makeStream()
    private let allowed = AsyncStream<Void>.makeStream()
    private(set) var requests: [URLRequest] = []

    func send(_ request: URLRequest) async throws -> HTTPResponse {
        requests.append(request)
        requested.continuation.finish()
        for await _ in allowed.stream {}
        try Task.checkCancellation()
        return CatalogStub.reply(#"{"date":"2024-01-02","base":"USD","quote":"AUD","rate":1.5}"#)
    }

    func waitForRequest() async {
        for await _ in requested.stream {}
    }

    func finish() { allowed.continuation.finish() }

    // Unblock both sides on a missing request or a write that waits for the network.
    nonisolated func failIfStalled() -> Task<Void, Error> {
        Task {
            try await Task.sleep(for: .seconds(10))
            Issue.record("A local inventory operation stalled while the exchange rate was held")
            await expire()
        }
    }

    private func expire() {
        requested.continuation.finish()
        allowed.continuation.finish()
    }
}

@Suite(.timeLimit(.minutes(2)))
@MainActor
struct CollectionLifecycleTests {
    @Test(arguments: [
        ["BOWERKEEP_UI_TEST": "1"], ["XCTestConfigurationFilePath": "Examples.xctestconfiguration"],
        ["XCTestBundlePath": "Examples.xctest"]
    ])
    func aTestHostCannotEvenRequestTheLiveStoreDirectory(environment: [String: String]) throws {
        do {
            _ = try AppServices.openDevice(environment: environment) {
                Issue.record("A test launch requested the live collection directory")
                throw CocoaError(.fileReadNoPermission)
            }
            Issue.record("A test host obtained live services")
        } catch AppServices.LaunchError.testHost {}
    }

    @Test func addingTheFirstManualPrintingIsLocalAndPicksUpItsRateWithoutRelaunching() async throws {
        let store = try AppDatabase()
        let now = Date(timeIntervalSince1970: 1_704_196_800)
        let id = UUID()
        let quote = CatalogStub.card(id).replacingOccurrences(of: #""usd_foil":"1.30""#, with: #""usd_foil":"14.00""#)
        let cards = CatalogStub([CatalogStub.reply(quote)])
        let rates = HeldRate()
        let watchdog = rates.failIfStalled()
        defer { watchdog.cancel() }
        let services = AppServices(database: store, cards: cards, rates: rates, isExpensive: { false }, now: { now })
        let model = CollectionModel(repository: store, valuation: services.valuation)
        await services.refreshOnLaunch()
        let initialRequests = await rates.requests
        #expect(initialRequests.isEmpty)
        let results = try await services.catalog.exact(setCode: "TST", collectorNumber: "42a")
        let card = try #require(results.printings.first)
        let added = try await model.add(card, finish: .foil, condition: .nearMint, to: .collection, quantity: 3)
        #expect(added.count == 3)
        #expect(model.copyCount == 3)
        let row = try #require(model.rows.first)
        #expect(model.value(for: row)?.price?.usdMinorUnits == 1_400)
        #expect(model.value(for: row)?.audMinorUnits == nil)
        model.filters.quick = .highValue
        #expect(model.rows.isEmpty)
        await rates.finish()
        await model.latestPriceUpdate?.value
        #expect(model.value(for: row)?.audMinorUnits == 2_100)
        #expect(model.visibleCount == 3)
        let requests = await rates.requests
        #expect(requests.count == 1)
        #expect(requests.first?.allowsExpensiveNetworkAccess == false)
        let lookups = await cards.requests
        #expect(lookups.map(\.url?.path) == ["/cards/tst/42a/en"])
        let saved = try await store.copies(of: id, includeDeleted: true)
        #expect(Set(saved) == Set(added))
    }

    @Test func manualAddFinishesPricingAfterOpeningTheTargetDeck() async throws {
        let store = try AppDatabase()
        let now = Date(timeIntervalSince1970: 1_704_196_800)
        let deck = try await store.createDeck(named: "Late winter")
        let card = CardPrinting.fixture(finishes: [.foil])
        let price = PriceRecord(printingID: card.id, finish: .foil, usdMinorUnits: 1_000,
                                retrievedAt: now, source: "Sample")
        try await store.cachePrintings([card], alias: nil, at: now, prices: [price])
        let rates = HeldRate()
        let watchdog = rates.failIfStalled()
        defer { watchdog.cancel() }
        let services = AppServices(database: store, cards: CatalogStub(), rates: rates,
                                   isExpensive: { false }, now: { now })
        let collection = CollectionModel(repository: store, valuation: services.valuation)
        let decks = DeckModel(repository: store, valuation: services.valuation)
        _ = try await collection.add(card, finish: .foil, condition: .nearMint, to: .deck(deck.id), quantity: 2)
        await rates.waitForRequest()
        collection.inventoryObserver = decks
        await decks.reload()
        #expect(decks.deck(deck.id)?.total.unpriced == 2)
        await rates.finish()
        await collection.latestPriceUpdate?.value
        #expect(decks.deck(deck.id)?.total.cents == 3_000)
        #expect(decks.deck(deck.id)?.total.unpriced == 0)
    }

    @Test func firstScansLateRateRefreshesAnAlreadyOpenFilteredCollection() async throws {
        let store = try AppDatabase()
        let now = Date(timeIntervalSince1970: 1_704_196_800)
        let catalog = SessionCatalog()
        let card = catalog.river
        let price = PriceRecord(printingID: card.id, finish: .nonfoil, usdMinorUnits: 1_400,
                                retrievedAt: now, source: "Sample market")
        try await store.cachePrintings([card], alias: nil, at: now, prices: [price])
        let rates = HeldRate()
        let watchdog = rates.failIfStalled()
        defer { watchdog.cancel() }
        let cards = CatalogStub()
        let services = AppServices(database: store, cards: cards, rates: rates,
                                   isExpensive: { false }, now: { now })
        let model = CollectionModel(repository: store, valuation: services.valuation)
        await services.refreshOnLaunch(updating: model)
        let initialRequests = await rates.requests
        #expect(initialRequests.isEmpty)
        let scan = ScanSessionModel(
            repository: store, recognizer: PrintingResolver(catalog: catalog), valuation: services.valuation
        )
        await scan.prepare()
        await scan.selectManually(card)
        #expect(scan.count == 1)
        await rates.waitForRequest()
        let refresh = try #require(scan.prices.pending[card.id])
        // Switch tabs only after filing. A save notification cannot satisfy this test.
        scan.inventoryObserver = model
        try await model.reload()
        let row = try #require(model.rows.first)
        #expect(model.value(for: row)?.price == price)
        #expect(model.value(for: row)?.audMinorUnits == nil)
        model.filters = CollectionFilters(quick: .highValue, search: "river", location: .collection)
        let active = model.filters
        #expect(model.visibleCount == 0)
        await rates.finish()
        await refresh.value
        #expect(scan.value(for: card, finish: .nonfoil)?.audMinorUnits == 2_100)
        #expect(model.value(for: row)?.audMinorUnits == 2_100)
        #expect(model.filters == active)
        #expect(model.visibleCount == 1)
        #expect(model.rows.map(\.printing.id) == [card.id])
        let requests = await rates.requests
        let lookups = await cards.requests
        #expect(requests.count == 1)
        #expect(lookups.isEmpty)
    }

    @Test func addingInCollectionUpdatesARetainedScansRateEvenAfterSwitchingBackToScan() async throws {
        let store = try AppDatabase()
        let date = Date(timeIntervalSince1970: 1_704_196_800)
        let catalog = SessionCatalog()
        let card = catalog.river
        let price = PriceRecord(printingID: card.id, finish: .nonfoil, usdMinorUnits: 1_400,
                                retrievedAt: date, source: "Fixture")
        try await store.cachePrintings([card], alias: nil, at: date, prices: [price])
        let offline = AppServices(database: store, cards: CatalogStub(), rates: CatalogStub(),
                                  isExpensive: { true }, now: { date })
        let scan = ScanSessionModel(
            repository: store, recognizer: PrintingResolver(catalog: catalog), valuation: offline.valuation
        )
        await scan.prepare()
        await scan.selectManually(card)
        await scan.prices.pending[card.id]?.value
        #expect(scan.count == 1 && scan.highValue.isEmpty)
        let rates = HeldRate()
        let watchdog = rates.failIfStalled()
        defer { watchdog.cancel() }
        let online = AppServices(database: store, cards: CatalogStub(), rates: rates,
                                 isExpensive: { false }, now: { date })
        let collection = CollectionModel(repository: store, valuation: online.valuation)
        collection.scanPrices = scan.prices
        _ = try await collection.add(card, finish: .nonfoil, condition: .nearMint, to: .collection, quantity: 1)
        await rates.waitForRequest()
        #expect(scan.highValue.isEmpty)
        await rates.finish()
        await collection.latestPriceUpdate?.value
        #expect(scan.highValue.count == 1 && scan.count == 1)
        #expect(scan.value(for: card, finish: .nonfoil)?.audMinorUnits == 2_100)
    }

    @Test func anOpenCollectionPicksUpALateLaunchRefreshWithoutChangingTheFilter() async throws {
        let store = try AppDatabase()
        let now = Date(timeIntervalSince1970: 1_704_196_800)
        let card = CardPrinting.fixture(finishes: [.foil])
        let price = PriceRecord(printingID: card.id, finish: .foil, usdMinorUnits: 1_400,
                                retrievedAt: now, source: "Sample market")
        try await store.cachePrintings([card], alias: nil, at: now, prices: [price])
        _ = try await store.add(card, finish: .foil, condition: .played, to: .collection, quantity: 2)
        let rates = HeldRate()
        let watchdog = rates.failIfStalled()
        defer { watchdog.cancel() }
        let services = AppServices(database: store, cards: CatalogStub(), rates: rates,
                                   isExpensive: { false }, now: { now })
        let model = CollectionModel(repository: store, valuation: services.valuation)
        let launch = Task { await services.refreshOnLaunch(updating: model) }
        await rates.waitForRequest()
        try await model.reload()
        model.filters.quick = .highValue
        #expect(model.rows.isEmpty)
        await rates.finish()
        await launch.value
        #expect(model.filters.quick == .highValue)
        #expect(model.visibleCount == 2)
        let row = try #require(model.rows.first)
        #expect(model.value(for: row)?.audMinorUnits == 2_100)
    }

    @Test func rapidAddsWhileTheRateIsPendingKeepBothPrintingsAndRefreshTheirOwnFinishes() async throws {
        let now = Date(timeIntervalSince1970: 1_704_196_800)
        let store = try AppDatabase()
        let first = CardPrinting.fixture(name: "Silver Shore", number: "7", finishes: [.foil])
        let second = CardPrinting.fixture(name: "Blue Inlet", number: "8", finishes: [.etched])
        try await store.cachePrintings([first, second], alias: nil, at: now, prices: [
            PriceRecord(printingID: first.id, finish: .foil, usdMinorUnits: 1_400, retrievedAt: now, source: "Fixture"),
            PriceRecord(printingID: second.id, finish: .etched, usdMinorUnits: 400, retrievedAt: now, source: "Fixture")
        ])
        let cards = CatalogStub()
        let rates = HeldRate()
        let watchdog = rates.failIfStalled()
        defer { watchdog.cancel() }
        let services = AppServices(database: store, cards: cards, rates: rates, isExpensive: { false }, now: { now })
        let model = CollectionModel(repository: store, valuation: services.valuation)
        let a = try await model.add(first, finish: .foil, condition: .nearMint, to: .collection, quantity: 1)
        await rates.waitForRequest()
        let b = try await model.add(second, finish: .etched, condition: .played, to: .collection, quantity: 2)
        #expect(model.copyCount == 3)
        #expect(model.printingCount == 2)
        #expect(model.rows.allSatisfy { model.value(for: $0)?.audMinorUnits == nil })
        await rates.finish()
        await model.latestPriceUpdate?.value
        let groupValues = model.rows.compactMap { model.value(for: $0)?.audMinorUnits }
        #expect(groupValues.sorted() == [600, 2_100])
        model.filters.quick = .highValue
        #expect(model.rows.map(\.printing.id) == [first.id])
        #expect(model.visibleCount == 1)
        let live = try await store.copies(of: nil, includeDeleted: true)
        #expect(Set(live) == Set(a + b))
        let rateRequests = await rates.requests
        #expect(rateRequests.count == 1)
        let lookups = await cards.requests
        #expect(lookups.isEmpty)
    }

    @Test(arguments: [false, true])
    func unavailableRatesAndExpensiveNetworksNeverRepeatOrRejectAManualAdd(expensive: Bool) async throws {
        let store = try AppDatabase()
        let now = Date(timeIntervalSince1970: 1_704_196_800)
        let card = CardPrinting.fixture(finishes: [.foil])
        let price = PriceRecord(printingID: card.id, finish: .foil, usdMinorUnits: 1_400,
                                retrievedAt: now, source: "Sample market")
        try await store.cachePrintings([card], alias: nil, at: now, prices: [price])
        let cards = CatalogStub()
        let rates = CatalogStub()
        let services = AppServices(database: store, cards: cards, rates: rates, isExpensive: { expensive }, now: { now })
        let model = CollectionModel(repository: store, valuation: services.valuation)
        let added = try await model.add(card, finish: .foil, condition: .played, to: .collection, quantity: 1)
        await model.latestPriceUpdate?.value
        let row = try #require(model.rows.first)
        #expect(model.value(for: row)?.audMinorUnits == nil)
        #expect(model.value(for: row)?.price == price)
        #expect(model.copyCount == 1)
        let saved = try await store.copies(of: nil, includeDeleted: true)
        #expect(saved == added)
        let rateRequests = await rates.requests
        #expect(rateRequests.count == (expensive ? 0 : 1))
        let lookups = await cards.requests
        #expect(lookups.isEmpty)
    }
}
