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
    @ObservationIgnored private var requested: Set<UUID> = []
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
        requested.insert(id)
        await read([id])
        guard generation == token, pending[id] == nil else { return }
        pending[id] = Task { [weak self, valuation] in
            let updated = try? await valuation.refresh(.automatic, for: [id])
            guard let self, generation == token, !Task.isCancelled else { return }
            if let updated {
                publish(updated, for: [id])
            } else {
                // A failed refresh may have committed some of its work.
                await read([id])
            }
            guard generation == token, !Task.isCancelled else { return }
            pending[id] = nil
            await onRefresh()
        }
    }

    /// A lookup can change the local price even when no copy was filed.
    /// Do not register a new printing or schedule another network refresh.
    func reloadRetained(_ id: UUID) async {
        guard requested.contains(id) else { return }
        await read([id])
    }

    /// An unscoped manual refresh includes the whole market. Keep its
    /// result available even when a subsequent local read fails.
    func reloadCached(after refresh: MarketSnapshot? = nil) async {
        guard !requested.isEmpty else { return }
        latestMarket = latestMarket?.evaluated(at: .now)
        if let refresh { publish(refresh, for: requested) }
        await read(requested)
    }

    private func read(_ ids: Set<UUID>) async {
        let token = generation
        guard let market = try? await valuation.cached(for: ids), generation == token else { return }
        publish(market, for: ids)
    }

    // A read can start during an automatic refresh and capture prices either
    // before or after it commits. Only the capture order distinguishes them.
    private func publish(_ market: MarketSnapshot, for ids: Set<UUID>) {
        if market.isNewer(than: latestMarket) { latestMarket = market }
        for id in ids where market.isNewer(than: quotes[id]) {
            quotes[id] = market
        }
    }

    func reset() {
        generation = UUID()
        for task in pending.values { task.cancel() }
        pending.removeAll()
        quotes.removeAll()
        requested.removeAll()
        latestMarket = nil
    }
}
