import Foundation

/// Apply the alert to one physical copy before aggregating its value.
struct ValueList: Sendable {
    struct Line: Identifiable, Sendable {
        struct ID: Hashable, Sendable {
            let printingID: UUID
            let finish: CardFinish
            let condition: CardCondition
        }

        let printing: CardPrinting
        let finish: CardFinish
        let condition: CardCondition
        let quantity: Int
        let variant: String?
        let value: IndicativeValue

        var id: ID { ID(printingID: printing.id, finish: finish, condition: condition) }

        var total: Int64? {
            guard let unit = value.audMinorUnits else { return nil }
            let (result, overflow) = unit.multipliedReportingOverflow(by: Int64(quantity))
            return overflow ? nil : result
        }
    }

    private(set) var nearMint: [Line] = []
    private(set) var otherConditions: [Line] = []
    private(set) var unconfirmed: [Line] = []
    private(set) var latestPrice: Date?
    let rate: ExchangeRate?

    init(groups: [InventoryGroup], market: MarketSnapshot, threshold: Int64) {
        rate = market.rate
        // Location and commander designation do not affect a physical copy's price.
        var quantities: [Line.ID: Int] = [:]
        var printings: [UUID: CardPrinting] = [:]
        var labels: [String: Int] = [:]
        for group in groups {
            let card = group.printing
            let key = Line.ID(printingID: card.id, finish: group.finish, condition: group.condition)
            quantities[key, default: 0] += group.quantity
            if printings.updateValue(card, forKey: card.id) == nil {
                labels[card.printingLabel, default: 0] += 1
            }
        }
        for (key, count) in quantities {
            guard let card = printings[key.printingID] else { continue }
            let value = market.value(for: card.id, finish: key.finish)
            if let date = value.price?.retrievedAt {
                latestPrice = max(latestPrice ?? date, date)
            }
            let variant = labels[card.printingLabel, default: 0] > 1 ? card.confirmedEdition : nil
            let line = Line(printing: card, finish: key.finish, condition: key.condition,
                            quantity: count, variant: variant, value: value)
            if let unit = value.audMinorUnits, unit >= threshold {
                if key.condition == .nearMint { nearMint.append(line) }
                else { otherConditions.append(line) }
            } else if value.audMinorUnits == nil || value.isStale {
                unconfirmed.append(line)
            }
        }
        nearMint.sort(by: Self.before)
        otherConditions.sort(by: Self.before)
        unconfirmed.sort(by: Self.before)
    }

    private static func before(_ lhs: Line, _ rhs: Line) -> Bool {
        let left = lhs.value.audMinorUnits ?? -1
        let right = rhs.value.audMinorUnits ?? -1
        if left != right { return left > right }
        let a = lhs.printing, b = rhs.printing
        if a.name != b.name { return a.name < b.name }
        if a.printingLabel != b.printingLabel { return a.printingLabel < b.printingLabel }
        if lhs.finish != rhs.finish { return lhs.finish.rawValue < rhs.finish.rawValue }
        if lhs.condition != rhs.condition { return lhs.condition.rawValue < rhs.condition.rawValue }
        return a.id.uuidString < b.id.uuidString
    }
}
