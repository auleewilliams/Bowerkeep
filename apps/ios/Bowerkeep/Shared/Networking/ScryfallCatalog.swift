import Foundation

struct ScryfallCatalog: CardCatalog {
    let client: ScryfallClient
    let cache: any CatalogCache
    var now: @Sendable () -> Date = { .now }

    func exact(setCode: String, collectorNumber: String) async throws -> CatalogResult {
        let code = setCode.trimmingCharacters(in: .whitespacesAndNewlines)
        let number = collectorNumber.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !code.isEmpty, !number.isEmpty else { throw CatalogError.invalidQuery }
        let hits = try await cache.cachedPrintings(for: .exact(setCode: code, collectorNumber: number))
        return try await lookup(hits, alias: nil) {
            try await client.exact(setCode: code, collectorNumber: number)
        }
    }

    func fuzzy(name: String) async throws -> CatalogResult {
        let title = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !title.isEmpty else { throw CatalogError.invalidQuery }
        let alias = title.lowercased()
        let hits = try await cache.cachedPrintings(for: .fuzzy(alias))
        return try await lookup(hits, alias: alias) { try await client.fuzzy(name: title) }
    }

    private func lookup(
        _ hits: [CachedPrinting], alias: String?, fetch: () async throws -> ScryfallCard?
    ) async throws -> CatalogResult {
        try Task.checkCancellation()
        let date = now()
        let previous = hits.map(\.printing)
        if !hits.isEmpty, hits.allSatisfy({ $0.isFresh(at: date) }) {
            return CatalogResult(printings: previous, isStale: false)
        }

        do {
            guard let card = try await fetch() else { throw CatalogError.notFound }
            let printing = try card.printing()
            // A refreshed exact match must never silently replace a different candidate.
            if alias == nil, previous.contains(where: { $0.id != printing.id }) {
                throw CatalogError.malformed
            }
            try await cache.cachePrintings([printing], alias: alias, at: now())
            return CatalogResult(printings: [printing], isStale: false)
        } catch let error as CatalogError {
            guard !previous.isEmpty || error == .notFound else { throw error }
            return CatalogResult(printings: previous, isStale: !previous.isEmpty, warning: error)
        }
    }

    func batch(ids: [UUID]) async throws -> CatalogResult {
        try Task.checkCancellation()
        var seen = Set<UUID>()
        let ordered = ids.filter { seen.insert($0).inserted }
        let cached = try await cache.cachedPrintings(for: .ids(ordered))
        var available: [UUID: CachedPrinting] = [:]
        for entry in cached { available[entry.printing.id] = entry }
        let date = now()
        let needed = ordered.filter { available[$0]?.isFresh(at: date) != true }
        var warning: CatalogError?

        // Save completed pages before fetching the next. An outage must not discard earlier results.
        for index in stride(from: 0, to: needed.count, by: ScryfallClient.batchLimit) {
            let page = Array(needed[index...].prefix(ScryfallClient.batchLimit))
            do {
                let response = try await client.collection(ids: page)
                let printings = try response.map { try $0.printing() }
                let retrieved = now()
                try await cache.cachePrintings(printings, alias: nil, at: retrieved)
                for printing in printings {
                    available[printing.id] = CachedPrinting(printing: printing, cachedAt: retrieved)
                }
                if printings.count != page.count { warning = .notFound }
            } catch let error as CatalogError {
                guard !available.isEmpty else { throw error }
                warning = error
                break
            }
        }
        let result = ordered.compactMap { available[$0] }
        let finished = now()
        return CatalogResult(
            printings: result.map(\.printing), isStale: result.contains { !$0.isFresh(at: finished) },
            warning: warning
        )
    }
}
