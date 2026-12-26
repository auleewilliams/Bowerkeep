import Foundation

struct PriceKey: Hashable, Sendable {
    let printingID: UUID
    let finish: CardFinish
}

extension PriceRecord {
    var key: PriceKey { PriceKey(printingID: printingID, finish: finish) }
}

enum PriceRefresh: Sendable {
    case automatic, manual
}

enum MarketProblem: Error, Equatable, Sendable {
    case malformed, notFound, unavailable, throttled, expensiveNetwork
}

enum MarketState: Sendable {
    case current, stale, missing

    static let quoteLifetime: TimeInterval = 86_400
    static let effectiveRateLifetime = 6 * quoteLifetime

    static func isFresh(_ date: Date?, at now: Date) -> Bool {
        guard let date else { return false }
        return (0..<quoteLifetime).contains(now.timeIntervalSince(date))
    }

    static func rateState(_ rate: ExchangeRate?, at now: Date) -> Self {
        guard let rate else { return .missing }
        // Effective dates are UTC midnights. Allow today and five prior days for long
        // weekends, independently of how recently the provider was contacted.
        guard isFresh(rate.retrievedAt, at: now),
              (0..<effectiveRateLifetime).contains(now.timeIntervalSince(rate.effectiveAt)) else { return .stale }
        return .current
    }
}

enum AUDConversion {
    /// Both currencies use cents. Multiply once in base ten, then round half a cent up.
    static func minorUnits(usd: Int64, rate: Decimal) -> Int64? {
        guard usd >= 0, !rate.isNaN, rate > 0 else { return nil }
        var amount = Decimal(usd)
        var factor = rate
        var product = Decimal()
        guard NSDecimalMultiply(&product, &amount, &factor, .plain) == .noError else { return nil }
        var rounded = Decimal()
        NSDecimalRound(&rounded, &product, 0, .plain)
        guard rounded >= 0, rounded <= Decimal(Int64.max) else { return nil }
        return NSDecimalNumber(decimal: rounded).int64Value
    }
}

/// A per-copy indicative retail value. Each input retains its own source and timestamp.
/// A failed refresh can coexist with a usable older value.
struct IndicativeValue: Sendable {
    let price: PriceRecord?
    let rate: ExchangeRate?
    let priceState: MarketState
    let rateState: MarketState
    let priceProblem: MarketProblem?
    let rateProblem: MarketProblem?
    let audMinorUnits: Int64?

    var isStale: Bool { priceState == .stale || rateState == .stale }
}

struct MarketSnapshot: Sendable {
    let prices: [PriceKey: PriceRecord]
    let rate: ExchangeRate?
    var asOf: Date
    // Constructed inside the serialized store read. This instant orders
    // snapshots even when wall time changes or their delivery is delayed.
    let capturedAt = ContinuousClock.now
    var priceProblems: [PriceKey: MarketProblem] = [:]
    var rateProblem: MarketProblem?

    /// Age the existing inputs even when the local store is unavailable.
    func evaluated(at date: Date) -> Self {
        var copy = self
        copy.asOf = date
        return copy
    }

    func isNewer(than previous: Self?) -> Bool {
        guard let previous else { return true }
        return capturedAt > previous.capturedAt
    }

    func value(for printingID: UUID, finish: CardFinish) -> IndicativeValue {
        let key = PriceKey(printingID: printingID, finish: finish)
        let price = prices[key]
        let usd = price?.usdMinorUnits
        var aud: Int64?
        var conversionProblem: MarketProblem?
        if let usd, let rate {
            aud = AUDConversion.minorUnits(usd: usd, rate: rate.audPerUSD)
            if aud == nil { conversionProblem = .malformed }
        }
        let freshPrice = MarketState.isFresh(price?.retrievedAt, at: asOf)
        return IndicativeValue(
            price: price, rate: rate,
            priceState: usd == nil ? .missing : (freshPrice ? .current : .stale),
            rateState: MarketState.rateState(rate, at: asOf),
            priceProblem: priceProblems[key], rateProblem: rateProblem ?? conversionProblem,
            audMinorUnits: aud
        )
    }
}

protocol ExchangeRateCache: CollectionCache {
    func cachedRate() async throws -> ExchangeRate?
    func cacheRate(_ rate: ExchangeRate, generation: UUID) async throws
}

protocol MarketStore: CatalogCache, ExchangeRateCache {
    func ownedPriceKeys() async throws -> Set<PriceKey>
    func marketSnapshot(for ids: Set<UUID>?, at date: Date) async throws -> MarketSnapshot
}

protocol ValuationService: Sendable {
    func cached(for ids: Set<UUID>?) async throws -> MarketSnapshot
    func refresh(_ trigger: PriceRefresh, for ids: Set<UUID>?) async throws -> MarketSnapshot
}

extension ValuationService {
    func cached() async throws -> MarketSnapshot { try await cached(for: nil) }

    func refresh(_ trigger: PriceRefresh) async throws -> MarketSnapshot {
        try await refresh(trigger, for: nil)
    }
}
