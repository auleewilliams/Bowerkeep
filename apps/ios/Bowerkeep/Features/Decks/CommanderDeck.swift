import Foundation

struct CommanderDeck: Identifiable {
    struct Duplicate: Identifiable {
        let name: String
        let quantity: Int
        var id: String { name }
    }

    struct Total {
        let cents: Int64?
        let unpriced: Int
        let stale: Bool
        let overflow: Bool
        let sources: [String]
        let oldestQuote: Date?
        let rate: ExchangeRate?

        init(cards: [DeckCard], market: MarketSnapshot?) {
            var sum: Int64 = 0
            var missing = 0
            var isStale = false
            var outOfRange = false
            var priceSources: Set<String> = []
            var oldest: Date?
            for card in cards {
                let value = market?.value(for: card.printing.id, finish: card.copy.finish)
                guard let value, let price = value.audMinorUnits else {
                    missing += 1
                    continue
                }
                if let quote = value.price {
                    priceSources.insert(quote.source)
                    oldest = min(oldest ?? quote.retrievedAt, quote.retrievedAt)
                }
                let next = sum.addingReportingOverflow(price)
                outOfRange = outOfRange || next.overflow
                sum = next.partialValue
                isStale = isStale || value.isStale
            }
            cents = missing == cards.count || outOfRange ? nil : sum
            unpriced = missing
            stale = isStale
            overflow = outOfRange
            sources = priceSources.sorted()
            oldestQuote = oldest
            rate = oldest == nil ? nil : market?.rate
        }

        var amount: String { cents.map { CollectionText.thresholdLabel($0) } ?? "—" }

        var note: String? {
            if overflow { return "Total exceeds the display range." }
            var parts: [String] = []
            if unpriced > 0 { parts.append("\(unpriced) unpriced") }
            if stale { parts.append("Includes stale values") }
            return parts.isEmpty ? nil : parts.joined(separator: " · ")
        }
    }

    let deck: Deck
    let label: String
    let cards: [DeckCard]
    let commanderCount: Int
    let duplicates: [Duplicate]
    var total: Total

    var id: UUID { deck.id }
    var countLabel: String { cards.count == 1 ? "1 physical card" : "\(cards.count) physical cards" }
    var commanderLabel: String { commanderCount == 1 ? "1 commander" : "\(commanderCount) commanders" }

    var countWarning: String? {
        let delta = cards.count - 100
        guard delta != 0 else { return nil }
        let count = cards.count == 1 ? "1 card" : "\(cards.count) cards"
        return delta < 0 ? "\(count) · \(-delta) short of 100" : "\(count) · \(delta) over 100"
    }

    var warning: String? {
        var messages: [String] = []
        if let countWarning { messages.append(countWarning + ".") }
        if !duplicates.isEmpty {
            let repeated = duplicates.map { "\($0.name) ×\($0.quantity)" }.joined(separator: ", ")
            messages.append("Duplicate non-basic: \(repeated).")
        }
        return messages.isEmpty ? nil : messages.joined(separator: " ")
    }

    init(deck: Deck, label: String, cards: [DeckCard]) {
        self.deck = deck
        self.label = label
        self.cards = cards
        commanderCount = cards.filter(\.copy.isCommander).count
        total = Total(cards: cards, market: nil)
        // Only a printed Basic supertype exempts a card. A land subtype, rules
        // text or a different edition of the same name is not an exemption.
        let grouped = Dictionary(grouping: cards.filter { !$0.printing.isBasic }) {
            CardTextParser.normalizedTitle($0.printing.name).lowercased()
        }
        duplicates = grouped.keys.sorted().compactMap { key in
            guard let copies = grouped[key], copies.count > 1, let first = copies.first else { return nil }
            return Duplicate(name: first.printing.name, quantity: copies.count)
        }
    }
}

private extension CardPrinting {
    var isBasic: Bool {
        let types = typeLine.prefix { $0 != "—" && $0 != "/" }
        return types.split(whereSeparator: \.isWhitespace).contains("Basic")
    }
}
