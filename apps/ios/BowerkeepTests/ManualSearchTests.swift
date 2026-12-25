import Foundation
import Testing
@testable import Bowerkeep

private actor SearchStub: PrintingCatalog {
    private(set) var lookups: [String] = []
    private var pendingEdit: (@MainActor @Sendable () -> Void)?
    let card = CardPrinting.fixture(name: "River Gate")

    func beforeNextResponse(_ edit: @escaping @MainActor @Sendable () -> Void) {
        pendingEdit = edit
    }

    private func applyEdit() async {
        let edit = pendingEdit
        pendingEdit = nil
        await edit?()
    }

    func fuzzy(name: String) async throws -> CatalogResult {
        lookups.append(name)
        await applyEdit()
        if name == "Offline" { throw URLError(.notConnectedToInternet) }
        return CatalogResult(printings: name == card.name ? [card] : [], isStale: true)
    }

    func exact(setCode: String, collectorNumber: String) async -> CatalogResult {
        lookups.append("\(setCode)/\(collectorNumber)")
        await applyEdit()
        return CatalogResult(printings: [card], isStale: false)
    }

    func allPrintings(of printing: CardPrinting) async throws -> CatalogResult {
        lookups.append("editions")
        await applyEdit()
        return CatalogResult(printings: [card], isStale: true, warning: .unavailable)
    }

    func batch(ids: [UUID]) -> CatalogResult {
        Issue.record("Manual search should use a name or exact set and number")
        return CatalogResult(printings: [], isStale: false)
    }
}

@MainActor
struct ManualSearchTests {
    @Test func aManualLookupUsesTheSameLocalCatalogueAndMarketAsLaunch() async throws {
        let id = UUID()
        let now = Date(timeIntervalSince1970: 1_704_196_800)
        let cards = CatalogStub([CatalogStub.reply(CatalogStub.card(id))])
        let rates = CatalogStub()
        let services = try AppServices(
            database: AppDatabase(), cards: cards, rates: rates, isExpensive: { false }, now: { now }
        )
        await services.refreshOnLaunch()
        let model = ManualSearchModel(catalog: services.catalog)
        model.setCode = "TST"
        model.collectorNumber = "42a"
        await model.search()
        #expect(model.matches.map(\.id) == [id])
        let saved = try await services.valuation.cached(for: [id])
        #expect(saved.value(for: id, finish: .foil).price?.usdMinorUnits == 130)
        #expect(saved.value(for: id, finish: .etched).price?.usdMinorUnits == 201)
        model.reset()
        model.query = "Dawn & Dusk"
        await model.search()
        #expect(model.matches.map(\.id) == [id])
        let requests = await cards.requests
        #expect(requests.map(\.url?.path) == ["/cards/tst/42a/en"])
        let rateRequests = await rates.requests
        #expect(rateRequests.isEmpty)
        let inventory = try await services.repository.copies(of: nil, includeDeleted: true)
        #expect(inventory.isEmpty)
    }

    @Test(arguments: ["Lantern’s Crossing", "Lantern's Crossing"])
    func manualAddFindsTheCachedTitleWithEitherKeyboardApostrophe(_ storedName: String) async throws {
        let store = try AppDatabase()
        let date = Date(timeIntervalSinceReferenceDate: 500)
        let offline = CatalogStub()
        let catalog = ScryfallCatalog(
            client: ScryfallClient(transport: offline, clock: offline), cache: store, now: { date }
        )
        let card = CardPrinting.fixture(name: storedName, number: "12")
        // Exact set/number hits have no fuzzy alias. The phone keyboard may
        // use different punctuation when the same card is added by name.
        try await store.cachePrintings([card], alias: nil, at: date)
        let model = ManualSearchModel(catalog: catalog)
        let typed = storedName.contains("’") ? "Lantern's Crossing" : "Lantern’s Crossing"
        model.query = typed
        await model.search()
        #expect(model.query == typed)
        #expect(model.matches == [card])
        #expect(model.message == nil)
        #expect(!model.stale)
        let requests = await offline.requests
        #expect(requests.isEmpty)
        let owned = try await store.copies(of: nil, includeDeleted: true)
        #expect(owned.isEmpty)
    }

