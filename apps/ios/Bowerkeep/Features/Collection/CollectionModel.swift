import Foundation
import Observation

/// Grouped rows drive browsing. A detail action always carries one physical copy and its revision.
@MainActor @Observable
final class CollectionModel {
    private struct LastMove: Equatable {
        let original: OwnedCardCopy
        let revision: Int64
    }

    private let repository: any CollectionRepository
    private let valuation: (any ValuationService)?
    private var market: MarketSnapshot?
    private var groups: [InventoryGroup] = []
    private var sharedPrintingLabels: Set<String> = []
    private var counts: [InventoryLocation: Int] = [:]
    private var deckNames: [UUID: String] = [:]
    private var lastMove: LastMove?
    @ObservationIgnored private var writeOrder = 0
    @ObservationIgnored private var lastSuccessfulOrder = 0
    @ObservationIgnored weak var visibleDetail: CopyDetailModel?
    @ObservationIgnored private var refreshID = UUID()
    @ObservationIgnored private var priceRequest = UUID()
    @ObservationIgnored private(set) var latestPriceUpdate: Task<Void, Never>?
    private(set) var decks: [Deck] = []
    private(set) var copyCount = 0
    private(set) var printingCount = 0
    private(set) var setCodes: [String] = []
    private(set) var needsRefresh = false
    private(set) var hasSnapshot = false
    var filters = CollectionFilters()
    var threshold: Int64 = 2_000

    init(repository: any CollectionRepository, valuation: (any ValuationService)? = nil) {
        self.repository = repository
        self.valuation = valuation
    }

    func value(for group: InventoryGroup) -> IndicativeValue? {
        market?.value(for: group.printing.id, finish: group.finish)
    }

    func value(for copy: OwnedCardCopy) -> IndicativeValue? {
        market?.value(for: copy.printingID, finish: copy.finish)
    }

    var destinations: [InventoryLocation] {
        [.collection] + decks.map { .deck($0.id) }
    }

    func variant(for card: CardPrinting) -> String? {
        guard sharedPrintingLabels.contains(card.printingLabel) else { return nil }
        return card.confirmedEdition
    }

    func count(at location: InventoryLocation) -> Int { counts[location, default: 0] }

    func name(of location: InventoryLocation) -> String {
        guard let id = location.deckID else { return "Collection" }
        return deckNames[id] ?? "Unavailable deck"
    }

