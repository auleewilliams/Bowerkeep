import SwiftUI

struct CollectionColumnHeader: View {
    var body: some View {
        HStack(spacing: 8) {
            Text("QTY").frame(width: 26, alignment: .leading)
            Text("CARD").frame(maxWidth: .infinity, alignment: .leading)
            Text("SET · №").frame(width: 74, alignment: .leading)
            Text("A$").frame(width: 54, alignment: .trailing)
        }
        .font(.caption2.monospaced().weight(.medium))
        .foregroundStyle(Paper.muted)
        .padding(.horizontal, 18)
        .padding(.vertical, 7)
        .overlay(alignment: .top) { Paper.rule.frame(height: 1) }
        .overlay(alignment: .bottom) { Paper.rule.frame(height: 1) }
        .accessibilityHidden(true)
    }
}

struct CollectionRow: View {
    let group: InventoryGroup
    let variant: String?
    let location: String
    let value: IndicativeValue?
    let threshold: Int64
    @Environment(\.dynamicTypeSize) private var textSize

    private var card: CardPrinting { group.printing }
    private var stale: Bool { value?.isStale == true && value?.audMinorUnits != nil }
    private var high: Bool { value?.audMinorUnits.map { $0 >= threshold } ?? false }
    private var expanded: Bool {
        textSize > .xLarge || group.quantity > 999 || (value?.audMinorUnits ?? 0) >= 100_000
    }
    private var edition: String { "\(card.setCode.uppercased()) · \(card.collectorNumber)" }
    private var metadata: String {
        let summary = "\(group.finish.label) · \(group.condition.shortLabel) · \(location)"
        return (group.isCommander ? summary + " · Commander" : summary).uppercased()
    }

    var body: some View {
        Group {
            if expanded {
                VStack(alignment: .leading, spacing: 7) {
                    name
                    Text("\(quantity) · \(edition)").font(.footnote.monospaced())
                    details
                    amount
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            } else {
                HStack(spacing: 8) {
                    Text(group.quantity.formatted())
                        .font(.footnote.monospaced().weight(.medium))
                        .foregroundStyle(Paper.muted)
                        .frame(width: 26, alignment: .leading)
                        .lineLimit(1)
                        .minimumScaleFactor(0.80)
                    VStack(alignment: .leading, spacing: 2) {
                        name.lineLimit(1)
                        details.lineLimit(variant == nil ? 2 : nil)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    Text(edition)
                        .font(.caption2.monospaced().weight(.medium))
                        .foregroundStyle(Paper.muted)
                        .frame(width: 74, alignment: .leading)
                    amount.frame(minWidth: 54, alignment: .trailing)
                }
            }
        }
        .padding(.horizontal, 18)
        .padding(.vertical, 11)
        .overlay(alignment: .bottom) { Paper.ink.opacity(0.07).frame(height: 1) }
        .contentShape(Rectangle())
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(description)
        .accessibilityHint("View exact printing and individual copies")
    }

    private var name: some View {
        Text(card.name)
            .font(.system(.subheadline, design: .serif, weight: .semibold))
            .foregroundStyle(Paper.ink)
    }

    private var details: some View {
        Text(variant.map { "\(metadata)\n\($0)" } ?? metadata)
            .font(.caption2.monospaced().weight(.medium))
            .foregroundStyle(Paper.muted)
    }

    private var amount: some View {
        VStack(alignment: .trailing, spacing: 2) {
            Text(CollectionText.aud(value?.audMinorUnits, prefix: expanded))
                .font(.caption.monospaced().weight(.semibold))
                .foregroundStyle(high ? Paper.ochre : Paper.muted)
                .fixedSize(horizontal: !expanded, vertical: true)
            if stale {
                Text("STALE").font(.caption2.monospaced()).foregroundStyle(Paper.muted)
            }
        }
    }

    private var quantity: String { group.quantity == 1 ? "1 copy" : "\(group.quantity) copies" }

    private var description: String {
        let price = value?.audMinorUnits == nil
            ? "Price unavailable" : "Indicative \(CollectionText.aud(value?.audMinorUnits)) per copy"
        return [card.name, quantity, edition, variant ?? "", group.finish.label, group.condition.label, location,
                group.isCommander ? "Commander" : "", price, stale ? "Stale" : ""]
            .filter { !$0.isEmpty }.joined(separator: ", ")
    }
}
