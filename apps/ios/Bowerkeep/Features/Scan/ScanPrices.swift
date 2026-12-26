import Foundation
import Observation

/// Read the local quote with the choice or confirmation. A slow rate or price
/// service can update the session later, without delaying the next scan.
@MainActor @Observable
final class ScanPrices {
    private let valuation: any ValuationService
    private var quotes: [UUID: MarketSnapshot] = [:]
    private var latestMarket: MarketSnapshot?
    @ObservationIgnored private var generation = UUID()
    @ObservationIgnored private var order = 0
    @ObservationIgnored private var marketOrder = 0
    @ObservationIgnored private var rateReadBarrier = 0
    @ObservationIgnored private var quoteOrder: [UUID: Int] = [:]
    @ObservationIgnored private(set) var pending: [UUID: Task<Void, Never>] = [:]

    init(valuation: any ValuationService) {
        self.valuation = valuation
    }

    func value(for id: UUID, finish: CardFinish) -> IndicativeValue? {
        guard let quote = quotes[id], let latestMarket else { return nil }
        // A rate applies to every printing, including earlier cards whose
        // prices were outside the scope of the latest request.
        return MarketSnapshot(
            prices: quote.prices, rate: latestMarket.rate, asOf: latestMarket.asOf,
            priceProblems: quote.priceProblems, rateProblem: latestMarket.rateProblem
        ).value(for: id, finish: finish)
    }

    func load(_ id: UUID, onRefresh: @escaping @MainActor () async -> Void) async {
        let token = generation
        // Register before suspending. A manual check can recover a printing
        // even if both of its first lookups failed or are still in flight.
        if quoteOrder[id] == nil { quoteOrder[id] = 0 }
        await read([id])
        guard generation == token, pending[id] == nil else { return }
        let request = nextOrder()
        pending[id] = Task { [weak self, valuation] in
            let updated = try? await valuation.refresh(.automatic, for: [id])
            guard let self, generation == token, !Task.isCancelled else { return }
            if let updated {
                // Respect newer results already displayed, but discard local
                // reads still carrying the pre-commit price or exchange rate.
                // Another printing's pending refresh may still supply a newer rate.
                publish(updated, for: [id], request: request)
                quoteOrder[id] = order
                rateReadBarrier = order
            }
            // A read started during the refresh can still be holding an old
            // price. Read again after the commit so that result cannot win.
            // A failed refresh may also have committed part of its work.
            if request != order || updated == nil { await read([id]) }
            guard generation == token, !Task.isCancelled else { return }
            pending[id] = nil
            await onRefresh()
        }
    }

    func reloadCached() async {
        updateAge(at: .now)
        await read(Set(quoteOrder.keys))
    }

    func updateAge(at date: Date) {
        guard let latestMarket else { return }
        self.latestMarket = latestMarket.evaluated(at: date)
    }

    private func read(_ ids: Set<UUID>) async {
        guard !ids.isEmpty else { return }
        let token = generation
        let request = nextOrder()
        guard let market = try? await valuation.cached(for: ids), generation == token else { return }
        publish(market, for: ids, request: request, includeRate: request > rateReadBarrier)
    }

    private func nextOrder() -> Int {
        order += 1
        return order
    }

    /// Wall-clock timestamps may tie or go backwards. For each printing and
    /// the shared rate, keep the newest successful read in this session.
    private func publish(_ market: MarketSnapshot, for ids: Set<UUID>, request: Int, includeRate: Bool = true) {
        if includeRate, request > marketOrder {
            latestMarket = market
            marketOrder = request
        }
        for id in ids where request > quoteOrder[id, default: 0] {
            quotes[id] = market
            quoteOrder[id] = request
        }
    }

    func reset() {
        generation = UUID()
        for task in pending.values { task.cancel() }
        pending.removeAll()
        quotes.removeAll()
        quoteOrder.removeAll()
        latestMarket = nil
        marketOrder = 0
        rateReadBarrier = 0
        order = 0
    }
}
