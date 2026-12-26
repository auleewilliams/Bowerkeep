import Foundation
import Observation

@MainActor @Observable
final class ValueModel: ScanInventoryObserver {
    static let buylistURL = URL(string: "https://www.mtgmate.com.au/buylist/")

    let settings: SettingsModel
    private let repository: any CollectionRepository
    private let valuation: any ValuationService
    private let didRefresh: @MainActor () async -> Void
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
        didRefresh: @escaping @MainActor () async -> Void = {}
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
        let market = MarketSnapshot(
            prices: quotes.prices, rate: quotes.rate, asOf: date,
            priceProblems: quotes.priceProblems, rateProblem: quotes.rateProblem
        )
        self.quotes = market
        list = ValueList(groups: inventory, market: market, threshold: settings.threshold)
    }

    func reload() async {
        if let quotes, list?.threshold != settings.threshold { updateAge(at: quotes.asOf) }
        let request = UUID()
        readID = request
        do {
            let groups = try await repository.groups(matching: InventoryQuery())
            let market = try await valuation.cached(for: Set(groups.map(\.printing.id)))
            guard request == readID else { return }
            inventory = groups
            quotes = market
            list = ValueList(groups: groups, market: market, threshold: settings.threshold)
            needsReload = false
        } catch {
            if request == readID { needsReload = true }
        }
    }

    func refresh() async {
        guard !refreshing else { return }
        refreshing = true
        defer { refreshing = false }
        do {
            let market = try await valuation.refresh(.manual)
            refreshFailed = !market.priceProblems.isEmpty || market.rateProblem != nil
        } catch {
            refreshFailed = true
        }
        // One batch may have committed before another failed. Read the actual
        // cache and the latest inventory, including changes made on another tab.
        await reload()
        await didRefresh()
        checked = true
    }

    func refreshAfterWrite(to printingID: UUID) async { await reload() }
    func reloadValues() async { await reload() }
}