    /// Keep unique user names intact even when a name resembles a generated suffix.
    private static func labels(for decks: [Deck]) -> [UUID: String] {
        let names = Dictionary(grouping: decks, by: { $0.name.lowercased() })
        let menuLabels: Set<String> = ["collection", "all locations"]
        var reserved = menuLabels.union(names.keys)
        var next: [String: Int] = [:]
        var result: [UUID: String] = [:]
        for deck in decks {
            let key = deck.name.lowercased()
            if !menuLabels.contains(key), names[key]?.count == 1 {
                result[deck.id] = deck.name
                continue
            }
            var label: String
            repeat {
                next[key, default: 0] += 1
                label = "\(deck.name) (deck \(next[key, default: 1]))"
            } while !reserved.insert(label.lowercased()).inserted
            result[deck.id] = label
        }
        return result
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

    func canUndoMove(for copy: OwnedCardCopy) -> Bool {
        lastMove?.original.id == copy.id && lastMove?.revision == copy.sync.revision
    }

    func reload() async throws {
        _ = try await refresh(including: nil)
    }

    func copies(of printingID: UUID) async throws -> [OwnedCardCopy] {
        try await detail(of: printingID).copies
    }

    func detail(of printingID: UUID) async throws -> (printing: CardPrinting?, copies: [OwnedCardCopy]) {
        try await refresh(including: printingID)
    }

    private func refresh(
        including printingID: UUID?
    ) async throws -> (printing: CardPrinting?, copies: [OwnedCardCopy]) {
        let publisher = UUID()
        refreshID = publisher
        do {
            while true {
                let token = refreshID
                let snapshot = try await repository.inventorySnapshot(includingCopiesOf: printingID)
                if refreshID == publisher {
                    publish(snapshot.groups, decks: snapshot.decks)
                    await reloadValues()
                }
                // A previous screen can finish a write while this detail is loading.
                // Re-read the current revision without competing to publish the list.
                guard token == refreshID else {
                    guard printingID != nil else { throw CancellationError() }
                    try Task.checkCancellation()
                    continue
                }
                let printing = printingID.flatMap { id in snapshot.groups.first { $0.printing.id == id }?.printing }
                return (printing, snapshot.copies)
            }
        } catch {
            if refreshID == publisher { needsRefresh = true }
            throw error
        }
    }

    private func publish(_ latest: [InventoryGroup], decks: [Deck]) {
        groups = latest
        self.decks = decks
        deckNames = Self.labels(for: decks)
        counts = latest.reduce(into: [:]) { $0[$1.location, default: 0] += $1.quantity }
        copyCount = latest.reduce(0) { $0 + $1.quantity }
        // Different groups of the same printing must not cause an edition collision.
        // Compute once across all owned copies so filtering never changes the labels.
        var printings = Set<UUID>()
        var labels = Set<String>()
        var repeated = Set<String>()
        for group in latest where printings.insert(group.printing.id).inserted {
            let label = group.printing.printingLabel
            if !labels.insert(label).inserted { repeated.insert(label) }
        }
        printingCount = printings.count
        sharedPrintingLabels = repeated
        setCodes = Set(latest.map { $0.printing.setCode.uppercased() }).sorted()
        hasSnapshot = true
        needsRefresh = false
    }

    /// Read the current set after a price or rate update. Many rapid additions
    /// can share one rate, and a stale response cannot overwrite a newer read.
    func reloadValues() async {
        guard let valuation else { return }
        let token = UUID()
        priceRequest = token
        let snapshot = try? await valuation.cached(for: Set(groups.map(\.printing.id)))
        guard priceRequest == token else { return }
        market = snapshot
    }

    func add(
        _ printing: CardPrinting, finish: CardFinish, condition: CardCondition,
        to location: InventoryLocation, quantity: Int
    ) async throws -> [OwnedCardCopy] {
        let order = beginWrite()
        let added = try await write {
            try await repository.add(
                printing, finish: finish, condition: condition, to: location, quantity: quantity
            )
        }
        await finishWrite(order, printingID: printing.id)
        if let valuation {
            latestPriceUpdate = Task { [weak self] in
                _ = try? await valuation.refresh(.automatic, for: [printing.id])
                await self?.reloadValues()
            }
        }
        return added
    }

    func edit(_ copy: OwnedCardCopy, finish: CardFinish, condition: CardCondition) async throws -> OwnedCardCopy {
        let order = beginWrite()
        let changed = try await update(copy, .edit(finish: finish, condition: condition))
        await finishWrite(order, printingID: copy.printingID)
        return changed
    }

    func move(_ copy: OwnedCardCopy, to destination: InventoryLocation) async throws -> OwnedCardCopy {
        let order = beginWrite()
        let changed = try await update(copy, .move(destination))
        guard changed.sync.revision != copy.sync.revision else { return changed }
        let move = LastMove(original: copy, revision: changed.sync.revision)
        await finishWrite(order, printingID: copy.printingID, move: move)
        return changed
    }

    func dismissUndo(for copy: OwnedCardCopy?) {
        guard let copy, canUndoMove(for: copy) else { return }
        lastMove = nil
    }

    @discardableResult
    func undoMove() async throws -> OwnedCardCopy? {
        guard let move = lastMove else { return nil }
        let copy = move.original
        let restored: OwnedCardCopy
        do {
            restored = try await update(
                copy, .undoMove(to: copy.location, commander: copy.isCommander), revision: move.revision
            )
        } catch let error as InventoryError {
            switch error {
            case .staleCopy, .missingCopy, .invalidLocation:
                if lastMove == move { lastMove = nil }
            default:
                break
            }
            throw error
        }
        // A failed transaction is retryable. A newer move may have replaced this
        // one while the repository was working, so only consume the matching undo.
        if lastMove == move { lastMove = nil }
        await refreshAfterWrite(to: copy.printingID)
        return restored
    }

    func delete(_ copy: OwnedCardCopy) async throws {
        let order = beginWrite()
        _ = try await update(copy, .delete)
        await finishWrite(order, printingID: copy.printingID)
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

    private func beginWrite() -> Int {
        writeOrder += 1
        return writeOrder
    }

    private func finishWrite(_ order: Int, printingID: UUID, move: LastMove? = nil) async {
        // A slow write on a previous screen cannot replace a later successful move.
        // Failures leave the last successful action available for Undo.
        if order > lastSuccessfulOrder {
            lastSuccessfulOrder = order
            lastMove = move
        }
        await refreshAfterWrite(to: printingID)
    }

    private func refreshAfterWrite(to printingID: UUID) async {
        // A detail snapshot also refreshes the list. In-flight actions and loads
        // already read the latest revision before enabling their controls again.
        if let detail = visibleDetail, detail.printing.id == printingID, !detail.busy {
            await detail.refreshAfterExternalChange()
        } else {
            // A failed read must never invite the user to repeat a committed write.
            try? await reload()
        }
    }
}
