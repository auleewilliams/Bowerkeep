import Foundation

struct CollectionFilters: Equatable {
    enum Quick: CaseIterable {
        case all, foil, highValue, inDecks
    }

    var quick: Quick = .all
    var search = ""
    var setCode: String?
    var finish: CardFinish?
    var condition: CardCondition?
    var location: InventoryLocation?

    func matches(
        _ group: InventoryGroup, audMinorUnits: Int64?, threshold: Int64, matchingPrintings: Set<UUID>? = nil
    ) -> Bool {
        let card = group.printing
        if !search.isEmpty {
            let matches = matchingPrintings ?? PrintingSearchIndex([card]).matching(search)
            guard matches.contains(card.id) else { return false }
        }
        if let setCode, card.setCode.caseInsensitiveCompare(setCode) != .orderedSame { return false }
        if let finish, finish != group.finish { return false }
        if let condition, condition != group.condition { return false }
        if let location, location != group.location { return false }
        switch quick {
        case .foil: guard group.finish == .foil else { return false }
        case .inDecks: guard group.location.deckID != nil else { return false }
        case .highValue: guard let audMinorUnits, audMinorUnits >= threshold else { return false }
        case .all: break
        }
        return true
    }
}

/// Keep searchable text separate from identity and recognition. Each snapshot
/// replaces the index, including changed face names on an existing printing.
struct PrintingSearchIndex: Sendable {
    private var fields: [UUID: [String]] = [:]

    init(_ printings: [CardPrinting] = [], includeLabel: Bool = false) {
        var normalized: [String: String] = [:]
        for card in printings where fields[card.id] == nil {
            var values = [card.name, card.setCode, card.setName, card.collectorNumber] + card.faceNames
            if includeLabel { values.append(card.printingLabel) }
            fields[card.id] = values.map { value in
                if let cached = normalized[value] { return cached }
                let text = Self.normalize(value)
                normalized[value] = text
                return text
            }
        }
    }

    @concurrent
    static func build(_ printings: [CardPrinting], includeLabel: Bool = false) async -> Self {
        Self(printings, includeLabel: includeLabel)
    }

    func matching(_ search: String) -> Set<UUID> {
        let term = Self.normalize(search)
        guard !term.isEmpty else { return Set(fields.keys) }
        var ids = Set<UUID>()
        for (id, values) in fields where values.contains(where: { $0.contains(term) }) {
            ids.insert(id)
        }
        return ids
    }

    private static func normalize(_ text: String) -> String {
        CardTextParser.normalizedTitle(text)
            .folding(options: [.caseInsensitive, .diacriticInsensitive], locale: nil)
    }
}
