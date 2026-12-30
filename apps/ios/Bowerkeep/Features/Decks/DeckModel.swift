import Foundation
import Observation

@MainActor @Observable
final class DeckModel: ScanInventoryObserver {
    private let edits: LibraryEdits
    private let repository: any DeckRepository
    private let valuation: (any ValuationService)?
    @ObservationIgnored private var readID = UUID()
    @ObservationIgnored private var priceID = UUID()
    private(set) var hasSnapshot = false
    private(set) var needsReload = false
    private(set) var busy = false
    private(set) var decks: [CommanderDeck] = []
    private(set) var available: [DeckCard] = []
    @ObservationIgnored private var searchIndex = PrintingSearchIndex()
    private var repeatedLabels: Set<String> = []
    private var multipleEditions: Set<String> = []

    func disambiguation(for card: DeckCard) -> String? {
        let label = card.printing.printingLabel
        guard repeatedLabels.contains(label) else { return nil }
        let copyID = "Copy \(card.id.uuidString.prefix(8))"
        return multipleEditions.contains(label) ? "\(card.printing.confirmedEdition) · \(copyID)" : copyID
    }

    private func indexLabels(_ cards: [DeckCard]) {
        var seen: [String: UUID] = [:]
        var repeated: Set<String> = []
        var editions: Set<String> = []
        for card in cards {
            let label = card.printing.printingLabel
            if let previous = seen.updateValue(card.printing.id, forKey: label) {
                repeated.insert(label)
                if previous != card.printing.id { editions.insert(label) }
            }
        }
        repeatedLabels = repeated
        multipleEditions = editions
    }

    init(
        repository: any DeckRepository, valuation: (any ValuationService)? = nil,
        edits: LibraryEdits = LibraryEdits()
    ) {
        self.edits = edits
        self.repository = repository
        self.valuation = valuation
    }

    func deck(_ id: UUID) -> CommanderDeck? { decks.first { $0.id == id } }

    func available(matching search: String) -> [DeckCard] {
        guard !search.isEmpty else { return available }
        let matches = searchIndex.matching(search)
        return available.filter { matches.contains($0.printing.id) }
    }

    func reload() async {
        let token = UUID()
        readID = token
        do {
            let snapshot = try await repository.deckSnapshot()
            guard readID == token else { return }
            let ordered = Dictionary(grouping: snapshot.cards, by: \.copy.location)
            let loose = ordered[.collection] ?? []
            let index = await PrintingSearchIndex.build(loose.map(\.printing), includeLabel: true)
            guard readID == token else { return }
            let names = Deck.labels(for: snapshot.decks)
            indexLabels(snapshot.cards)
            decks = snapshot.decks.map { deck in
                CommanderDeck(deck: deck, label: names[deck.id] ?? deck.name,
                              cards: ordered[.deck(deck.id)] ?? [])
            }
            searchIndex = index
            available = loose
            hasSnapshot = true
            needsReload = false
            await reloadValues()
        } catch {
            if token == readID { needsReload = true }
        }
    }

    func refreshAfterWrite(to printingID: UUID) async { await reload() }

    func reloadValues() async {
        guard let valuation else { return }
        let token = UUID()
        priceID = token
        let ids = Set(decks.flatMap { $0.cards.map(\.printing.id) })
        let market = try? await valuation.cached(for: ids)
        guard priceID == token else { return }
        decks = decks.map { deck in
            var priced = deck
            priced.total = CommanderDeck.Total(cards: deck.cards, market: market)
            return priced
        }
    }

    @discardableResult
    func create(_ name: String) async throws -> Deck {
        try await write { try await repository.createDeck(named: name) }
    }

    @discardableResult
    func rename(_ deck: Deck, to name: String) async throws -> Deck {
        try await write { try await repository.renameDeck(deck, to: name) }
    }

    func delete(_ deck: Deck, scan: ScanSessionModel? = nil) async throws {
        try await write {
            if let scan {
                try await scan.removingDeck(deck.id) { try await repository.deleteDeck(deck, finishing: $0) }
            } else {
                try await repository.deleteDeck(deck, finishing: nil)
            }
        }
    }

    func markCommander(_ card: DeckCard, enabled: Bool) async throws {
        try await change(card, .commander(enabled))
    }

    func move(_ card: DeckCard, to location: InventoryLocation) async throws {
        try await change(card, .move(location))
    }

    private func change(_ card: DeckCard, _ change: CopyChange) async throws {
        try await write {
            _ = try await repository.update(card.id, change, matchingRevision: card.copy.sync.revision)
        }
    }

    /// A failed read after a successful commit must offer a reload, never
    /// another submission of the same add or move.
    private func write<Result: Sendable>(_ operation: @MainActor () async throws -> Result) async throws -> Result {
        guard !busy else { throw DeckError.busy }
        busy = true
        defer { busy = false }
        do {
            let result = try await edits.write(operation)
            await reload()
            return result
        } catch {
            await reload()
            throw error
        }
    }
}
