import Foundation
import Testing
@testable import Bowerkeep

private actor SearchStub: CardCatalog {
    private(set) var lookups: [String] = []
    let card = CardPrinting.fixture(name: "River Gate")

    func fuzzy(name: String) throws -> CatalogResult {
        lookups.append(name)
        if name == "Offline" { throw URLError(.notConnectedToInternet) }
        return CatalogResult(printings: name == card.name ? [card] : [], isStale: true)
    }

    func exact(setCode: String, collectorNumber: String) -> CatalogResult {
        lookups.append("\(setCode)/\(collectorNumber)")
        return CatalogResult(printings: [card], isStale: false)
    }

    func batch(ids: [UUID]) -> CatalogResult {
        Issue.record("Manual search should use a name or exact set and number")
        return CatalogResult(printings: [], isStale: false)
    }
}

@MainActor
struct ManualSearchTests {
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
}
