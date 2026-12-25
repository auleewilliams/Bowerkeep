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

    func matches(_ group: InventoryGroup, audMinorUnits: Int64?, threshold: Int64) -> Bool {
        let card = group.printing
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
        let term = search.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !term.isEmpty else { return true }
        let fields = [card.name, card.setCode, card.setName, card.collectorNumber] + card.faceNames
        let options: String.CompareOptions = [.caseInsensitive, .diacriticInsensitive]
        // iOS smart punctuation and a catalogue title can use different apostrophes.
        guard term.contains("'") || term.contains("’") || term.contains("‘") else {
            return fields.contains { $0.range(of: term, options: options) != nil }
        }
        let normalized = CardTextParser.normalizedTitle(term)
        return fields.contains { CardTextParser.normalizedTitle($0).range(of: normalized, options: options) != nil }
    }
}
