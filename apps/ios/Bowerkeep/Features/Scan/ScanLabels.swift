import SwiftUI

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

extension CardPrinting {
    var printingLabel: String { "\(setCode.uppercased()) · \(collectorNumber) · \(language.uppercased())" }
    var orderedFinishes: [CardFinish] { CardFinish.allCases.filter(finishes.contains) }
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

extension ScanSessionModel {
    struct FinishQuote {
        let amount: String
        let source: String?
        let highValue: Bool
    }

    func finishQuote(_ finish: CardFinish) -> FinishQuote? {
        guard let card = finishPrinting, finishes.contains(finish) else { return nil }
        let quote = value(for: card, finish: finish)
        return FinishQuote(
            amount: quote?.amountLabel ?? "No price",
            source: quote?.audMinorUnits == nil ? nil : quote?.sourceLabel,
            highValue: quote?.audMinorUnits.map { $0 >= threshold } ?? false
        )
    }

    var destinationName: String {
        guard let id = destination.deckID else { return "Collection" }
        return decks.first(where: { $0.id == id })?.name ?? "Unavailable deck"
    }

    var countLabel: String { count == 1 ? "1 card filed" : "\(count) cards filed" }

    var destinationLabel: String { "Into \(destinationName) · \(condition.label)" }
}

extension IndicativeValue {
    var amountLabel: String {
        guard price?.usdMinorUnits != nil else { return "No price" }
        guard let audMinorUnits else { return "No AUD rate" }
        let amount = CollectionText.aud(audMinorUnits)
        return isStale ? amount + " · Stale" : amount
    }

    var sourceLabel: String {
        guard let price, let rate else { return "Indicative value unavailable" }
        let date = price.retrievedAt.formatted(date: .abbreviated, time: .shortened)
        let day = rate.effectiveAt.formatted(.iso8601.year().month().day())
        return "\(price.source) USD · \(date)\n\(rate.source) rate · \(day)"
    }
}

struct ScanHeading: View {
    let label: String
    let title: String
    let detail: String
    var accent = Paper.muted

    var body: some View {
        VStack(alignment: .leading, spacing: 7) {
            Text(label)
                .font(.caption2.monospaced().weight(.medium))
                .tracking(1.1)
                .foregroundStyle(accent)
            Text(title)
                .font(.system(.title2, design: .serif, weight: .semibold))
                .accessibilityAddTraits(.isHeader)
            Text(detail)
                .font(.subheadline)
                .foregroundStyle(Paper.muted)
        }
    }
}

struct ScanAction: ButtonStyle {
    var prominent = true

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.subheadline.weight(.semibold))
            .foregroundStyle(prominent ? Paper.cream : Paper.ink)
            .frame(maxWidth: .infinity, minHeight: 50)
            .background(prominent ? Paper.forest : .clear, in: RoundedRectangle(cornerRadius: 12))
            .overlay { RoundedRectangle(cornerRadius: 12).strokeBorder(Paper.rule).allowsHitTesting(false) }
            .opacity(configuration.isPressed ? 0.7 : 1)
            .contentShape(Rectangle())
    }
}
