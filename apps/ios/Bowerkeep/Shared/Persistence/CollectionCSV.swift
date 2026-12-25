import Foundation

extension AppDatabase: CollectionCSVExporting {
    /// The sole writer is isolated to this actor. Keep the reads synchronous so a
    /// move, price refresh or restore can't interleave with the snapshot.
    func collectionCSV(at date: Date) throws -> Data {
        let inventory = try groups(matching: .init())
        let locations = try decks(includeDeleted: false)
        let market = try marketSnapshot(for: Set(inventory.map(\.printing.id)), at: date)
        return try CollectionCSV.encode(inventory, decks: locations, market: market)
    }
}

private enum CollectionCSV {
    static let delimiters: Set<Unicode.Scalar> = [",", "\"", "\r", "\n"]
    static let columns = [
        "quantity", "card", "set", "set_name", "collector_number", "finish", "condition",
        "location", "location_type", "deck_number", "commander", "scryfall_id", "usd", "indicative_aud",
        "price_timestamp", "price_status", "aud_status", "price_source",
        "aud_per_usd", "rate_status", "rate_source", "rate_effective", "rate_timestamp"
    ]

    static func encode(
        _ inventory: [InventoryGroup], decks: [Deck], market: MarketSnapshot
    ) throws -> Data {
        // Deck names can repeat. Number only the decks represented in this file,
        // preserving the repository's stable order without disclosing private IDs.
        let occupied = Set(inventory.compactMap { $0.location.deckID })
        let included = decks.filter { occupied.contains($0.id) }
        let locations = Dictionary(uniqueKeysWithValues: included.enumerated().map { offset, deck in
            (deck.id, (name: deck.name, number: String(offset + 1)))
        })
        let utc = ISO8601DateFormatter()
        utc.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        let rate = market.rate.map { rate in
            var factor = rate.audPerUSD
            return NSDecimalString(&factor, Locale(identifier: "en_US_POSIX"))
        } ?? ""
        let rateDay = market.rate.map { utc.string(from: $0.effectiveAt) } ?? ""
        let rateTime = market.rate.map { utc.string(from: $0.retrievedAt) } ?? ""
        var output = Data(record(columns).utf8)
        for group in inventory {
            let location: String
            let type: String
            let deckNumber: String
            switch group.location {
            case .collection:
                location = "Collection"
                type = "collection"
                deckNumber = ""
            case let .deck(id):
                guard let deck = locations[id] else { throw InventoryError.invalidLocation }
                location = deck.name
                type = "deck"
                deckNumber = deck.number
            }
            let card = group.printing
            let value = market.value(for: card.id, finish: group.finish)
            let audState: MarketState = value.audMinorUnits == nil ? .missing : (value.isStale ? .stale : .current)
            let fields: [String] = [
                String(group.quantity), card.name, card.setCode, card.setName, card.collectorNumber,
                group.finish.rawValue, group.condition.rawValue, location, type, deckNumber, String(group.isCommander),
                card.id.uuidString.lowercased(), amount(value.price?.usdMinorUnits), amount(value.audMinorUnits),
                value.price.map { utc.string(from: $0.retrievedAt) } ?? "",
                status(value.priceState), status(audState), value.price?.source ?? "",
                rate, status(value.rateState), value.rate?.source ?? "", rateDay, rateTime
            ]
            output.append(contentsOf: record(fields).utf8)
        }
        return output
    }

    private static func status(_ state: MarketState) -> String {
        switch state {
        case .current: "current"
        case .stale: "stale"
        case .missing: "missing"
        }
    }

    private static func amount(_ cents: Int64?) -> String {
        guard let cents, cents >= 0 else { return "" }
        let remainder = cents % 100
        return "\(cents / 100).\(remainder < 10 ? "0" : "")\(remainder)"
    }

    private static func record(_ fields: [String]) -> String {
        fields.map { field in
            // Look at scalars so a CRLF pair or a combining mark can't mask a delimiter.
            guard field.unicodeScalars.contains(where: delimiters.contains) else {
                return field
            }
            return "\"" + field.replacingOccurrences(of: "\"", with: "\"\"", options: .literal) + "\""
        }.joined(separator: ",") + "\r\n"
    }
}
