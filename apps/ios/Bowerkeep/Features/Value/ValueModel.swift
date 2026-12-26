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
    @ObservationIgnored private var inventory: [InventoryGroup] = []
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

    /// Reclassify the last complete snapshot, including the non-qualifying
    /// rows. A threshold change or an expiry never requires a network request.
    func updateAge(at date: Date) {
        guard let quotes else { return }
        let market = quotes.evaluated(at: date)
        self.quotes = market
        list = ValueList(groups: inventory, market: market, threshold: settings.threshold)
    }

    func reload(after refresh: MarketSnapshot? = nil) async {
        // Apply a successful manual check to the last known quantities first.
        // The subsequent inventory read can fail or be superseded by a write.
        if let refresh, list != nil, refresh.isNewer(than: quotes) {
            publish(inventory, using: refresh)
        } else if let quotes, list?.threshold != settings.threshold {
            updateAge(at: quotes.asOf)
        }
        let request = UUID()
        readID = request
        do {
            let groups = try await repository.groups(matching: InventoryQuery())
            let cached = try? await valuation.cached(for: Set(groups.map(\.printing.id)))
            guard request == readID else { return }
            needsReload = cached == nil
            if let market = cached ?? refresh {
                publish(groups, using: market)
            }
        } catch {
            if request == readID { needsReload = true }
        }
    }

    private func publish(_ groups: [InventoryGroup], using market: MarketSnapshot) {
        if market.isNewer(than: quotes) { quotes = market }
        guard let quotes else { return }
        inventory = groups
        list = ValueList(groups: groups, market: quotes, threshold: settings.threshold)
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
