import Foundation
import Observation

@MainActor @Observable
final class ValueModel: ScanInventoryObserver {
    static let buylistURL = URL(string: "https://www.mtgmate.com.au/buylist/")

    let settings: SettingsModel
    private let repository: any CollectionRepository
    private let valuation: any ValuationService
    private let didRefresh: @MainActor (MarketSnapshot?) async -> Void
    @ObservationIgnored private var readID = UUID()
    @ObservationIgnored private var inventory: [InventoryGroup]?
    @ObservationIgnored private var quotes: MarketSnapshot?
    private(set) var list: ValueList?
    private(set) var needsReload = false
    private(set) var refreshing = false
    private(set) var refreshFailed = false
    private(set) var checked = false

    init(
        repository: any CollectionRepository, valuation: any ValuationService, settings: SettingsModel,
        didRefresh: @escaping @MainActor (MarketSnapshot?) async -> Void = { _ in }
    ) {
        self.repository = repository
        self.valuation = valuation
        self.settings = settings
        self.didRefresh = didRefresh
    }

    /// Reclassify all known copies, including those without prices, locally.
    func updateAge(at date: Date) {
        quotes = quotes?.evaluated(at: date)
        publish()
    }

    func reload(after refresh: MarketSnapshot? = nil) async {
        // Apply a successful manual check to the last known quantities first.
        // The subsequent inventory read can fail or be superseded by a write.
        if refresh != nil || list?.threshold != settings.threshold {
            publish(using: refresh)
        }
        let request = UUID()
        readID = request
        do {
            let groups = try await repository.groups(matching: InventoryQuery())
            let cached = try? await valuation.cached(for: Set(groups.map(\.printing.id)))
            guard request == readID else { return }
            needsReload = cached == nil
            inventory = groups
            publish(using: cached)
        } catch {
            if request == readID { needsReload = true }
        }
    }

    private func publish(using market: MarketSnapshot? = nil) {
        if let market, market.isNewer(than: quotes) { quotes = market }
        guard let inventory else { return }
        // An unavailable price must not hide a copy or resurrect a deletion.
        // Never retain this placeholder as a read newer than a real quote.
        let available = quotes ?? MarketSnapshot(prices: [:], rate: nil, asOf: .now)
        list = ValueList(groups: inventory, market: available, threshold: settings.threshold)
    }

    func refresh() async {
        guard !refreshing else { return }
        refreshing = true
        defer { refreshing = false }
        let result: MarketSnapshot?
        do {
            let market = try await valuation.refresh(.manual)
            result = market
            refreshFailed = !market.priceProblems.isEmpty || market.rateProblem != nil
        } catch {
            result = nil
            refreshFailed = true
        }
        // One batch may have committed before another failed. Read the actual
        // cache and the latest inventory, including changes made on another tab.
        await reload(after: result)
        await didRefresh(result)
        checked = true
    }

    func refreshAfterWrite(to printingID: UUID) async { await reload() }
    func reloadValues() async { await reload() }
}
