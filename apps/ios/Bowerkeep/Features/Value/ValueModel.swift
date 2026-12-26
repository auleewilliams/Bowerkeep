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

    func reload() async {
        let request = UUID()
        readID = request
        do {
            let groups = try await repository.groups(matching: InventoryQuery())
            let market = try await valuation.cached(for: Set(groups.map(\.printing.id)))
            guard request == readID else { return }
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
