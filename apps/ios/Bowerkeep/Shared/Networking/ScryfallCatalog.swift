import Foundation

struct ScryfallCatalog: PrintingCatalog {
    let client: ScryfallClient
    let cache: any CatalogCache
    var now: @Sendable () -> Date = { .now }

    func exact(setCode: String, collectorNumber: String) async throws -> CatalogResult {
        let code = setCode.trimmingCharacters(in: .whitespacesAndNewlines)
        let number = collectorNumber.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !code.isEmpty, !number.isEmpty else { throw CatalogError.invalidQuery }
        let generation = await cache.collectionGeneration
        let hits = try await cache.cachedPrintings(for: .exact(setCode: code, collectorNumber: number))
        return try await lookup(hits, alias: nil, generation: generation) {
            try await client.exact(setCode: code, collectorNumber: number)
        }
    }

    func fuzzy(name: String) async throws -> CatalogResult {
        let title = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !title.isEmpty else { throw CatalogError.invalidQuery }
        let alias = title.lowercased().precomposedStringWithCanonicalMapping
        let generation = await cache.collectionGeneration
        let hits = try await cache.cachedPrintings(for: .fuzzy(alias))
        return try await lookup(hits, alias: alias, generation: generation) {
            try await client.fuzzy(name: title)
        }
    }

    func allPrintings(of printing: CardPrinting) async throws -> CatalogResult {
        try Task.checkCancellation()
        guard printing.isSelectable else { throw CatalogError.invalidQuery }
        let generation = await cache.collectionGeneration
        let hits = try await cache.cachedPrintings(for: .editions(printing))
        let date = now()
        let previous = hits.map(\.printing)
        if previous.contains(where: { $0.hasSameIdentity(as: printing) }),
           hits.allSatisfy({ $0.isFresh(at: date) }) {
            // A later exact or batch lookup can reveal another edition before expiry.
            let known = try await cache.cachedPrintings(for: .knownEditions(printing))
            if Set(known.map(\.printing.id)) == Set(previous.map(\.id)) {
                return CatalogResult(printings: known.map(\.printing), isStale: false)
            }
        }

        do {
            let response = try await client.editions(of: printing)
            try Task.checkCancellation()
            let results = try response.map { try $0.printing() }
            let retrieved = now()
            try await cache.cacheEditionSearch(
                results, for: printing, at: retrieved,
                prices: response.flatMap { $0.priceRecords(at: retrieved) }, generation: generation
            )
            return CatalogResult(printings: results, isStale: false)
        } catch let error as CatalogError {
            // A named result can still be reviewed offline. Never mark a partial
            // set of individually cached printings as a complete search.
            let known = try await cache.cachedPrintings(for: .knownEditions(printing))
            var available = known.map(\.printing)
            if !available.contains(where: { $0.id == printing.id }) { available.append(printing) }
            return CatalogResult(printings: available, isStale: true, warning: error)
        }
    }

    private func lookup(
        _ hits: [CachedPrinting], alias: String?, generation: UUID, fetch: () async throws -> ScryfallCard?
    ) async throws -> CatalogResult {
        try Task.checkCancellation()
        let date = now()
        let previous = hits.map(\.printing)
        // The named endpoint only returns one printing. Another name request cannot
        // refresh every older edition, so leave those timestamps to the ID refresh.
        let hasStale = hits.contains { !$0.isFresh(at: date) }
        if !hits.isEmpty, !hasStale || (alias != nil && hits.contains { $0.isFresh(at: date) }) {
            return CatalogResult(printings: previous, isStale: hasStale)
        }

        do {
            guard let card = try await fetch() else { throw CatalogError.notFound }
            let printing = try card.printing()
            // A refreshed exact match must never silently replace a different candidate.
            if alias == nil, previous.contains(where: { $0.id != printing.id }) {
                throw CatalogError.malformed
            }
            let retrieved = now()
            try await cache.cachePrintings(
                [printing], alias: alias, at: retrieved, prices: card.priceRecords(at: retrieved),
                generation: generation
            )
            // Other lookups can populate the cache during HTTP. Re-read the whole
            // match set so a second exact identity cannot be silently discarded.
            let query: CatalogQuery = alias.map { .fuzzy($0) }
                ?? .exact(setCode: printing.setCode, collectorNumber: printing.collectorNumber)
            let current = try await cache.cachedPrintings(for: query)
            if alias == nil, !current.contains(where: { $0.printing == printing }) {
                throw CatalogError.malformed
            }
            return CatalogResult(
                printings: current.map(\.printing), isStale: current.contains { !$0.isFresh(at: retrieved) }
            )
        } catch let error as CatalogError {
            guard !previous.isEmpty || error == .notFound else { throw error }
            return CatalogResult(printings: previous, isStale: !previous.isEmpty, warning: error)
        }
    }

    func batch(ids: [UUID]) async throws -> CatalogResult {
        try Task.checkCancellation()
        var seen = Set<UUID>()
        let ordered = ids.filter { seen.insert($0).inserted }
        let generation = await cache.collectionGeneration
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
                let prices = response.flatMap { $0.priceRecords(at: retrieved) }
                try await cache.cachePrintings(
                    printings, alias: nil, at: retrieved, prices: prices, generation: generation
                )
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
