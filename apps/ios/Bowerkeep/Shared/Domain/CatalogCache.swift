import Foundation

enum CatalogQuery: Sendable {
    case exact(setCode: String, collectorNumber: String)
    case fuzzy(String)
    case editions(CardPrinting)
    case knownEditions(CardPrinting)
    case ids([UUID])
}

struct CachedPrinting: Sendable {
    let printing: CardPrinting
    let cachedAt: Date?

    func isFresh(at now: Date) -> Bool {
        guard let cachedAt else { return false }
        return (0.0..<86_400.0).contains(now.timeIntervalSince(cachedAt))
    }
}

protocol CatalogCache: Sendable {
    func cachedPrintings(for query: CatalogQuery) async throws -> [CachedPrinting]
    func cachePrintings(
        _ printings: [CardPrinting], alias: String?, at date: Date, prices: [PriceRecord]
    ) async throws
    func cacheEditionSearch(
        _ printings: [CardPrinting], for seed: CardPrinting, at date: Date, prices: [PriceRecord]
    ) async throws
}
