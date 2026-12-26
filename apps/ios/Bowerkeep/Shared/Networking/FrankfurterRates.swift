import Foundation

struct FrankfurterRates: ExchangeRateProvider {
    let store: any ExchangeRateCache
    var transport: any HTTPTransport = URLSessionTransport()
    var now: @Sendable () -> Date = { .now }

    private struct Observation: Decodable {
        let base: String
        let quote: String
        let date: ServiceDay
        let rate: Decimal
    }

    func usdToAUD(allowExpensive: Bool, generation expected: UUID?) async throws -> ExchangeRate {
        try Task.checkCancellation()
        let generation = await store.collectionGeneration
        if let expected, expected != generation { throw CancellationError() }
        let old = try await store.cachedRate()
        if let old, MarketState.isFresh(old.retrievedAt, at: now()) { return old }

        // Frankfurter's default endpoint blends providers. Only use ECB observations.
        guard let url = URL(string: "https://api.frankfurter.dev/v2/providers/ecb/rate/usd/aud") else {
            throw MarketProblem.unavailable
        }
        var request = URLRequest(url: url)
        request.allowsExpensiveNetworkAccess = allowExpensive
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        let response: HTTPResponse
        do {
            response = try await transport.send(request)
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            try Task.checkCancellation()
            throw MarketProblem.unavailable
        }
        try Task.checkCancellation()
        switch response.status {
        case 200: break
        case 404: throw MarketProblem.notFound
        case 429: throw MarketProblem.throttled
        default: throw MarketProblem.unavailable
        }

        let retrieved = now()
        guard let value = try? JSONDecoder().decode(Observation.self, from: response.body),
              value.base == "USD", value.quote == "AUD",
              !value.rate.isNaN, value.rate > 0,
              value.date.date <= retrieved,
              value.date.date >= (old?.effectiveAt ?? .distantPast) else {
            throw MarketProblem.malformed
        }
        let rate = ExchangeRate(
            audPerUSD: value.rate, effectiveAt: value.date.date,
            retrievedAt: retrieved, source: "Frankfurter (ECB)"
        )
        try await store.cacheRate(rate, generation: generation)
        return rate
    }
}
