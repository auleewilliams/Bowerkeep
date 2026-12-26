import SwiftUI

struct ValueRow: View {
    let line: ValueList.Line
    let section: String
    @Environment(\.dynamicTypeSize) private var textSize

    private var quantity: String { line.quantity == 1 ? "1 copy" : "\(line.quantity) copies" }

    private var expanded: Bool {
        textSize > .xLarge || line.quantity > 999 || (line.total ?? 0) >= 1_000_000
            || (line.value.audMinorUnits ?? 0) >= 1_000_000
    }

    private var metadata: String {
        let card = line.printing
        return "\(card.setCode.uppercased()) · \(card.collectorNumber) · \(line.finish.label) · \(line.condition.label)"
    }

    private var source: String? {
        guard let price = line.value.price else { return nil }
        return "\(price.source) USD · \(price.retrievedAt.formatted(date: .abbreviated, time: .shortened))"
    }

    private var unknown: String {
        if line.value.priceState == .missing { return "No price" }
        if line.value.rateState == .missing { return "No AUD rate" }
        return "Unavailable"
    }

    private var label: String {
        let amount: String
        if let unit = line.value.audMinorUnits {
            let total = line.total.map { "\(CollectionText.aud($0)) total" } ?? "Total unavailable"
            amount = "Indicative \(CollectionText.aud(unit)) each, \(total)"
        } else {
            amount = unknown
        }
        return [line.printing.name, quantity, metadata, line.variant, amount, line.value.isStale ? "Stale" : nil, source]
            .compactMap { $0 }.joined(separator: ", ")
    }

    var body: some View {
        Group {
            if expanded {
                VStack(alignment: .leading, spacing: 5) {
                    name
                    Text(quantity).font(.footnote.monospaced())
                    details
                    amount
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            } else {
                HStack(spacing: 10) {
                    Text(line.quantity.formatted())
                        .font(.footnote.monospaced().weight(.medium))
                        .foregroundStyle(Paper.muted)
                        .frame(minWidth: 20, alignment: .leading)
                    VStack(alignment: .leading, spacing: 3) {
                        name
                        details
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    amount.fixedSize(horizontal: true, vertical: false)
                }
            }
        }
        .padding(.horizontal, 18)
        .padding(.vertical, 12)
        .overlay(alignment: .bottom) { Paper.ink.opacity(0.07).frame(height: 1) }
        .accessibilityElement(children: .ignore)
        .accessibilityAddTraits(.isStaticText)
        .accessibilityLabel(label)
        .accessibilityIdentifier("value.\(section).\(line.printing.choiceIdentifier(disambiguate: line.variant != nil))")
    }

    private var name: some View {
        Text(line.printing.name)
            .font(.system(.subheadline, design: .serif, weight: .semibold))
    }

    private var details: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(metadata.uppercased()).font(.caption2.monospaced().weight(.medium))
            if let variant = line.variant { Text(variant).font(.caption2.monospaced()) }
            if let source { Text(source).font(.caption2) }
        }
        .foregroundStyle(Paper.muted)
    }

    private var amount: some View {
        VStack(alignment: expanded ? .leading : .trailing, spacing: 2) {
            if let unit = line.value.audMinorUnits {
                Text(line.total == nil ? "Total unavailable" : CollectionText.aud(line.total))
                    .font(.footnote.monospaced().weight(.semibold))
                    .foregroundStyle(section == "nearMint" ? Paper.ochre : Paper.muted)
                Text("\(CollectionText.aud(unit)) ea")
            } else {
                Text(unknown).fontWeight(.medium)
            }
            if line.value.isStale { Text("STALE").fontWeight(.semibold) }
        }
        .font(.caption2.monospaced())
        .foregroundStyle(Paper.muted)
    }
}