    @Test func manualAddKeepsEveryCachedEditionAcrossMixedApostrophesForExplicitChoice() async throws {
        let date = Date(timeIntervalSinceReferenceDate: 500)
        let store = try AppDatabase()
        let straight = CardPrinting.fixture(name: "Wren's Path at Day's End", number: "10")
        let mixed = CardPrinting.fixture(name: "Wren’s Path at Day's End", number: "21")
        let other = CardPrinting.fixture(name: "Wrens Path at Days End", number: "23")
        try await store.cachePrintings([mixed, other, straight], alias: nil, at: date)
        let offline = CatalogStub()
        let catalog = ScryfallCatalog(
            client: ScryfallClient(transport: offline, clock: offline), cache: store, now: { date }
        )
        let model = ManualSearchModel(catalog: catalog)
        for query in [straight.name, mixed.name, "WREN‘S PATH AT DAY’S END"] {
            model.query = query
            await model.search()
            #expect(model.matches == [straight, mixed])
            #expect(model.message == nil)
        }
        model.query = other.name
        await model.search()
        #expect(model.matches == [other])
        let requests = await offline.requests
        #expect(requests.isEmpty)
        let before = try await store.copies(of: nil, includeDeleted: true)
        #expect(before.isEmpty)
        model.query = straight.name
        await model.search()
        let selected = try #require(model.matches.first { $0.id == mixed.id })
        let library = CollectionModel(repository: store)
        let saved = try await library.add(selected, finish: .foil, condition: .played, to: .collection, quantity: 1)
        #expect(saved.map(\.printingID) == [mixed.id])
        #expect(library.rows.map(\.printing) == [mixed])
        #expect(library.copyCount == 1)
    }

    @Test func cameraFallbackCanFindAnExactCachedPrintingWhileOffline() async throws {
        let store = try AppDatabase()
        let card = CardPrinting.fixture(name: "River Gate")
        let recorded = Date(timeIntervalSinceReferenceDate: 500)
        try await store.cachePrintings([card], alias: nil, at: recorded)
        let offline = CatalogStub()
        let catalog = ScryfallCatalog(
            client: ScryfallClient(transport: offline, clock: offline),
            cache: store, now: { recorded.addingTimeInterval(86_401) }
        )
        let model = ManualSearchModel(catalog: catalog)
        model.setCode = "tst"
        model.collectorNumber = "42a"
        await model.search()
        #expect(model.matches == [card])
        #expect(model.stale)
        #expect(model.message == nil)
        let requests = await offline.requests
        #expect(requests.map(\.url?.path) == ["/cards/tst/42a/en"])
    }

    @Test func searchOnlyRunsAfterACompleteExplicitRequest() async {
        let stub = SearchStub()
        let model = ManualSearchModel(catalog: stub)
        model.query = "   "
        await model.search()
        model.setCode = " tSt "
        await model.search()
        let empty = await stub.lookups
        #expect(empty.isEmpty)
        #expect(model.matches.isEmpty)
        model.collectorNumber = "42a "
        await model.search()
        let exact = await stub.lookups
        #expect(exact == ["TST/42a"])
        #expect(model.matches.map(\.name) == ["River Gate"])
        #expect(!model.stale)
    }

    @Test func invalidCollectorInputIsNotReportedAsANetworkOutageOrMiss() async throws {
        let stub = CatalogStub()
        let catalog = ScryfallCatalog(client: ScryfallClient(transport: stub, clock: stub), cache: try AppDatabase())
        let model = ManualSearchModel(catalog: catalog)
        model.setCode = "TST"
        model.collectorNumber = "42/200"
        await model.search()
        #expect(model.matches.isEmpty)
        #expect(model.message != nil)
        #expect(model.message != .unavailable)
        #expect(model.message != .noResults)
        let requests = await stub.requests
        #expect(requests.isEmpty)
    }

