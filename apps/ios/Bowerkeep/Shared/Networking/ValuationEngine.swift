import Foundation
import Network

/// Serialize refreshes across suspension. A second caller reads the first one's
/// committed timestamps before deciding what to request. Local reads never wait for a refresh.
actor ValuationEngine: ValuationService {
    private let store: any MarketStore
    private let client: ScryfallClient
    private let rates: any ExchangeRateProvider
    private let isExpensive: @Sendable () async -> Bool
    private let now: @Sendable () -> Date
    private var refreshing = false
    private var waiting: [CheckedContinuation<Void, Never>] = []

    init(
        store: any MarketStore, client: ScryfallClient, rates: any ExchangeRateProvider,
        isExpensive: @escaping @Sendable () async -> Bool = NetworkCost.isExpensive,
        now: @escaping @Sendable () -> Date = { .now }
    ) {
        self.store = store
        self.client = client
        self.rates = rates
        self.isExpensive = isExpensive
        self.now = now
    }

    func cached(for ids: Set<UUID>?) async throws -> MarketSnapshot {
        try await store.marketSnapshot(for: ids, at: now())
    }

    func refresh(_ trigger: PriceRefresh, for ids: Set<UUID>?) async throws -> MarketSnapshot {
        let generation = await store.collectionGeneration
        if refreshing {
            await withCheckedContinuation { waiting.append($0) }
        }
        refreshing = true
        defer {
            if waiting.isEmpty { refreshing = false } else { waiting.removeFirst().resume() }
        }
        try Task.checkCancellation()
        guard await store.collectionGeneration == generation else { throw CancellationError() }
        let keys = try await targets(for: ids)
        var previous = try await cached(for: ids)
        guard !keys.isEmpty else { return previous }
        // An explicit null still has a retrieval date. Don't repeatedly request a missing price.
        let needed = keys.filter { !MarketState.isFresh(previous.prices[$0]?.retrievedAt, at: previous.asOf) }
        let needRate = !MarketState.isFresh(previous.rate?.retrievedAt, at: previous.asOf)
        guard !needed.isEmpty || needRate else { return previous }
        let manual = trigger == .manual
        if !manual, await isExpensive() {
            for key in needed { previous.priceProblems[key] = .expensiveNetwork }
            if needRate { previous.rateProblem = .expensiveNetwork }
            return previous
        }

        let failures = try await refreshPrices(needed, allowExpensive: manual, generation: generation)
        try Task.checkCancellation()
        var rateProblem: MarketProblem?
        if needRate {
            do {
                _ = try await rates.usdToAUD(allowExpensive: manual, generation: generation)
            } catch let problem as MarketProblem {
                rateProblem = problem
            }
        }
        // The provider writes through to the shared rate cache. Return both inputs
        // from one committed snapshot, including when the device clock changed.
        var latest = try await cached(for: ids)
        latest.priceProblems = failures
        latest.rateProblem = rateProblem
        return latest
    }

    /// A manual search or scan can request finish choices before the first copy is owned.
    /// Ordinary launch and collection refreshes consider only live copies in any location.
    private func targets(for ids: Set<UUID>?) async throws -> Set<PriceKey> {
        guard let ids else { return try await store.ownedPriceKeys() }
        let entries = try await store.cachedPrintings(for: .ids(Array(ids)))
        return Set(entries.flatMap { entry in
            entry.printing.finishes.map { PriceKey(printingID: entry.printing.id, finish: $0) }
        })
    }

    private func refreshPrices(
        _ keys: Set<PriceKey>, allowExpensive: Bool, generation: UUID
    ) async throws -> [PriceKey: MarketProblem] {
        let grouped = Dictionary(grouping: keys, by: \.printingID)
        let ids = grouped.keys.sorted { $0.uuidString < $1.uuidString }
        var failures: [PriceKey: MarketProblem] = [:]
        for start in stride(from: 0, to: ids.count, by: ScryfallClient.batchLimit) {
            let page = Array(ids[start...].prefix(ScryfallClient.batchLimit))
            do {
                let cards = try await client.collection(ids: page, allowExpensive: allowExpensive)
                try Task.checkCancellation()
                let retrieved = now()
                let printings = try cards.map { try $0.printing() }
                let prices = cards.flatMap { $0.priceRecords(at: retrieved) }
                try await store.cachePrintings(
                    printings, alias: nil, at: retrieved, prices: prices, generation: generation
                )

                let returned = Set(cards.map(\.id))
                let received = Set(prices.map(\.key))
                for id in page {
                    for key in grouped[id] ?? [] where !received.contains(key) {
                        failures[key] = returned.contains(id) ? .malformed : .notFound
                    }
                }
            } catch let error as CatalogError {
                let failure: MarketProblem
                switch error {
                case .invalidQuery, .malformed: failure = .malformed
                case .throttled: failure = .throttled
                case .notFound: failure = .notFound
                case .unavailable: failure = .unavailable
                }
                // A malformed page does not invalidate later IDs. A throttle or
                // outage applies to the whole client, so make no further requests.
                let stop = error == .throttled || error == .unavailable
                let end = stop ? ids.endIndex : start + page.count
                for id in ids[start..<end] {
                    for key in grouped[id] ?? [] { failures[key] = failure }
                }
                if stop { break }
            }
        }
        return failures
    }
}

enum NetworkCost {
    static func isExpensive() async -> Bool {
        let monitor = NWPathMonitor()
        let (stream, updates) = AsyncStream<Bool>.makeStream(bufferingPolicy: .bufferingNewest(1))
        monitor.pathUpdateHandler = { path in
            updates.yield(path.isExpensive)
            updates.finish()
        }
        monitor.start(queue: DispatchQueue(label: "au.com.leew.bowerkeep.network-cost"))
        defer { monitor.cancel() }
        for await expensive in stream { return expensive }
        return true
    }
}
