import Foundation

extension CardFinish {
    var label: String {
        switch self {
        case .nonfoil: "Non-foil"
        case .foil: "Foil"
        case .etched: "Etched"
        }
    }
}

extension CardCondition {
    var label: String {
        switch self {
        case .nearMint: "Near Mint"
        case .played: "Played"
        case .damaged: "Damaged"
        }
    }

    var shortLabel: String {
        switch self {
        case .nearMint: "NM"
        case .played: "PL"
        case .damaged: "DMG"
        }
    }
}

extension Deck {
    /// Keep unique user names intact even when a name resembles a generated suffix.
    static func labels(for decks: [Deck]) -> [UUID: String] {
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
}

extension CardPrinting {
    var printingLabel: String { "\(setCode.uppercased()) · \(collectorNumber) · \(language.uppercased())" }
    var orderedFinishes: [CardFinish] { CardFinish.allCases.filter(finishes.contains) }

    var editionDescription: String? {
        var parts: [String] = []
        if let releaseYear { parts.append(String(releaseYear)) }
        if let frame, !frame.isEmpty { parts.append("Frame \(frame)") }
        return parts.isEmpty ? nil : parts.joined(separator: " · ")
    }

    var confirmedEdition: String {
        [editionDescription, "ID \(id.uuidString.prefix(8))"].compactMap { $0 }.joined(separator: " · ")
    }

    /// A set and collector number do not always identify a single edition.
    func variantDescription(in variants: [CardPrinting]) -> String? {
        guard variants.count > 1, let index = variants.firstIndex(where: { $0.id == id }) else { return nil }
        var parts = ["Option \(index + 1) of \(variants.count)"]
        if let editionDescription { parts.append(editionDescription) }
        parts.append(contentsOf: orderedFinishes.map(\.label))
        parts.append("ID \(id.uuidString.prefix(8))")
        return parts.joined(separator: " · ")
    }

    func choiceIdentifier(disambiguate: Bool) -> String {
        let code = "\(setCode.uppercased()).\(collectorNumber)"
        return disambiguate ? "\(code).\(id.uuidString)" : code
    }
}

enum CollectionText {
    /// Split whole dollars from the remainder before formatting to retain all 64 bits.
    static func aud(_ cents: Int64?, prefix: Bool = true) -> String {
        guard let cents, cents >= 0 else { return "—" }
        let dollars = (cents / 100).formatted(.number.locale(Locale(identifier: "en_AU")))
        let fraction = cents % 100
        return (prefix ? "A$" : "") + "\(dollars).\(fraction < 10 ? "0" : "")\(fraction)"
    }

    static func thresholdLabel(_ cents: Int64) -> String {
        let value = aud(cents)
        return value.hasSuffix(".00") ? String(value.dropLast(3)) : value
    }
}