    @Test func printedPaddingFindsTheCorrectCachedCollectorAndPreservesSuffixesOffline() async throws {
        let store = try AppDatabase()
        let numbers = ["42", "42a", "42★", "0", "A007"]
        let cards = numbers.map { CardPrinting.fixture(number: $0) }
        let date = Date(timeIntervalSinceReferenceDate: 500)
        try await store.cachePrintings(cards, alias: nil, at: date)
        let offline = CatalogStub()
        let catalog = ScryfallCatalog(
            client: ScryfallClient(transport: offline, clock: offline), cache: store, now: { date }
        )
        let model = ManualSearchModel(catalog: catalog)
        model.setCode = "TST"
        for (input, card) in zip(["0042", "0042a", "0042★", "0000", "A007"], cards) {
            model.collectorNumber = input
            await model.search()
            #expect(model.collectorNumber == input)
            #expect(model.matches == [card])
            #expect(model.message == nil)
        }
        let requests = await offline.requests
        #expect(requests.isEmpty)
        let copies = try await store.copies(of: nil, includeDeleted: true)
        #expect(copies.isEmpty)
    }

    #if DEBUG && targetEnvironment(simulator)
    @Test func thePrintedDemoNumberCanBeEnteredLiterallyInManualSearch() async {
        let model = ManualSearchModel(catalog: SimulatedCatalog())
        model.setCode = "TST"
        model.collectorNumber = "0042"
        await model.search()
        #expect(model.matches.map(\.name) == ["River Gate"])
        #expect(model.matches.map(\.collectorNumber) == ["42"])
    }
    #endif

    @Test func editingTheQueryClearsTheOldPrintingAndDistinguishesAMissFromAnOutage() async {
        let stub = SearchStub()
        let model = ManualSearchModel(catalog: stub)
        model.query = " River Gate "
        await model.search()
        #expect(model.stale)
        #expect(model.matches.map(\.name) == ["River Gate"])
        model.query = "Dawn"
        #expect(model.matches.isEmpty)
        #expect(!model.stale)
        await model.search()
        #expect(model.message == .noResults)
        model.query = "Offline"
        await model.search()
        #expect(model.message == .unavailable)
        #expect(model.matches.isEmpty)
        let requests = await stub.lookups
        #expect(requests == ["River Gate", "Dawn", "Offline"])
    }

    @Test(arguments: ["River Gate", "Dawn", "Offline"])
    func aLateResponseOrErrorCannotAppearUnderANewTitle(_ requested: String) async {
        let stub = SearchStub()
        let model = ManualSearchModel(catalog: stub)
        model.query = requested
        await stub.beforeNextResponse { model.query = "Different card" }
        await model.search()
        #expect(model.query == "Different card")
        #expect(model.matches.isEmpty)
        #expect(model.message == nil)
        #expect(!model.stale)
        let requests = await stub.lookups
        #expect(requests == [requested])
    }

    @Test func editingTheNumberBeforeAnExactResponsePreventsAnIncorrectPrinting() async {
        let stub = SearchStub()
        let model = ManualSearchModel(catalog: stub)
        model.setCode = "TST"
        model.collectorNumber = "42a"
        await stub.beforeNextResponse { model.collectorNumber = "42b" }
        await model.search()
        #expect(model.collectorNumber == "42b")
        #expect(model.matches.isEmpty)
        #expect(model.message == nil)
        let requests = await stub.lookups
        #expect(requests == ["TST/42a"])
    }
}

extension ManualSearchTests {
    @Test func incompleteEditionResultsRemainSelectableAndLateOnesCannotReplaceANewSearch() async throws {
        let stub = SearchStub()
        let model = ManualSearchModel(catalog: stub)
        model.query = "River Gate"
        await model.search()
        let seed = try #require(model.matches.first)
        await model.viewAllPrintings(of: seed)
        #expect(model.message == .incomplete)
        #expect(model.matches == [seed])
        #expect(model.stale)
        #expect(model.canExpand(seed))
        await stub.beforeNextResponse { model.query = "New title" }
        await model.viewAllPrintings(of: seed)
        #expect(model.query == "New title")
        #expect(model.matches.isEmpty)
        #expect(!model.searching)
        #expect(model.message == nil)
        #expect(!model.stale)
        #expect(!model.canExpand(seed))
        let queries = await stub.lookups
        #expect(queries == ["River Gate", "editions", "editions"])
    }
}
