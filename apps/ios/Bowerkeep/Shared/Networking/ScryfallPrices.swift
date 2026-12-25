import Foundation

/// An explicit null is a legitimate no-price observation. A malformed or
/// omitted field must never erase the last usable price for that finish.
struct ScryfallPrices: Decodable, Sendable {
    private enum Key: String, CodingKey {
        case usd, usdFoil, usdEtched
    }

    private enum Field: Sendable {
        case quote(Int64?)
        case invalid
    }

    private let fields: [CardFinish: Field]

    init(from decoder: any Decoder) throws {
        guard let values = try? decoder.container(keyedBy: Key.self) else {
            fields = [:]
            return
        }
        func field(_ key: Key) -> Field {
            guard values.contains(key) else { return .invalid }
            if (try? values.decodeNil(forKey: key)) == true { return .quote(nil) }
            guard let raw = try? values.decode(String.self, forKey: key),
                  let parts = raw.wholeMatch(of: #/([0-9]+)(?:\.([0-9]{1,2}))?/#) else { return .invalid }
            let fraction = String(parts.2 ?? "") + "00"
            // Parsing the combined digits also checks for Int64 overflow.
            guard let cents = Int64(String(parts.1) + String(fraction.prefix(2))) else { return .invalid }
            return .quote(cents)
        }
        fields = [.nonfoil: field(.usd), .foil: field(.usdFoil), .etched: field(.usdEtched)]
    }

    func records(for card: ScryfallCard, at date: Date) -> [PriceRecord] {
        CardFinish.allCases.compactMap { finish in
            guard card.finishes.contains(finish.rawValue),
                  case let .quote(cents)? = fields[finish] else { return nil }
            return PriceRecord(
                printingID: card.id, finish: finish, usdMinorUnits: cents, retrievedAt: date, source: "Scryfall"
            )
        }
    }
}

extension ScryfallCard {
    func priceRecords(at date: Date) -> [PriceRecord] {
        prices?.records(for: self, at: date) ?? []
    }
}
