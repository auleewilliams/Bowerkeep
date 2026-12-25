import Foundation
import Observation

/// Read the local quote synchronously with the choice or confirmation. A slow rate
/// or price service can update the session later, without delaying the next scan.
@MainActor @Observable
final class ScanPrices {
    private let valuation: any ValuationService
    private var quotes: [UUID: MarketSnapshot] = [:]
    @ObservationIgnored private var generation = UUID()
    @ObservationIgnored private(set) var pending: [UUID: Task<Void, Never>] = [:]

    init(valuation: any ValuationService) {
        self.valuation = valuation
    }

    func value(for id: UUID, finish: CardFinish) -> IndicativeValue? {
        quotes[id]?.value(for: id, finish: finish)
    }

    func load(_ id: UUID, onRefresh: @escaping @MainActor () async -> Void) async {
        let token = generation
        if let cached = try? await valuation.cached(for: [id]), generation == token {
            quotes[id] = cached
        }
        guard generation == token, pending[id] == nil else { return }
        pending[id] = Task { [weak self, valuation] in
            let updated = try? await valuation.refresh(.automatic, for: [id])
            // A refresh can commit some prices even if the rate request fails.
            await onRefresh()
            guard let self, generation == token, !Task.isCancelled else { return }
            pending[id] = nil
            if let updated {
                quotes[id] = updated
                // A newly available rate also applies to earlier cards in this session.
                guard let rate = updated.rate else { return }
                for key in Array(quotes.keys) where key != id {
                    guard let previous = quotes[key], previous.rate != rate else { continue }
                    quotes[key] = MarketSnapshot(
                        prices: previous.prices, rate: rate, asOf: updated.asOf,
                        priceProblems: previous.priceProblems, rateProblem: updated.rateProblem
                    )
                }
            }
        }
    }

    func reset() {
        generation = UUID()
        for task in pending.values { task.cancel() }
        pending.removeAll()
        quotes.removeAll()
    }
}
