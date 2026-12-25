import Foundation
import Observation

/// Grouped rows drive browsing. A detail action always carries one physical copy and its revision.
@MainActor @Observable
final class CollectionModel {
    private struct LastMove {
        let original: OwnedCardCopy
        let revision: Int64
    }

    private let repository: any CollectionRepository
    private let valuation: (any ValuationService)?
    private var market: MarketSnapshot?
    private var groups: [InventoryGroup] = []
    private var lastMove: LastMove?
    @ObservationIgnored private var refreshID = UUID()
    private(set) var decks: [Deck] = []
    private(set) var copyCount = 0
    private(set) var printingCount = 0
    private(set) var setCodes: [String] = []
    private(set) var needsRefresh = false
    var filters = CollectionFilters()
    var threshold: Int64 = 2_000

    init(repository: any CollectionRepository, valuation: (any ValuationService)? = nil) {
        self.repository = repository
        self.valuation = valuation
    }

    func value(for group: InventoryGroup) -> IndicativeValue? {
        market?.value(for: group.printing.id, finish: group.finish)
    }

    var rows: [InventoryGroup] {
        guard filters != CollectionFilters() else { return groups }
        return groups.filter { group in
            let cents = filters.quick == .highValue ? value(for: group)?.audMinorUnits : nil
            return filters.matches(group, audMinorUnits: cents, threshold: threshold)
        }
    }

    var visibleCount: Int { rows.reduce(0) { $0 + $1.quantity } }
    var canUndoMove: Bool { lastMove != nil }

    func reload() async throws {
        let token = UUID()
        refreshID = token
        do {
            let (latest, locations) = try await repository.inventorySnapshot()
            let ids = Set(latest.map(\.printing.id))
            // Missing market data must never prevent access to the inventory.
            let snapshot = try? await valuation?.cached(for: ids)
            guard refreshID == token else { return }
            groups = latest
            decks = locations
            market = snapshot
            copyCount = latest.reduce(0) { $0 + $1.quantity }
            printingCount = ids.count
            setCodes = Set(latest.map { $0.printing.setCode.uppercased() }).sorted()
            needsRefresh = false
        } catch {
            guard refreshID == token else { return }
            needsRefresh = true
            throw error
        }
    }

    func copies(of printingID: UUID) async throws -> [OwnedCardCopy] {
        try await repository.copies(of: printingID, includeDeleted: false)
    }

    func add(
        _ printing: CardPrinting, finish: CardFinish, condition: CardCondition,
        to location: InventoryLocation, quantity: Int
    ) async throws -> [OwnedCardCopy] {
        let added = try await write {
            try await repository.add(
                printing, finish: finish, condition: condition, to: location, quantity: quantity
            )
        }
        await refreshAfterWrite()
        return added
    }

    func edit(_ copy: OwnedCardCopy, finish: CardFinish, condition: CardCondition) async throws -> OwnedCardCopy {
        let changed = try await update(copy, .edit(finish: finish, condition: condition))
        await refreshAfterWrite()
        return changed
    }

    func move(_ copy: OwnedCardCopy, to destination: InventoryLocation) async throws -> OwnedCardCopy {
        let changed = try await update(copy, .move(destination))
        guard changed.sync.revision != copy.sync.revision else { return changed }
        lastMove = LastMove(original: copy, revision: changed.sync.revision)
        await refreshAfterWrite(keepingMove: true)
        return changed
    }

    func dismissUndo() {
        lastMove = nil
    }

    func undoMove() async throws {
        guard let lastMove else { return }
        dismissUndo()
        let copy = lastMove.original
        _ = try await update(
            copy, .undoMove(to: copy.location, commander: copy.isCommander), revision: lastMove.revision
        )
        await refreshAfterWrite()
    }

    func delete(_ copy: OwnedCardCopy) async throws {
        _ = try await update(copy, .delete)
        await refreshAfterWrite()
    }

    private func update(
        _ copy: OwnedCardCopy, _ change: CopyChange, revision: Int64? = nil
    ) async throws -> OwnedCardCopy {
        try await write {
            try await repository.update(copy.id, change, matchingRevision: revision ?? copy.sync.revision)
        }
    }

    private func write<Result: Sendable>(_ operation: @MainActor () async throws -> Result) async throws -> Result {
        do {
            return try await operation()
        } catch let failure as InventoryError {
            switch failure {
            case .staleCopy, .missingCopy, .invalidLocation:
                // The copy or its destination changed elsewhere. Preserve the
                // original failure and present the current inventory without retrying.
                try? await reload()
            default:
                break
            }
            throw failure
        }
    }

    private func refreshAfterWrite(keepingMove: Bool = false) async {
        if !keepingMove { dismissUndo() }
        // The transaction already succeeded. A display refresh failure must prompt a reload,
        // never an invitation to repeat the write and add duplicate copies.
        try? await reload()
    }
}
